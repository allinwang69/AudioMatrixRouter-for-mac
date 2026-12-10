import AudioMatrixCore
import Foundation

typealias CalibrationFailure = LFEInBandCalibration.Failure

struct AutoCalibrationOptions: Codable, Equatable {
    var probeDBFS = -35.0
    var cutLimitDB = 12.0
    var subCeilingOverrideDB: Double?
    var taps = 32_768
    var rounds = 4
    var timing = false
    var verifyBass = true
}

struct AutoCalibrationReport: Codable {
    var id = UUID()
    var started = Date()
    var finished: Date?
    var profile: UUID
    var group: UUID
    var settings: AutoCalibrationOptions
    var ceilingDB: Double
    var reference: String
    var low: String
    var state = "running"
    var steps: [String] = []
    var originalBank: UUID?
    var filter: String?
    var baseline: LFEInBandCalibration.Report?
    var after: LFEInBandCalibration.Report?
    var finalLevel: LFEInBandCalibration.Report?
    var appliedTrimDB: Double?
    var evidenceIDs: [UUID] = []
}

@MainActor
final class AutomaticCalibration: ObservableObject {
    @Published var options = AutoCalibrationOptions() { didSet { if options != oldValue { armed = nil } } }
    @Published private(set) var running = false
    @Published private(set) var report: AutoCalibrationReport?
    @Published var message = ""
    @Published var armed: String?
    @Published var bridgeEnabled = false
    private var worker: Task<Void, Never>?
    private(set) var dispatching = false
    private var stopping = false
    private var childPurpose: MeasurementPurpose?
    private var armedContext = ""
    private var expires = Date.distantPast
    private var reportFolder: URL?
    var reportURL: URL? { report.flatMap { reportFolder?.appendingPathComponent($0.id.uuidString + ".json") } }

    private func dispatch<T>(_ body: () throws -> T) rethrows -> T {
        dispatching = true
        defer { dispatching = false }
        return try body()
    }

    func ceiling(_ c: CalibrationWorkspaceStore, low: LevelCalibrationTarget) -> Double {
        let channel = c.activeProfile.channels.first { $0.id == low.channelID }
        if let localLimit = options.subCeilingOverrideDB { return localLimit }
        return min(c.activeProfile.effectiveLowFrequencyLevelProbeAttenuationDB,
                   (channel?.effectiveLowFrequencyAlignmentDB ?? 0) + (channel?.levelTrimDB ?? 0))
    }

    func pair(_ c: CalibrationWorkspaceStore, _ r: RouterStore) throws -> (LevelCalibrationTarget, LevelCalibrationTarget) {
        let targets = c.workbenchTargets(router: r)
        let centers = targets.filter { $0.role == .center }, lows = targets.filter { $0.role == .lfe }
        guard centers.count == 1, lows.count == 1 else {
            throw CalibrationFailure(L("請指定一個已 routing 的中置和一個 LFE。", "Assign exactly one routed Center and one LFE channel."))
        }
        return (centers[0], lows[0])
    }

    private func signature(_ c: CalibrationWorkspaceStore, _ r: RouterStore, _ low: LevelCalibrationTarget) -> String {
        c.workbenchContext(router: r, target: low, purpose: .timing, options: .init())
            + r.commonTimingBankSignature + String(ceiling(c, low: low))
    }

    func arm(_ c: CalibrationWorkspaceStore, _ r: RouterStore, durationSeconds: TimeInterval = 300) throws {
        guard durationSeconds.isFinite, (60...7200).contains(durationSeconds) else {
            throw CalibrationFailure(L("授權時間超出允許範圍（1 至 120 分鐘）。", "Authorization duration is out of range (1 to 120 minutes)."))
        }
        let (_, low) = try preflight(c, r)
        armedContext = signature(c, r, low)
        expires = Date().addingTimeInterval(durationSeconds)
        armed = UUID().uuidString
    }

