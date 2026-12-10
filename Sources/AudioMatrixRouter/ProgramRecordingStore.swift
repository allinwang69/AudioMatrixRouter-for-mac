import AudioMatrixCore
import Combine
import Foundation

struct RecordedLoudnessDesign: Sendable {
    let generation: UInt64
    let configuration: LoudnessRuntimeConfiguration
    let filters: LoudnessDesignedFilterSet
    var id: String { "\(configuration.backend.rawValue)-\(generation)" }
    func attachment() throws -> ProgramRecordingAttachment {
        struct Payload: Codable {
            let generation: UInt64; let configuration: LoudnessRuntimeConfiguration
            let sampleRate: Double; let firCoefficients: [[Float]]; let sosCoefficients: [[Double]]
            let sosSectionCounts: [Int]
        }
        let payload = Payload(generation: generation, configuration: configuration, sampleRate: filters.sampleRate,
            firCoefficients: filters.firCoefficientsByChannel, sosCoefficients: filters.sosCoefficientsByChannel,
            sosSectionCounts: filters.sosSectionCountsByChannel)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return .init("loudness/\(id).json", data: try encoder.encode(payload))
    }
}
private struct RecordedProgramCommand: Codable, Sendable {
    let elapsedSeconds: Double
    let hostTime: UInt64
    let name: String
    let values: [String: Double]
}

@MainActor final class ProgramRecordingStore: ObservableObject {
    @Published private(set) var isBusy = false
    @Published private(set) var isRecording = false
    @Published private(set) var status = L("錄下目前播放中的 AMR 主 Matrix 輸出與量測麥克風；不會播放測試音。", "Records the currently playing AMR main Matrix output and measurement microphone without playing test tones.")
    @Published private(set) var progress = 0.0
    @Published private(set) var analysis: ProgramRecordingAnalysis?
    @Published private(set) var latestDirectory: URL? = UserDefaults.standard.string(forKey: "programRecordingLatestDirectory").map { URL(fileURLWithPath: $0, isDirectory: true) }
    private var task: Task<Void, Never>?
    private var snapshotTask: Task<Void, Never>?
    private var startedHost: UInt64 = 0
    private var stopRequested = false
    private var frames: [ProgramRecordingParameterFrame] = []
    private var commands: [RecordedProgramCommand] = []
    private var commandOverflow = 0
    private var parameterErrors = 0
    private var lastParameterData: Data?
    private var banks: [UUID: FIRPlaybackDeployment] = [:]
    private var loudness: [String: RecordedLoudnessDesign] = [:]
    private weak var calibrationWorkspace: CalibrationWorkspaceStore?
    private var languageCancellable: AnyCancellable?

    init() {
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
        guard !isRecording, !isBusy else { return }
        if status == L("錄下目前播放中的 AMR 主 Matrix 輸出與量測麥克風；不會播放測試音。", "Records the currently playing AMR main Matrix output and measurement microphone without playing test tones.", language: .zhHant)
            || status == L("錄下目前播放中的 AMR 主 Matrix 輸出與量測麥克風；不會播放測試音。", "Records the currently playing AMR main Matrix output and measurement microphone without playing test tones.", language: .enUS)
        {
            status = L("錄下目前播放中的 AMR 主 Matrix 輸出與量測麥克風；不會播放測試音。", "Records the currently playing AMR main Matrix output and measurement microphone without playing test tones.")
        }
    }

