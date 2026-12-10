import AppKit
import AudioMatrixCore
import Combine
import CryptoKit
import Foundation

struct MCPJobRecord: Codable, Identifiable {
    var id = UUID()
    var activityID: UUID
    var tool: String
    var title: String
    var started = Date()
    var finished: Date?
    var state = "running"
    var progress = L("準備中", "Preparing")
    var result = ""
}

struct MCPPlaybackPermission {
    var expires: Date
    var durationMinutes: Int
    var context: String
    var maximumSignalDBFS: Double
    var maximumSubDB: Double
    var maximumMasterDB: Double
}

enum MCPJSON {
    static func object<T: Encodable>(_ value: T) throws -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try JSONSerialization.jsonObject(
            with: encoder.encode(value), options: [.fragmentsAllowed])
    }
    static func text(_ value: Any) throws -> String {
        String(
            decoding: try JSONSerialization.data(
                withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]),
            as: UTF8.self)
    }
    static func decode<T: Decodable>(_ type: T.Type, from value: Any) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: JSONSerialization.data(withJSONObject: value))
    }
}

/// Owns model requests independently of which page is mounted. No audio work
/// or persistence runs in a real-time callback. The LAN viewer reads this owner.
@MainActor
final class CalibrationMCPController: ObservableObject {
    static let permissionDurationPresetsMinutes = [5, 10, 15, 30, 60, 120]
    static let permissionDurationRangeMinutes = 1...120
    private static let permissionDurationDefaultsKey = "AudioMatrixRouter.MCPPermissionDurationMinutes"

    @Published private(set) var enabled = false
    @Published private(set) var status = L("本機模型連線尚未開啟", "Local model connection is off")
    @Published private(set) var events: [MCPActivityEntry] = []
    @Published private(set) var jobs: [MCPJobRecord] = []
    @Published private(set) var permission: MCPPlaybackPermission?
    @Published private(set) var historyError: String?
    @Published var maximumSignalDBFS = -30.0
    @Published var maximumSubDB = -34.0
    @Published var maximumMasterDB = -30.0
    @Published var permissionDurationMinutes = 5 {
        didSet {
            guard persistsDurationPreference,
                  Self.permissionDurationRangeMinutes.contains(permissionDurationMinutes) else { return }
            UserDefaults.standard.set(permissionDurationMinutes, forKey: Self.permissionDurationDefaultsKey)
        }
    }
    weak var calibration: CalibrationWorkspaceStore?
    weak var router: RouterStore?
    weak var drcWorkspace: DRCWorkspaceSession?
    let bridge: CalibrationMessagePort
    private let persistsDurationPreference: Bool
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private(set) var currentActivityID: UUID?
    private let historyURL: URL
    private let persistence = DispatchQueue(label: "AudioMatrixRouter.MCPHistory", qos: .utility)
    private var saveWork: DispatchWorkItem?
    private var lastReadSave = Date.distantPast
    var previews: [UUID: MCPDRCPreview] = [:]
    var previewOrder: [UUID] = []
    var banks: [UUID: FIRPlaybackDeployment] = [:]
    var bankOrder: [UUID] = []
    private var languageCancellable: AnyCancellable?
    var isBusy: Bool { !tasks.isEmpty }

    func storePreview(_ preview: MCPDRCPreview) {
        previewOrder.removeAll { $0 == preview.id }
        previews[preview.id] = preview
        previewOrder.append(preview.id)
        while previewOrder.count > 16 {
            let evicted = previewOrder.removeFirst()
            previews.removeValue(forKey: evicted)
        }
    }

    func storeBank(_ bank: FIRPlaybackDeployment) {
        bankOrder.removeAll { $0 == bank.id }
        banks[bank.id] = bank
        bankOrder.append(bank.id)
        while bankOrder.count > 8 {
            let evicted = bankOrder.removeFirst()
            banks.removeValue(forKey: evicted)
        }
    }