    private func preflight(_ c: CalibrationWorkspaceStore, _ r: RouterStore) throws -> (LevelCalibrationTarget, LevelCalibrationTarget) {
        guard !running, !c.isBackupRestoreBlocked, !r.calibrationAudioActive, !r.programRecordingActive,
              r.controller.state.isRunning, r.commonTimingPlaybackStable,
              c.activeProfile.playbackDSPEnabled == true, c.activeProfile.measurementPositionID != nil,
              c.activeMicrophoneCalibrationAsset() != nil else {
            throw CalibrationFailure(L(
                "請啟動 Router 和輸出校正，確認麥克風、位置與目前量測狀態。",
                "Start the Router and Output Correction, and verify microphone, position, and current measurement state."
            ))
        }
        let pair = try pair(c, r)
        guard (-50 ... -25).contains(options.probeDBFS), (3...12).contains(options.cutLimitDB),
              [8192,32768,131072].contains(options.taps), (1...6).contains(options.rounds),
              LFEInBandCalibration.trialTrimRange.contains(ceiling(c, low: pair.1)) else {
            throw CalibrationFailure(L("測試音或 SUB 上限超出可用範圍。", "Test tone level or SUB limit is out of the allowed range."))
        }
        return pair
    }

    func start(_ c: CalibrationWorkspaceStore, _ r: RouterStore, token: String? = nil, cut: Double? = nil) throws {
        let (center, low) = try preflight(c, r)
        if let token {
            guard token == armed, Date() <= expires, armedContext == signature(c, r, low) else {
                armed = nil
                throw CalibrationFailure(L(
                    "授權已使用、過期或播放設定已改變。請在 App 確認本輪。",
                    "Authorization was used, expired, or playback settings changed. Re-authorize this session in the app."
                ))
            }
        }
        var settings = options
        if let cut {
            guard cut.isFinite, (3...settings.cutLimitDB).contains(cut) else {
                throw CalibrationFailure(L("FIR 削減超出本輪範圍。", "FIR cut exceeds this session's limit."))
            }
            settings.cutLimitDB = cut
        }
        let previousGroup = c.workbenchGroupID
        c.newWorkbenchGroup()
        guard let group = c.workbenchGroup, group.id != previousGroup else {
            throw CalibrationFailure(L("無法建立量測組。", "Unable to create measurement group."))
        }
        armed = nil
        stopping = false
        reportFolder = c.rawMeasurementAssetsDirectoryURL.deletingLastPathComponent().appendingPathComponent("AutomaticCalibration")
        let limit = ceiling(c, low: low)
        report = .init(profile: c.activeProfile.id, group: group.id, settings: settings,
                       ceilingDB: limit, reference: center.displayName, low: low.displayName,
                       originalBank: r.controller.stagedFIRPlaybackDeployment?.id)
        try persist()
        UserDefaults.standard.set(report?.id.uuidString, forKey: "automaticRun." + c.activeProfile.id.uuidString)
        running = true
        worker = Task { await self.run(c, r, center, low, settings, limit, group.id) }
    }

    private func persist() throws {
        guard let reportFolder, let reportURL, let report else { return }
        try FileManager.default.createDirectory(at: reportFolder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: reportURL, options: .atomic)
    }

    private func step(_ text: String) throws {
        message = text
        report?.steps.append(text)
        try persist()
    }

    func stop(_ c: CalibrationWorkspaceStore, _ r: RouterStore) {
        armed = nil
        guard running else { return }
        stopping = true
        if let purpose = childPurpose, c.workbenchBusy {
            c.workbenchPurpose = purpose
            c.stopWorkbench(router: r)
        }
        message = L("正在停止並復原本輪調整", "Stopping and restoring session adjustments")
    }