    func retainLoudness(_ designs: [RecordedLoudnessDesign]) {
        guard isRecording else { return }
        for design in designs { loudness[design.id] = design }
    }
    func observeChange(router: RouterStore) {
        guard isRecording, snapshotTask == nil else { return }
        snapshotTask = Task { @MainActor [weak self, weak router] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self else { return }
            defer { self.snapshotTask = nil }
            guard self.isRecording, let router else { return }
            self.sampleParameters(router: router)
        }
    }
    private func elapsed() -> Double {
        let now = mach_absolute_time()
        return now >= startedHost ? Double(now - startedHost) * ProgramHostClock.secondsPerTick : 0
    }
    private func sampleParameters(router: RouterStore, force: Bool = false) {
        for bank in router.controller.programRecordingFIRDeployments { banks[bank.id] = bank }
        retainLoudness(router.programRecordingLoudnessDesigns())
        do {
            var values = try JSONSerialization.jsonObject(with: router.programRecordingParameterData()) as? [String: Any] ?? [:]
            if let calibrationWorkspace {
                values["activeCalibrationProfileID"] = calibrationWorkspace.activeProfile.id.uuidString
                values["measurementPosition"] = calibrationWorkspace.activeProfile.listeningPosition
            }
            let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys, .prettyPrinted])
            if force || data != lastParameterData {
                frames.append(.init(elapsedSeconds: elapsed(), hostTime: mach_absolute_time(), json: data))
                lastParameterData = data
            }
        } catch {
            parameterErrors += 1
            status = L("參數快照失敗：\(error.localizedDescription)", "Parameter snapshot failed: \(error.localizedDescription)")
        }
    }
    func requestStop(router: RouterStore) {
        guard isRecording else { return }
        stopRequested = true; _ = router.controller.stopProgramRecording()
        status = L("正在停止錄音並保留已錄資料…", "Stopping recording and preserving captured data…")
    }
    func loadLatestAnalysis() {
        guard !isBusy, analysis == nil, let directory = latestDirectory,
              let data = try? Data(contentsOf: directory.appendingPathComponent("analysis.json")) else { return }
        analysis = try? JSONDecoder().decode(ProgramRecordingAnalysis.self, from: data)
    }

    func start(router: RouterStore, calibration: CalibrationWorkspaceStore, microphone: AudioDeviceDescriptor,
               microphoneChannel: Int, outputs: [Int], seconds: Double, note: String) {
        guard !isBusy, router.controller.state.isRunning, !router.calibrationAudioActive,
              !calibration.isAnyCalibrationActive, !calibration.isBackupRestoreBlocked,
              (1...30).contains(seconds), !outputs.isEmpty,
              Set(outputs).isSubset(of: Set(router.routedOutputIndices)) else {
            status = L("請先啟動 Router 並結束其他量測，選擇有 routing 的輸出。", "Start the Router, finish any other active measurement, and select a routed output."); return
        }
        var curve: MicrophoneCalibrationCurve?
        var calibrationData: Data?
        var notes: [String] = []
        if microphone.uid == calibration.activeProfile.measurementInputDeviceUID {
            do {
                curve = try calibration.activeMicrophoneCalibrationCurve()
                if let asset = calibration.activeMicrophoneCalibrationAsset(),
                   asset.storedFilename == URL(fileURLWithPath: asset.storedFilename).lastPathComponent {
                    calibrationData = try Data(contentsOf: calibration.rawMeasurementAssetsDirectoryURL.appendingPathComponent(asset.storedFilename))
                }
            } catch { notes.append(L("麥克風校正檔不可用，只分析原始麥克風頻譜：\(error.localizedDescription)", "Microphone calibration file unavailable; analyzing raw microphone spectrum only: \(error.localizedDescription)")) }
        } else { notes.append(L("選取麥克風與 Profile 的校正檔身分不同，本次不套用該校正檔。", "Selected microphone does not match the Profile's calibration file identity; skipping that calibration file.")) }
        if router.configuration.appRoutes.contains(where: { $0.isEnabled && $0.mode == .direct }) {
            notes.append(L("有 App Direct 獨立路由；數位軌只錄主 Matrix 圖，麥克風可能混入未被數位軌收錄的聲音。", "App Direct routing is active; the digital track records only the main Matrix graph, so the microphone may capture audio not present in the digital track."))
        }
        let workspaceStart = calibration.workspace
        let hardwareStart = router.programRecordingHardwareData()
        let plan: ProgramRecordingPlan
        do {
            plan = try router.controller.startProgramRecording(microphone: microphone,
                microphoneChannel: microphoneChannel, outputs: outputs, seconds: seconds)
        } catch { status = L("無法開始：\(error.localizedDescription)", "Unable to start: \(error.localizedDescription)"); return }
        startedHost = plan.startedHostTime; frames = []; commands = []; commandOverflow = 0; parameterErrors = 0
        banks = [:]; loudness = [:]; lastParameterData = nil; stopRequested = false
        calibrationWorkspace = calibration
        isBusy = true; isRecording = true; progress = 0; router.setProgramRecordingActive(true)
        status = L("正在錄 AMR 輸出與麥克風（不播放測試音）…", "Recording AMR output and microphone (no test tones)…")
        sampleParameters(router: router, force: true)
        router.controller.programRecordingCommandObserver = { [weak self, weak router] name, values in
            guard let self, self.isRecording, let router else { return }
            if self.commands.count < 20_000 {
                self.commands.append(.init(elapsedSeconds: self.elapsed(), hostTime: mach_absolute_time(),
                    name: name, values: values.filter { $0.value.isFinite }))
            } else { self.commandOverflow += 1 }
            self.observeChange(router: router)
        }
        task = Task { @MainActor [weak self, weak router, weak calibration] in
            guard let self, let router else { return }
            defer {
                self.snapshotTask?.cancel(); self.snapshotTask = nil
                router.controller.programRecordingCommandObserver = nil
                router.setProgramRecordingActive(false); self.isRecording = false; self.isBusy = false; self.task = nil
                self.calibrationWorkspace = nil
            }
            do {
                var nextObservation = 0.5
                var reason = "duration-complete"
                while let d = router.controller.programRecordingDiagnostics {
                    let elapsed = self.elapsed()
                    self.progress = min(1, min(Double(d.outputFrames) / max(1, Double(d.outputCapacity)),
                        Double(d.microphoneFrames) / max(1, Double(d.microphoneCapacity))))
                    if elapsed >= nextObservation {
                        self.sampleParameters(router: router); nextObservation = elapsed + 0.5
                    }
                    if self.stopRequested { reason = "user-stop"; break }
                    if d.stopRequested || !router.controller.state.isRunning { reason = "playback-graph-stopped-or-restarted"; break }
                    if d.isFull { break }
                    if elapsed >= seconds + 2 { reason = "capture-timeout-or-short-track"; break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                while !router.controller.stopProgramRecording() {
                    self.status = L("等待音訊回呼完成最後的錄音交接…", "Waiting for audio callbacks to finish final recording handoff…")
                    try await Task.sleep(for: .milliseconds(10))
                }
                self.sampleParameters(router: router, force: true)
                guard let buffer = router.controller.takeProgramRecordingBuffer() else {
                    throw ProgramRecordingError(L("無法取出停止後的錄音緩衝。", "Unable to retrieve the recording buffer after stopping."))
                }
                router.controller.programRecordingCommandObserver = nil
                self.isRecording = false; router.setProgramRecordingActive(false)
                let workspaceEnd = calibration?.workspace ?? workspaceStart
                let parameterFrames = self.frames, capturedBanks = Array(self.banks.values), designs = Array(self.loudness.values)
                let commands = self.commands, overflow = self.commandOverflow
                let hardwareEnd = router.programRecordingHardwareData()
                var exportNotes = notes
                if self.frames.count > 2 { exportNotes.append(L("錄音期間觀察到設定或 DSP 狀態變化；整段平均頻譜可能混合不同設定，請依 timeline / commands 分段分析。", "Configuration or DSP state changed during recording; the full-take average spectrum may mix different states. Segment your analysis using the timeline and commands.")) }
                if overflow > 0 { exportNotes.append(L("控制命令超出保留上限，遺漏 \(overflow) 筆。", "Control command log exceeded retention limit; \(overflow) entries dropped.")) }
                if self.parameterErrors > 0 { exportNotes.append(L("參數快照失敗 \(self.parameterErrors) 次；時間軸可能不完整。", "Parameter snapshots failed \(self.parameterErrors) time(s); timeline may be incomplete.")) }
                if !note.isEmpty { exportNotes.append(L("使用者備註：\(note)", "User note: \(note)")) }
                let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("AudioMatrixRouter/ProgramRecordings", isDirectory: true)
                    .appendingPathComponent("Recording-\(plan.id.uuidString).amrrecording", isDirectory: true)
                self.status = L("錄音已停止，正在保存 WAV、參數與頻譜分析…", "Recording stopped; saving WAV files, parameters, and spectrum analysis…")
                let capturedCurve = curve, capturedCalibration = calibrationData
                let finalReason = reason, finalNotes = exportNotes
                let result = try await Task.detached(priority: .utility) {
                    let snapshot = try buffer.snapshot()
                    var attachments = [ProgramRecordingAttachment("workspace-start.json", data: try CalibrationConfigurationStore.encoder.encode(workspaceStart)),
                        ProgramRecordingAttachment("workspace-end.json", data: try CalibrationConfigurationStore.encoder.encode(workspaceEnd)),
                        ProgramRecordingAttachment("hardware-start.json", data: hardwareStart),
                        ProgramRecordingAttachment("hardware-end.json", data: hardwareEnd)]
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    attachments.append(.init("control-commands.json", data: try encoder.encode(commands)))
                    if let capturedCalibration { attachments.append(.init("microphone-calibration.txt", data: capturedCalibration)) }
                    for design in designs { attachments.append(try design.attachment()) }
                    return try ProgramRecordingExporter.export(snapshot: snapshot, microphone: capturedCurve,
                        parameterFrames: parameterFrames, attachments: attachments, banks: capturedBanks,
                        stopReason: finalReason, directory: directory, additionalNotes: finalNotes)
                }.value
                self.latestDirectory = result.directory; self.analysis = result.analysis; self.progress = 1
                UserDefaults.standard.set(result.directory.path, forKey: "programRecordingLatestDirectory")
                self.status = result.analysis != nil
                    ? L("已保存輸出／麥克風錄音、設定快照與基本頻譜；可將整個資料夾交給 LLM 分析。", "Saved output/microphone recordings, parameter snapshots, and basic spectrum; you can share the entire folder with an LLM for analysis.")
                    : L("錄音與設定已保存；基本分析未完成，詳見資料夾內的錯誤說明。", "Recordings and settings saved; basic analysis did not complete—see the error details inside the folder.")
            } catch {
                _ = router.controller.stopProgramRecording()
                self.status = L("錄音／保存失敗：\(error.localizedDescription)", "Recording/save failed: \(error.localizedDescription)")
            }
        }
    }
}