    init(historyURL: URL? = nil) {
        self.persistsDurationPreference = historyURL == nil
        self.historyURL =
            historyURL
            ?? AMRControlProtocol.descriptor.deletingLastPathComponent().appendingPathComponent(
                "activity.json")
        self.bridge = CalibrationMessagePort(
            descriptor: historyURL.map {
                $0.deletingLastPathComponent().appendingPathComponent("endpoint")
            } ?? AMRControlProtocol.descriptor)
        if historyURL == nil {
            let savedMinutes = UserDefaults.standard.integer(forKey: Self.permissionDurationDefaultsKey)
            if Self.permissionDurationRangeMinutes.contains(savedMinutes) {
                self.permissionDurationMinutes = savedMinutes
            }
        }
        if let data = try? Data(contentsOf: self.historyURL),
            let saved = try? JSONDecoder().decode(MCPHistory.self, from: data)
        {
            events = Array(saved.events.suffix(200))
            jobs = Array(saved.jobs.suffix(100))
            for i in jobs.indices where ["running", "stopping"].contains(jobs[i].state) {
                jobs[i].state = "interrupted"
                jobs[i].finished = Date()
                jobs[i].progress = L(
                    "上次 App 關閉，工作已中斷。請檢查保存證據再補量。",
                    "The job was interrupted when the app closed. Review saved evidence before retaking measurements."
                )
            }
            for i in events.indices where ["running", "stopping"].contains(events[i].state) {
                events[i].state = "interrupted"
                events[i].result = L(
                    "上次工作中斷，請查看量測組與已保存報告。",
                    "The previous job was interrupted. Check the measurement group and saved reports."
                )
            }
        }
        languageCancellable = NotificationCenter.default.publisher(for: .appLanguageDidChange)
            .sink { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.refreshLanguageState() }
                } else {
                    Task { @MainActor [weak self] in self?.refreshLanguageState() }
                }
            }
    }

    private func refreshLanguageState() {
        objectWillChange.send()
        if status == L("本機模型連線尚未開啟", "Local model connection is off", language: .zhHant)
            || status == L("本機模型連線尚未開啟", "Local model connection is off", language: .enUS)
        {
            status = L("本機模型連線尚未開啟", "Local model connection is off")
        } else if status == L("本機模型連線已關閉", "Local model connection disabled", language: .zhHant)
            || status == L("本機模型連線已關閉", "Local model connection disabled", language: .enUS)
        {
            status = L("本機模型連線已關閉", "Local model connection disabled")
        } else if status == L("本機 MCP 已就緒，等待模型呼叫", "Local MCP ready, waiting for model calls", language: .zhHant)
            || status == L("本機 MCP 已就緒，等待模型呼叫", "Local MCP ready, waiting for model calls", language: .enUS)
        {
            status = L("本機 MCP 已就緒，等待模型呼叫", "Local MCP ready, waiting for model calls")
        }
    }

    func attach(
        calibration: CalibrationWorkspaceStore, router: RouterStore,
        drcWorkspace: DRCWorkspaceSession? = nil
    ) {
        let first = self.calibration == nil
        self.calibration = calibration
        self.router = router
        if let drcWorkspace { self.drcWorkspace = drcWorkspace }
        router.calibrationMCP = self
        if first {
            maximumSubDB = calibration.activeProfile.effectiveLowFrequencyLevelProbeAttenuationDB
            maximumMasterDB = router.masterAttenuationDB
        }
    }

    func setEnabled(_ value: Bool) {
        revoke()
        bridge.close()
        enabled = false
        calibration?.automatic.bridgeEnabled = false
        guard value else {
            status = L("本機模型連線已關閉", "Local model connection disabled")
            return
        }
        do {
            try bridge.start { [weak self] name, args in
                guard let self else { throw CalibrationFailure(L("MCP 工作區已關閉。", "MCP workspace is closed.")) }
                return try self.handle(name, args)
            }
            enabled = true
            calibration?.automatic.bridgeEnabled = true
            status = L("本機 MCP 已就緒，等待模型呼叫", "Local MCP ready, waiting for model calls")
        } catch { status = error.localizedDescription }
    }
    func revoke() {
        permission = nil
        calibration?.automatic.armed = nil
    }

    func currentPermission(at date: Date = Date()) -> MCPPlaybackPermission? {
        guard enabled, let permission, let calibration, let router,
              permission.expires > date,
              permission.context == permissionContext(calibration, router) else {
            return nil
        }
        return permission
    }

    func permissionIsCurrent(at date: Date = Date()) -> Bool {
        currentPermission(at: date) != nil
    }

    func grant() throws {
        let (c, r) = try owners()
        guard enabled, !c.isAnyCalibrationActive, !r.programRecording.isBusy,
            Self.permissionDurationRangeMinutes.contains(permissionDurationMinutes),
            (-60 ... -18).contains(maximumSignalDBFS), (-66...0).contains(maximumSubDB),
            (-48...r.masterUpperLimitDB).contains(maximumMasterDB)
        else {
            throw CalibrationFailure(L("先開啟連線、結束現有工作，並確認本輪音量上限與授權時間。", "Enable the connection, finish active jobs, and confirm this session's level ceilings and grant duration."))
        }
        let durationSeconds = TimeInterval(permissionDurationMinutes * 60)
        permission = .init(
            expires: Date().addingTimeInterval(durationSeconds),
            durationMinutes: permissionDurationMinutes,
            context: permissionContext(c, r),
            maximumSignalDBFS: maximumSignalDBFS, maximumSubDB: maximumSubDB,
            maximumMasterDB: maximumMasterDB)
        if (try? c.automatic.pair(c, r)) != nil {
            try? c.automatic.arm(c, r, durationSeconds: durationSeconds)
        }
        status = L(
            "已允許模型在 \(permissionDurationMinutes) 分鐘內發聲及更改播放，沿用畫面確認的音量上限",
            "Model authorized for \(permissionDurationMinutes) min to generate audio and adjust playback within the confirmed level ceilings"
        )
    }
    func permissionContext(_ c: CalibrationWorkspaceStore, _ r: RouterStore) -> String {
        "\(c.activeProfile.id)/\(c.activeProfile.measurementPositionID?.rawValue ?? "")/\(c.activeProfile.measurementInputDeviceUID ?? "")/\(c.activeMicrophoneCalibrationAsset()?.id.uuidString ?? "")/\(c.activeProfile.microphoneOrientation?.rawValue ?? "")/\(r.configuration.sampleRate)/\(r.configuration.bufferFrameSize)/\(r.configuration.selectedOutputDeviceUIDs)"
    }
    func requirePermission(signal: Double? = nil, sub: Double? = nil, masters: [Double] = []) throws {
        let (_, r) = try owners()
        guard let permission = currentPermission() else {
            revoke()
            throw CalibrationFailure(
                L(
                    "請在 App 的 MCP 頁面確認音量上限與授權時間，按「允許模型操作播放與量測（\(permissionDurationMinutes) 分鐘）」。",
                    "Confirm the level ceilings and grant duration on the App MCP page, then click \"Allow Model Playback & Measurement (\(permissionDurationMinutes) min)\"."
                )
            )
        }
        guard signal.map({ $0 <= permission.maximumSignalDBFS }) ?? true,
            sub.map({ $0 <= permission.maximumSubDB }) ?? true,
            masters.allSatisfy({ $0 <= min(permission.maximumMasterDB, r.masterUpperLimitDB) })
        else {
            throw CalibrationFailure(L("指定測試音、SUB 或 Router Master 超出本機確認的上限。", "Requested test signal, SUB, or Router Master exceeds the locally confirmed ceiling."))
        }
    }
    func owners() throws -> (CalibrationWorkspaceStore, RouterStore) {
        guard let calibration, let router else { throw CalibrationFailure(L("Calibration 尚未準備完成。", "Calibration is not ready yet.")) }
        return (calibration, router)
    }
    func requireProfile(_ args: [String: Any]) throws -> (CalibrationWorkspaceStore, RouterStore) {
        let (c, r) = try owners()
        guard (args["profileID"] as? String).flatMap(UUID.init(uuidString:)) == c.activeProfile.id
        else {
            throw CalibrationFailure(L("profileID 與目前 Profile 不符。請先讀取 overview。", "profileID does not match the active Profile. Read overview first."))
        }
        return (c, r)
    }
    func requireIdle() throws {
        let (c, r) = try owners()
        guard !isBusy, !c.isBackupRestoreBlocked, !r.calibrationAudioActive,
            !r.programRecording.isBusy, !r.firPlaybackSoakMonitor.isRunning
        else {
            throw CalibrationFailure(L("已有量測、設計、錄音或播放驗證正在執行。請查看 jobs，完成或停止後再操作。", "Another measurement, design, recording, or playback validation is in progress. Check jobs and wait until it finishes or stops."))
        }
    }
    func signature(_ c: CalibrationWorkspaceStore, _ r: RouterStore) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(c.workspace)
        let settings =
            "\(r.commonTimingBankSignature)/\(r.masterAttenuationDB)/\(r.configuration.sampleRate)/\(r.configuration.bufferFrameSize)/\(r.configuration.selectedOutputDeviceUIDs)/\(r.configuration.matrixGains)"
        return SHA256.hash(data: data + Data(settings.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func requireUnchanged(_ expected: String) throws {
        let (c, r) = try owners()
        try Task.checkCancellation()
        guard try signature(c, r) == expected, !c.isAnyCalibrationActive else {
            throw CalibrationFailure(L("工作期間 Profile、量測資料或播放條件已改變，請重新建立預覽。", "Profile, measurement data, or playback conditions changed during the job; rebuild the preview."))
        }
    }
    func save(_ c: CalibrationWorkspaceStore, _ r: RouterStore, previous: CalibrationWorkspace) throws {
        do { try c.saveNow() } catch {
            c.installRestoredWorkspace(previous)
            r.applyCalibrationProfile(c.activeProfile)
            throw error
        }
        let prior = previous.profiles.first { $0.id == previous.activeProfileID }
        if previous.activeProfileID != c.activeProfile.id || prior?.channels != c.activeProfile.channels
            || prior?.playbackDSPEnabled != c.activeProfile.playbackDSPEnabled
        {
            r.applyCalibrationProfile(c.activeProfile)
        }
    }

    func handle(_ name: String, _ args: [String: Any]) throws -> Any {
        guard enabled else { throw CalibrationFailure(L("MCP 連線已關閉。", "MCP connection is disabled.")) }
        guard AMRControlProtocol.valid(name, arguments: args) else {
            throw CalibrationFailure(L("不支援的命令、選項或數值。請讀取 tools/list。", "Unsupported command, option, or value. Inspect tools/list."))
        }
        let title =
            AMRControlProtocol.tools.first { $0["name"] as? String == name }?["title"] as? String ?? name
        let argumentText = try MCPJSON.text(args)
        let read = [
            "amr_status", "amr_plan", "amr_report", "amr_recording_analysis", "amr_calibration_read",
        ].contains(name)
        let id: UUID
        if read, let last = events.last, last.tool == name, last.arguments == argumentText,
            Date().timeIntervalSince(last.updated) < 5
        {
            id = last.id
            events[events.count - 1].count += 1
            events[events.count - 1].updated = Date()
        } else {
            let event = MCPActivityEntry(
                tool: name, title: title, arguments: argumentText, state: "running", result: "")
            events.append(event)
            id = event.id
            if events.count > 200 { events.removeFirst(events.count - 200) }
        }
        currentActivityID = id
        defer {
            currentActivityID = nil
            if !read || Date().timeIntervalSince(lastReadSave) >= 10 {
                lastReadSave = Date()
                persist()
            }
        }
        do {
            let result = try dispatch(name, args)
            if let i = events.firstIndex(where: { $0.id == id }) {
                let runningJob = events[i].jobID != nil
                events[i].state = runningJob ? "running" : "succeeded"
                events[i].result = String(try MCPJSON.text(result).prefix(32768))
                events[i].updated = Date()
            }
            status = L("最近呼叫 \(title)", "Last call: \(title)")
            return result
        } catch {
            if let i = events.firstIndex(where: { $0.id == id }) {
                events[i].state = "failed"
                events[i].result = error.localizedDescription
                events[i].updated = Date()
            }
            status = error.localizedDescription
            throw error
        }
    }

    private func dispatch(_ name: String, _ args: [String: Any]) throws -> Any {
        let (c, r) = try owners()
        if AMRControlProtocol.legacyNames.contains(name) {
            if name == "amr_start" {
                try requireIdle()
                let pair = try c.automatic.pair(c, r)
                try requirePermission(
                    signal: c.automatic.options.probeDBFS,
                    sub: c.automatic.ceiling(c, low: pair.1),
                    masters: [r.masterAttenuationDB])
            }
            let response = try c.automatic.command(name, args, c, r)
            if name == "amr_stop",
               let raw = args["jobId"] as? String,
               let id = UUID(uuidString: raw)
            {
                tasks[id]?.cancel()
            }
            if name == "amr_start", let id = c.automatic.report?.id {
                return try monitorAutomatic(id, c, r)
            }
            return response
        }
        if name == "amr_calibration_read" { return try read(args) }
        if name == "amr_calibration_stop" {
            guard let raw = args["jobId"] as? String, let id = UUID(uuidString: raw) else {
                throw CalibrationFailure(L("缺少工作 ID。", "Missing job ID."))
            }
            try stop(id)
            return ["jobId": id.uuidString, "state": "stopping"]
        }
        _ = try requireProfile(args)
        if name == "amr_calibration_recording", args["action"] as? String == "stop" {
            guard let job = jobs.last(where: { $0.tool == name && $0.state == "running" }) else {
                throw CalibrationFailure(L("沒有 MCP 啟動的錄音。", "No MCP-started recording is active."))
            }
            r.programRecording.requestStop(router: r)
            return ["jobId": job.id.uuidString, "state": "saving"]
        }
        try requireIdle()
        switch name {
        case "amr_calibration_profile": return try profile(args)
        case "amr_calibration_speaker": return try speaker(args)
        case "amr_calibration_position": return try position(args)
        case "amr_calibration_campaign": return try campaign(args)
        case "amr_calibration_group": return try group(args)
        case "amr_calibration_measure": return try measure(args)
        case "amr_calibration_automatic": return try automatic(args)
        case "amr_calibration_low_frequency": return try lowFrequency(args)
        case "amr_calibration_output": return try output(args)
        case "amr_calibration_analysis": return try analysis(args)
        case "amr_calibration_drc": return try drc(args)
        case "amr_calibration_playback": return try playback(args)
        case "amr_calibration_bass": return try bass(args)
        case "amr_calibration_asset": return try asset(args)
        case "amr_calibration_recording": return try recording(args)
        case "amr_calibration_diagnostics": return try diagnostics(args)
        default: throw CalibrationFailure(L("未登錄的 MCP 工具。", "Unregistered MCP tool."))
        }
    }

    func startJob(
        id: UUID = UUID(), tool: String, title: String, operation: @escaping (UUID) async throws -> Any
    ) throws -> [String: Any] {
        guard let activityID = currentActivityID else { throw CalibrationFailure(L("缺少操作身分。", "Missing operation identity.")) }
        let job = MCPJobRecord(id: id, activityID: activityID, tool: tool, title: title)
        jobs.append(job)
        if jobs.count > 100 { jobs.removeFirst(jobs.count - 100) }
        if let i = events.firstIndex(where: { $0.id == activityID }) { events[i].jobID = job.id }
        tasks[job.id] = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await operation(job.id)
                try Task.checkCancellation()
                self.finish(job.id, state: "succeeded", result: try MCPJSON.text(result))
            } catch {
                self.finish(
                    job.id, state: Task.isCancelled ? "cancelled" : "failed",
                    result: error.localizedDescription)
            }
            self.tasks[job.id] = nil
        }
        persist()
        return ["jobId": job.id.uuidString, "state": "running", "title": title]
    }
    func progress(_ id: UUID, _ text: String) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].progress != text else { return }
        jobs[i].progress = text
    }
    private func finish(_ id: UUID, state: String, result: String) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].state = state
        jobs[i].finished = Date()
        jobs[i].result = result
        jobs[i].progress = state == "succeeded" ? L("已完成，請查看結果與量測證據", "Completed; inspect results and measurement evidence") : result
        if let j = events.firstIndex(where: { $0.id == jobs[i].activityID }) {
            events[j].state = state
            events[j].result = String(result.prefix(32768))
            events[j].updated = Date()
        }
        persist()
    }
    func stop(_ id: UUID) throws {
        let (c, r) = try owners()
        guard let i = jobs.firstIndex(where: { $0.id == id }), let task = tasks[id] else {
            throw CalibrationFailure(L("指定工作未在執行。", "Specified job is not running."))
        }
        jobs[i].state = "stopping"
        task.cancel()
        switch jobs[i].tool {
        case "amr_start": c.automatic.stop(c, r)
        case "amr_calibration_measure": c.stopWorkbench(router: r)
        case "amr_calibration_low_frequency": c.cancelLowFrequencyCalibration(router: r)
        case "amr_calibration_recording": r.programRecording.requestStop(router: r)
        case "amr_calibration_playback": r.firPlaybackSoakMonitor.cancel()
        default: break
        }
        persist()
    }
    func stopFromViewer() {
        for id in Array(tasks.keys) { try? stop(id) }
    }
    func snapshot(includeTools: Bool = false) -> [String: Any] {
        let c = calibration
        let now = Date()
        let activePermission = currentPermission(at: now)
        var result: [String: Any] = [
            "enabled": enabled, "status": status, "timestamp": now.ISO8601Format(),
            "historyError": historyError as Any? ?? NSNull(),
            "permissionDurationMinutes": permissionDurationMinutes,
            "permission": activePermission.map {
                [
                    "expires": $0.expires.ISO8601Format(),
                    "remainingSeconds": max(0, Int(ceil($0.expires.timeIntervalSince(now)))),
                    "durationMinutes": $0.durationMinutes,
                    "maximumSignalDBFS": $0.maximumSignalDBFS,
                    "maximumSubDB": $0.maximumSubDB, "maximumMasterDB": $0.maximumMasterDB,
                ] as [String: Any]
            } as Any? ?? NSNull(),
            "profile": c?.activeProfile.name ?? "",
            "measurement": c?.workbenchBusy == true ? c!.workbenchStatus : "",
            "automatic": c.map {
                [
                    "running": $0.automatic.running
                        && jobs.contains(where: { $0.tool == "amr_start" && $0.state == "running" }),
                    "message": $0.automatic.message,
                    "jobId": $0.automatic.report?.id.uuidString as Any? ?? NSNull(),
                ] as [String: Any]
            } ?? [:],
            "jobs":
                (try? MCPJSON.object(
                    jobs.suffix(20).map { job -> MCPJobRecord in
                        var brief = job
                        brief.result = String(job.result.prefix(4096))
                        return brief
                    })) ?? [],
        ]
        result["events"] =
            (try? MCPJSON.object(
                events.suffix(100).map { event -> MCPActivityEntry in
                    var brief = event
                    brief.arguments = String(event.arguments.prefix(2048))
                    brief.result = String(event.result.prefix(1024))
                    return brief
                })) ?? []
        if includeTools { result["tools"] = AMRControlProtocol.tools }
        return result
    }
    func monitorAutomatic(_ id: UUID, _ c: CalibrationWorkspaceStore, _ r: RouterStore) throws -> Any {
        try startJob(id: id, tool: "amr_start", title: L("中置與 LFE 自動校準", "Center & LFE Automatic Calibration")) { jobID in
            while c.automatic.running {
                self.progress(jobID, c.workbenchBusy ? c.workbenchStatus : c.automatic.message)
                try? await Task.sleep(for: .milliseconds(200))
            }
            try Task.checkCancellation()
            guard let report = c.automatic.report, report.id == id else {
                throw CalibrationFailure(L("自動校準工作身分已改變。", "Automatic calibration job identity changed."))
            }
            guard report.state == "passed" else { throw CalibrationFailure(c.automatic.message) }
            return try c.automatic.command("amr_report", ["jobId": id.uuidString], c, r)
        }
    }
    func copyConfiguration() {
        let path = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/amrctl").path
        guard
            let text = try? MCPJSON.text([
                "mcpServers": ["amr": ["command": path, "args": ["mcp"]] as [String: Any]]
            ])
        else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    private struct MCPHistory: Codable {
        var events: [MCPActivityEntry]
        var jobs: [MCPJobRecord]
    }
    private func persist() {
        guard let data = try? JSONEncoder().encode(MCPHistory(events: events, jobs: jobs)) else {
            return
        }
        saveWork?.cancel()
        let destination = historyURL
        let item = DispatchWorkItem {
            do {
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                try data.write(to: destination, options: .atomic)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: destination.path)
                Task { @MainActor [weak self] in self?.historyError = nil }
            } catch {
                let message = L("MCP 紀錄寫入失敗，這次紀錄暫存於記憶體。", "Failed to write MCP history; keeping this session's log in memory. ") + error.localizedDescription
                Task { @MainActor [weak self] in self?.historyError = message }
            }
        }
        saveWork = item
        persistence.asyncAfter(deadline: .now() + 0.25, execute: item)
    }
}

extension Dictionary where Key == String, Value == Any {
    func text(_ key: String) throws -> String {
        guard let value = self[key] as? String, !value.isEmpty else {
            throw CalibrationFailure(L("缺少 \(key)。", "Missing \(key)."))
        }
        return value
    }
    func number(_ key: String, _ fallback: Double) -> Double {
        (self[key] as? NSNumber)?.doubleValue ?? fallback
    }
    func flag(_ key: String, _ fallback: Bool = false) -> Bool { self[key] as? Bool ?? fallback }
}