    private func run(_ c: CalibrationWorkspaceStore, _ r: RouterStore,
                     _ center: LevelCalibrationTarget, _ low: LevelCalibrationTarget,
                     _ settings: AutoCalibrationOptions, _ limit: Double, _ group: UUID) async {
        let original = r.controller.stagedFIRPlaybackDeployment
        let wet = Double(r.controller.playbackFIRDiagnostics.targetWetMix)
        let oldExpected = c.workbenchExpectedFilterID
        let oldPurpose = c.workbenchPurpose
        var touchedBank = false, touchedLevel = false, touchedTiming = false
        var candidateBank: UUID?
        var expectedContext = signature(c, r, low)
        let profile = c.activeProfile.id
        var opts = WorkbenchMeasurementOptions()
        opts.referenceID = center.channelID
        opts.signalDBFS = settings.probeDBFS
        opts.subSweepAttenuationDB = limit
        opts.delaySeconds = 3
        opts.maximumAttempts = settings.rounds < 2 ? 2 : settings.rounds
        opts.crossoverHz = c.bassCrossover(router: r, channelID: center.channelID) ?? 80

        func check() throws {
            guard !stopping, !c.workbenchStopRequested else { throw CancellationError() }
            guard c.activeProfile.id == profile, c.workbenchGroup?.id == group,
                  r.controller.state.isRunning, signature(c, r, low) == expectedContext else {
                throw CalibrationFailure(L(
                    "Profile、播放路徑或量測條件已改變，請重新確認。",
                    "Profile, playback path, or measurement conditions changed; please verify again."
                ))
            }
        }
        func collect(_ purpose: MeasurementPurpose, _ targets: [LevelCalibrationTarget],
                     start: () -> Void) async throws -> [MeasurementWorkbenchAttempt] {
            try check()
            let previous = Set(c.workbenchGroup?.attempts.map(\.id) ?? [])
            c.workbenchPurpose = purpose
            childPurpose = purpose
            defer { childPurpose = nil }
            dispatch(start)
            guard let task = c.workbenchTask else { throw CalibrationFailure(c.workbenchStatus) }
            await task.value
            if r.controller.playbackFIRDiagnostics.targetWetMix >= 0.999 { try await waitForWet(r) }
            try check()
            let rows = c.workbenchGroup?.attempts.filter { $0.purpose == purpose && !previous.contains($0.id) } ?? []
            guard targets.allSatisfy({ target in rows.last(where: { $0.channelID == target.channelID })?.outcome == .usable }) else {
                throw CalibrationFailure(rows.last(where: { $0.outcome != .usable })?.detail ?? c.workbenchStatus)
            }
            return rows
        }
        func measure(_ purpose: MeasurementPurpose, _ targets: [LevelCalibrationTarget]) async throws -> [MeasurementWorkbenchAttempt] {
            try await collect(purpose, targets) { c.startWorkbench(router: r, requested: targets, options: opts) }
        }
        func inBand(_ trial: Double, adaptive: Bool, referenceBoost: Double = 0) async throws -> MeasurementWorkbenchAttempt {
            let rows = try await collect(.lfeInBand, [low]) {
                c.startLFEInBand(router: r, reference: center, low: low, signalDBFS: settings.probeDBFS,
                    trialTrimDB: trial, referenceProbeBoostDB: referenceBoost, automatic: adaptive,
                    maximumRounds: settings.rounds, delaySeconds: 3)
            }
            guard let last = rows.last, last.lfeInBandReport?.alignmentQualityPassed == true else {
                throw CalibrationFailure(L("C／LFE 缺少同頻帶的合格配對。", "C/LFE lacks a passing match across the alignment bands."))
            }
            return last
        }

        defer {
            c.workbenchExpectedFilterID = oldExpected
            c.workbenchPurpose = oldPurpose
            report?.evidenceIDs = c.workspace.measurementWorkbenchGroups.first { $0.id == group }?.attempts.map(\.id) ?? []
            report?.finished = Date()
            do { try persist() } catch {
                message += L("。保存報告失敗 \(error.localizedDescription)", ". Failed to save report: \(error.localizedDescription)")
            }
            running = false
            worker = nil
        }
        c.workbenchStopRequested = false
        do {
            try step(L("量測中置與 LFE 的 50、63、80 Hz，各兩次", "Measuring Center and LFE at 50, 63, and 80 Hz (twice each)"))
            var attempt = try await inBand(limit, adaptive: true)
            guard let baseline = attempt.lfeInBandReport else { throw CalibrationFailure(L("缺少帶內報告。", "Missing in-band report.")) }
            report?.baseline = baseline
            if baseline.shapeWithinTolerance != true {
                if original != nil && wet < 0.999 {
                    throw CalibrationFailure(L(
                        "目前 Bank 在 B 乾路。請選擇要保留的 A Bank，或清除 Stage 後從乾路設計。",
                        "Active bank is currently on B (Dry). Select the A bank to retain, or clear the staged bank to design from Dry."
                    ))
                }
                try step(L("量測 LFE 原始 ESS ×2，依同一組帶內偏差設計 FIR", "Measuring LFE raw ESS ×2 and designing FIR from the same in-band deviation"))
                let rows = try await measure(.before, [low])
                guard let session = rows.last?.sessionIDs.last, c.drcMagnitudeEligibleMeasurementSessionIDs.contains(session),
                      let response = c.rawESSReanalysisReports[session]?.repeatabilityFrequencyResponse,
                      let ledger = r.gainLedger(forOutput: low.outputIndex), ledger.isValid else {
                    throw CalibrationFailure(L("缺少同組 Before 幅頻證據或輸出增益資料。", "Missing matching-group Before magnitude evidence or output gain ledger."))
                }
                let lane = original?.lanes.first { $0.logicalOutputIndex == low.outputIndex }
                if let id = lane?.lane.filterID,
                   c.workspace.firFilters.first(where: { $0.id == id })?.minimumPhaseDesign?.configuration.tonalTargetOwnership == .bakedStaticISO {
                    throw CalibrationFailure(L(
                        "請先切換到使用動態 Loudness 的一般 DRC Bank。現用 LFE FIR 含靜態 ISO 曲線。",
                        "Switch to a standard DRC bank using dynamic Loudness first. The active LFE FIR contains a baked static ISO curve."
                    ))
                }
                let coefficients = lane?.coefficients ?? [1]
                let rate = r.configuration.sampleRate
                let available = ledger.designBudget(requestedMaximumBoostDB: 12)?.permittedMaximumBoostDB ?? 0
                let inheritedTrim = lane?.lane.headroomTrimDB ?? 0
                let design = try await Task.detached(priority: .userInitiated) {
                    try AdaptiveLFEFilter.design(before: response, bands: baseline.alignmentBands,
                        existing: coefficients, sampleRate: rate, taps: settings.taps, cutLimitDB: settings.cutLimitDB,
                        inheritedTrimDB: inheritedTrim, availableBoostDB: min(12, available))
                }.value
                try check()
                guard let budget = ledger.designBudget(requestedMaximumBoostDB: design.0.maximumBoostDB),
                      design.1.maximumDesignedBoostDB <= budget.permittedMaximumBoostDB + 0.01 else {
                    throw CalibrationFailure(L("候選 FIR 超過此輸出的 headroom 預算。", "Candidate FIR exceeds this output's headroom budget."))
                }
                let filter = try c.saveMinimumPhaseFIR(sessionID: session, configuration: design.0, result: design.1,
                    headroomDesignReceipt: ledger, trialRunID: report?.id)
                report?.filter = filter.id.rawValue
                try step(L("檢查 Bank 與硬體回呼負載，再驗證 LFE FIR", "Checking bank and hardware callback load before verifying LFE FIR"))
                let deployment = try await prepareBank(c, r, filter, original: original, check: check)
                try check()
                touchedBank = true
                candidateBank = deployment.id
                try install(r, deployment, wet: 1)
                try await waitForWet(r)
                expectedContext = signature(c, r, low)
                c.workbenchExpectedFilterID = filter.id
                _ = try await measure(.firAfter, [low])
                try step(L("重測候選 FIR 的 C／LFE 帶內頻響", "Re-measuring C/LFE in-band response with candidate FIR"))
                attempt = try await inBand(limit, adaptive: true)
            }
            report?.after = attempt.lfeInBandReport
            guard let proposal = c.inBandApplicationReport(low: low, attempt: attempt),
                  proposal.shapeWithinTolerance == true, let trim = proposal.recommendedTrimDB,
                  trim <= limit + 0.000001,
                  dispatch({ c.inBandCanApply(router: r, reference: center, low: low, attempt: attempt) }) else {
                throw CalibrationFailure(attempt.lfeInBandReport?.guidance ?? L("本輪無法在 SUB 上限內配平。", "Unable to align within the session SUB limit."))
            }
            try step(String(format: L("套用 LFE 配平 %.2f dB，再錄兩次確認實際差值", "Applying LFE alignment %.2f dB and capturing twice to verify actual delta"), trim))
            guard let job = report?.id, let initial = c.activeProfile.channels.first(where: { $0.id == low.channelID }) else {
                throw CalibrationFailure(L("找不到本輪的輸出設定。", "Output configuration for this session not found."))
            }
            let undo = AutomaticCalibrationUndo(job: job, channel: initial, applied: proposal,
                                                profile: c.activeProfile, timing: settings.timing)
            c.updateActiveProfile { $0.automaticTrialUndo = undo }
            try c.saveNow()
            dispatch { c.applyLFEInBand(router: r, reference: center, low: low, attempt: attempt) }
            guard c.lfeLevelApplyUndo?.applied == proposal else { throw CalibrationFailure(c.workbenchStatus) }
            touchedLevel = true
            r.applyCalibrationProfile(c.activeProfile)
            expectedContext = signature(c, r, low)
            report?.appliedTrimDB = trim
            let verification = try await inBand(trim, adaptive: false, referenceBoost: proposal.effectiveReferenceProbeBoostDB)
            report?.finalLevel = verification.lfeInBandReport
            guard let final = verification.lfeInBandReport, final.alignmentQualityPassed,
                  final.alignmentBands.allSatisfy({ abs($0.deltaDB) <= LFEInBandCalibration.maximumResidualDB }) else {
                throw CalibrationFailure(L("套用後至少一個頻帶的實測差值超過 3 dB。", "At least one band still deviates by more than 3 dB after applying."))
            }
            if settings.timing {
                try step(L("量測全聲道共同 Timing，套用可信建議並執行 After ×2", "Measuring all-channel common Timing, applying reliable recommendations, and running After ×2"))
                let all = c.workbenchTargets(router: r)
                guard all.filter({ $0.role.isLowFrequency }).allSatisfy({ (r.effectiveOutputTrimDB(forOutput: $0.outputIndex) ?? 10) <= limit }) else {
                    throw CalibrationFailure(L("Timing 的低頻輸出高於本輪 SUB 上限。", "Low-frequency output for Timing exceeds this session's SUB limit."))
                }
                _ = try await measure(.timing, all)
                guard c.commonTimingPlanIsCurrent(router: r), c.activeProfile.commonTimingPlan?.appliedAt == nil else {
                    throw CalibrationFailure(L("共同 Timing 方案未完成。", "Common Timing plan is incomplete."))
                }
                let timingID = c.activeProfile.commonTimingPlan?.id
                c.updateActiveProfile { $0.automaticTrialUndo?.timingPlanID = timingID }
                try c.saveNow()
                dispatch { c.applyCommonTiming(router: r, polarity: true, phase: true) }
                guard c.activeProfile.commonTimingPlan?.appliedAt != nil else { throw CalibrationFailure(c.commonTimingStatus) }
                touchedTiming = true
                r.applyCalibrationProfile(c.activeProfile)
                expectedContext = signature(c, r, low)
                _ = try await measure(.timingAfter, all)
            }
            if (settings.verifyBass || settings.timing) && r.bassManagementSettings.enabled {
                try step(L("驗證分頻後的主聲道、SUB 和合流", "Verifying post-crossover main channels, SUB, and summation"))
                let mains = c.bassWorkbenchTargets(router: r)
                guard !mains.isEmpty, let sub = r.bassManagedSubOutputIndex,
                      let finalTrim = r.effectiveOutputTrimDB(forOutput: sub),
                      finalTrim + max(0, r.bassManagementSettings.redirectedGainDB) <= limit else {
                    throw CalibrationFailure(L("Bass 合流未就緒，或實際 SUB 路徑超過本輪上限。", "Bass summation is not ready, or the active SUB path exceeds this session's limit."))
                }
                _ = try await measure(.bassAfter, mains)
                for main in mains {
                    guard let result = c.bassWorkbenchReport(router: r, target: main, options: opts), result.passed else {
                        throw CalibrationFailure(main.displayName + " " + (c.bassWorkbenchReport(router: r, target: main, options: opts)?.detail ?? L("缺少合流證據", "Missing summation evidence")))
                    }
                }
            } else if settings.verifyBass { try step(L("Bass Management 已關閉，本輪僅驗證直接輸出", "Bass Management is off; this session verifies direct outputs only")) }
            try check()
            try c.saveNow()
            try step(L("本輪選定項目已通過實測", "All selected items in this session passed measurement"))
            let pendingState = c.workspace
            c.mutateWorkspace { workspace in
                if let index = workspace.firFilters.firstIndex(where: { $0.trialRunID == job }) {
                    workspace.firFilters[index].trialRunID = nil
                }
                if let index = workspace.profiles.firstIndex(where: { $0.automaticTrialUndo?.job == job }) {
                    workspace.profiles[index].automaticTrialUndo = nil
                }
            }
            do { try c.saveNow() } catch { c.installRestoredWorkspace(pendingState); throw error }
            report?.state = "passed"
        } catch {
            var issues: [String] = []
            if let job = report?.id,
               let index = c.workspace.profiles.firstIndex(where: { $0.automaticTrialUndo?.job == job }) {
                c.mutateWorkspace { $0.profiles[index].restoreAutomaticTrial() }
                if touchedLevel { c.lfeLevelApplyUndo = nil }
                if touchedLevel || touchedTiming { r.applyCalibrationProfile(c.activeProfile) }
            }
            if touchedBank {
                let current = r.controller.stagedFIRPlaybackDeployment?.id
                if current == candidateBank || current == original?.id {
                    do { try install(r, original, wet: wet)
                        if original != nil && wet >= 0.999 { try await waitForWet(r) }
                    } catch { issues.append(error.localizedDescription) }
                } else { issues.append(L("Bank 已由其他操作變更，請核對播放狀態", "Bank was changed by another operation; verify playback state")) }
            }
            do { try c.saveNow() } catch { issues.append(error.localizedDescription) }
            message = (error is CancellationError ? L("本輪已停止", "Session stopped") : error.localizedDescription)
            if touchedBank || touchedLevel || touchedTiming {
                message += issues.isEmpty
                    ? L("。已復原本輪的播放調整。", ". Playback adjustments from this session have been restored.")
                    : L("。復原待確認：", ". Restoration needs verification: ") + issues.joined(separator: L("、", "; "))
            }
            report?.steps.append(message)
            report?.state = !issues.isEmpty ? "rollback_required" : stopping ? "cancelled" : "failed"
        }
    }

    func loadLatest(_ c: CalibrationWorkspaceStore) {
        guard !running, report?.profile != c.activeProfile.id else { return }
        report = nil
        reportFolder = c.rawMeasurementAssetsDirectoryURL.deletingLastPathComponent().appendingPathComponent("AutomaticCalibration")
        guard let id = UserDefaults.standard.string(forKey: "automaticRun." + c.activeProfile.id.uuidString).flatMap(UUID.init(uuidString:)),
              let url = reportFolder?.appendingPathComponent(id.uuidString + ".json"),
              let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var saved = try? decoder.decode(AutoCalibrationReport.self, from: data), saved.profile == c.activeProfile.id else { return }
        if saved.state == "running" {
            saved.state = "interrupted"
            saved.steps.append(L("上次校準中斷，請檢查報告並開始新一輪。", "Previous calibration was interrupted; review the report and start a new session."))
        }
        report = saved
        message = saved.steps.last ?? ""
    }

    func setBridge(_ enabled: Bool, _ c: CalibrationWorkspaceStore, _ r: RouterStore) {
        c.mcp.attach(calibration: c, router: r)
        c.mcp.setEnabled(enabled)
    }

    func command(_ name: String, _ args: [String: Any], _ c: CalibrationWorkspaceStore, _ r: RouterStore) throws -> Any {
        let null = NSNull()
        let id = report?.id.uuidString
        switch name {
        case "amr_plan":
            let pair = try pair(c, r)
            let ready = (try? preflight(c, r)) != nil
            if armed != nil && (Date() > expires || !ready || armedContext != signature(c, r, pair.1)) { armed = nil }
            return ["ready": ready, "planId": armed as Any? ?? null,
                    "center": pair.0.displayName, "lfe": pair.1.displayName, "subCeilingDB": ceiling(c, low: pair.1),
                    "settings": try JSONSerialization.jsonObject(with: JSONEncoder().encode(options))]
        case "amr_start":
            guard let token = args["planId"] as? String else { throw CalibrationFailure(L("缺少方案身分。", "Missing plan ID.")) }
            try start(c, r, token: token, cut: (args["cutLimitDB"] as? NSNumber)?.doubleValue)
            return ["jobId": report!.id.uuidString, "state": "running"]
        case "amr_stop":
            guard running, id == args["jobId"] as? String else { throw CalibrationFailure(L("指定工作未在執行。", "Specified job is not running.")) }
            stop(c, r)
            return ["jobId": id!, "state": "stopping"]
        case "amr_recording_analysis":
            r.programRecording.loadLatestAnalysis()
            guard let data = r.programRecording.analysis else { throw CalibrationFailure(L("尚無已保存的同步錄音分析。", "No saved Program Recording analysis yet.")) }
            return try JSONSerialization.jsonObject(with: JSONEncoder().encode(data))
        case "amr_report":
            let folder = c.rawMeasurementAssetsDirectoryURL.deletingLastPathComponent().appendingPathComponent("AutomaticCalibration")
            let url: URL
            if let raw = args["jobId"] as? String, let uid = UUID(uuidString: raw) {
                url = folder.appendingPathComponent(uid.uuidString + ".json")
            } else if let reportURL { url = reportURL }
            else { throw CalibrationFailure(L("尚無本次開啟後的報告。可提供已儲存的工作 ID。", "No report from this session yet. You may provide a saved job ID.")) }
            let payload = try Data(contentsOf: url)
            guard var object = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
                  object["profile"] as? String == c.activeProfile.id.uuidString else {
                throw CalibrationFailure(L("報告與目前 Profile 不符。", "Report does not match the active Profile."))
            }
            if object["state"] as? String == "running" && (object["id"] as? String != id || !running) {
                object["state"] = "interrupted"
            }
            if let key = object["group"] as? String, let group = c.workspace.measurementWorkbenchGroups.first(where: { $0.id.uuidString == key }) {
                object["attempts"] = group.attempts.map { a -> [String: Any] in
                    ["id": a.id.uuidString, "purpose": a.purpose.rawValue, "channel": a.channelName,
                     "outcome": a.outcome.rawValue, "detail": a.detail, "context": a.contextSignature,
                     "sessions": a.sessionIDs.map(\.rawValue), "assets": a.rawAssetIDs?.map(\.uuidString) ?? []]
                }
            }
            return object
        default:
            return ["jobId": id as Any? ?? null, "state": report?.state ?? "idle", "message": message,
                    "measurement": c.workbenchBusy ? c.workbenchStatus : "", "running": running] as [String: Any]
        }
    }

    private func install(_ router: RouterStore, _ bank: FIRPlaybackDeployment?, wet: Double) throws {
        router.stop()
        if let bank { try router.controller.stageFIRPlayback(bank) } else { try router.controller.clearStagedFIRPlayback() }
        router.startOrStop()
        guard router.controller.state.isRunning else { throw CalibrationFailure(L("無法重新啟動播放。", "Unable to restart playback.")) }
        if bank != nil { router.controller.setPlaybackFIRWetMix(wet, rampMilliseconds: 50) }
    }

    private func waitForWet(_ router: RouterStore) async throws {
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            let d = router.controller.playbackFIRDiagnostics
            if d.installed && d.currentWetMix >= 0.999 && router.commonTimingPlaybackStable { return }
        }
        throw CalibrationFailure(L("FIR 未穩定進入全濕播放。", "FIR did not stabilize in full-wet playback."))
    }
}

