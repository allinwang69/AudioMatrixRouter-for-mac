import AudioMatrixCore
import Foundation

@MainActor
extension CalibrationMCPController {
    func measure(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        guard args["positionID"] as? String == c.activeProfile.measurementPositionID?.rawValue,
            let rawPurpose = args["purpose"] as? String,
            let purpose = MeasurementPurpose(rawValue: rawPurpose),
            let ids = args["channelIDs"] as? [String]
        else { throw CalibrationFailure(L("positionID 或量測目的與目前設定不符。", "positionID or measurement purpose does not match the current configuration.")) }
        let requested = try ids.map { try target($0, c, r, bass: purpose == .level) }
        var options = WorkbenchMeasurementOptions()
        options.signalDBFS = args.number("signalDBFS", maximumSignalDBFS)
        options.referenceID = args["referenceID"] as? String ?? ""
        options.delaySeconds = Int(args.number("delaySeconds", 10))
        options.durationSeconds = args.number("durationSeconds", 4)
        options.maximumAttempts = Int(args.number("maximumAttempts", 4))
        options.crossoverHz = args.number("crossoverHz", 80)
        options.frequencyHz = args.number("frequencyHz", 1000)
        options.referencePhon = args.number("referencePhon", 80)
        options.absoluteSPL = args.flag("absoluteSPL")
        options.splOffsetDB = args.number("splOffsetDB", 0)
        options.masterDB = r.masterAttenuationDB
        options.bassComponent = (args["bassComponent"] as? String).flatMap(
            BassAcousticComponent.init(rawValue:))
        if purpose == .bassAfter,
           let rawExclusion = args["mainsHumExclusion"] as? String,
           let exclusion = MainsHumFrequencyExclusion(rawValue: rawExclusion)
        {
            options.mainsHumExclusion = exclusion
        }
        options.compensateFIRPreTrim = purpose == .firAfter && args.flag("compensatePreTrim", false)
        options.firAfterMaximumSignalDBFS = min(
            BeforeAfterDRCVerifier.maximumCompensatedSweepLevelDBFS,
            maximumSignalDBFS
        )
        let sub = args.number(
            "subAttenuationDB",
            min(maximumSubDB, c.activeProfile.effectiveLowFrequencyLevelProbeAttenuationDB))
        options.lowFrequencyLevelProbeAttenuationDB = max(-60, sub)
        if purpose == .before { options.subSweepAttenuationDB = sub }
        let points = args["masterPoints"] as? [Double]
        let trial = args.number("trialTrimDB", sub)
        let referenceBoost = args.number("referenceBoostDB", 0)
        if [.before, .timing, .timingAfter, .bassAfter, .loudness].contains(purpose),
            options.signalDBFS < -50
        {
            throw CalibrationFailure(L("此量測流程的最低名義音量為 −50 dBFS。請調整本輪上限後再開始。", "The minimum nominal level for this measurement is −50 dBFS. Raise the session limit before starting."))
        }
        if purpose == .level, options.signalDBFS > -20 {
            throw CalibrationFailure(L("Level 的測試音上限是 −20 dBFS。", "The maximum test signal level for Level measurement is −20 dBFS."))
        }
        try requirePermission(
            signal: options.signalDBFS + (purpose == .lfeInBand ? referenceBoost : 0),
            sub: requested.contains(where: { $0.role.isLowFrequency })
                ? (purpose == .lfeInBand ? trial : sub) : nil,
            masters: purpose == .loudness ? (points ?? [r.masterAttenuationDB]) : [r.masterAttenuationDB])
        if purpose == .firAfter {
            for requestedTarget in requested {
                guard
                    let lane = r.controller.stagedFIRPlaybackDeployment?.lanes.first(where: {
                        $0.logicalOutputIndex == requestedTarget.outputIndex
                    }),
                    let filter = c.workspace.firFilters.first(where: { $0.id == lane.lane.filterID }),
                    let source = c.workspace.measurementSessions.first(where: {
                        $0.id == filter.measurementSessionID
                    }),
                    let signal = source.sweepLevelDBFS
                else { throw CalibrationFailure(L("After 需要此輸出的 staged FIR 及原始 Before 電平。", "After verification requires a staged FIR and the original Before sweep level for this output.")) }
                let effectiveSignal = BeforeAfterDRCVerifier.effectiveAfterSweepLevelDBFS(
                    sourceLevelDBFS: signal,
                    appliedInputTrimDB: 20 * log10(Double(lane.lane.linearCorrectionGain)),
                    isLowFrequency: requestedTarget.role.isLowFrequency,
                    compensatePreTrim: options.compensateFIRPreTrim,
                    maximumAllowedDBFS: maximumSignalDBFS
                )
                try requirePermission(signal: max(effectiveSignal, source.acousticPilotLevelDBFS ?? signal))
            }
        }
        if [.timing, .timingAfter].contains(purpose), c.commonTimingBatchIsCurrent(router: r),
            let batch = c.activeProfile.commonTimingCaptureBatch
        {
            try requirePermission(signal: batch.context.levelDBFS)
        }
        if [.timing, .timingAfter, .firAfter, .loudness, .bassAfter].contains(purpose) {
            var lowOutputs = requested.filter { $0.role.isLowFrequency }.map(\.outputIndex)
            if purpose == .bassAfter, let subOutput = r.bassManagedSubOutputIndex {
                lowOutputs.append(subOutput)
            }
            for output in Set(lowOutputs) {
                guard let trim = r.effectiveOutputTrimDB(forOutput: output) else {
                    throw CalibrationFailure(L("無法核對目前 SUB 的實際輸出衰減。", "Unable to verify the current effective SUB output trim."))
                }
                let redirect = purpose == .bassAfter ? max(0, r.bassManagementSettings.redirectedGainDB) : 0
                try requirePermission(sub: trim + redirect)
            }
        }
        if [.before, .timing, .lfeInBand, .bassAfter].contains(purpose) {
            let reference = try target(options.referenceID, c, r)
            guard !reference.role.isLowFrequency else { throw CalibrationFailure(L("同步參考必須使用全頻主聲道。", "Timing reference must be a full-range main channel.")) }
        }
        guard c.activeMicrophoneCalibrationAsset() != nil else {
            throw CalibrationFailure(L("請先匯入麥克風校正檔。", "Import a microphone calibration file first."))
        }
        if purpose == .level, sub < -60 { throw CalibrationFailure(L("Level 基礎 SUB 衰減範圍是 −60 至 0 dB。", "Base SUB attenuation for Level measurement must be between −60 and 0 dB.")) }
        let bands = args["bandsHz"] as? [Double] ?? LFEInBandCalibration.defaultAlignmentBandCenters
        if purpose == .lfeInBand {
            guard requested.count == 1, requested[0].role == .lfe,
                try target(options.referenceID, c, r).role == .center,
                LFEInBandCalibration.signalRange.contains(options.signalDBFS),
                LFEInBandCalibration.validAlignmentBands(bands)
            else { throw CalibrationFailure(L("帶內校準需指定一顆 LFE 及中置 C，並使用有效頻帶與測試音量。", "In-band calibration requires one LFE and Center (C) channel with valid alignment bands and test signal level.")) }
        }
        if let raw = args["groupID"] as? String {
            guard let id = UUID(uuidString: raw),
                c.workspace.measurementWorkbenchGroups.contains(where: {
                    $0.id == id && $0.profileID == c.activeProfile.id
                })
            else { throw CalibrationFailure(L("此 Profile 沒有該量測組。", "Measurement group not found in this Profile.")) }
            c.workbenchGroupID = id
        } else if c.workbenchGroup == nil {
            c.newWorkbenchGroup()
        }
        guard let groupID = c.workbenchGroupID else { throw CalibrationFailure(L("無法建立量測組。", "Unable to create measurement group.")) }
        c.workbenchPurpose = purpose
        c.workbenchOptions = options
        c.workbenchExpectedFilterID = nil
        let beforeIDs = Set(c.workbenchGroup?.attempts.map(\.id) ?? [])
        let lowPair: LowFrequencyLevelPair?
        if purpose == .level, requested.count == 2,
            let main = requested.first(where: { !$0.role.isLowFrequency }),
            let low = requested.first(where: { $0.role.isLowFrequency })
        {
            guard requested[0].channelID == main.channelID else {
                throw CalibrationFailure(L("Level 配對請依序指定一般聲道、LFE／SUB。", "For Level pairing, specify a standard channel first, followed by an LFE/SUB channel."))
            }
            lowPair = .init(
                referenceChannelID: main.channelID, lowChannelID: low.channelID,
                nominalSignalDBFS: options.signalDBFS, baseAttenuationDB: sub)
        } else {
            lowPair = nil
        }
        return try startJob(
            tool: "amr_calibration_measure",
            title: purpose.title + " · " + requested.map(\.displayName).joined(separator: L("、", ", "))
        ) { jobID in
            if purpose == .lfeInBand {
                let reference = try self.target(options.referenceID, c, r)
                c.startLFEInBand(
                    router: r, reference: reference, low: requested[0], signalDBFS: options.signalDBFS,
                    trialTrimDB: trial, referenceProbeBoostDB: referenceBoost,
                    automatic: args.flag("adaptive"),
                    maximumRounds: Int(args.number("rounds", 4)), alignmentBandCenters: bands,
                    delaySeconds: options.delaySeconds)
            } else {
                c.startWorkbench(
                    router: r, requested: requested, options: options, masterPoints: points,
                    lowFrequencyLevelPair: lowPair)
            }
            guard c.workbenchBusy else { throw CalibrationFailure(c.workbenchStatus) }
            while c.workbenchBusy {
                self.progress(jobID, c.workbenchStatus)
                // The child retains ownership until its playback restoration has finished.
                try? await Task.sleep(for: .milliseconds(200))
            }
            try Task.checkCancellation()
            let attempts =
                c.workspace.measurementWorkbenchGroups.first { $0.id == groupID }?.attempts.filter {
                    !beforeIDs.contains($0.id)
                } ?? []
            guard !attempts.isEmpty else { throw CalibrationFailure(c.workbenchStatus) }
            let result: [String: Any] = [
                "groupID": groupID.uuidString, "purpose": purpose.rawValue,
                "passed": attempts.allSatisfy { $0.outcome == .usable }, "message": c.workbenchStatus,
                "attempts": try MCPJSON.object(attempts),
            ]
            if !attempts.allSatisfy({ $0.outcome == .usable }) {
                throw CalibrationFailure(try MCPJSON.text(result))
            }
            return result
        }
    }
    func analysis(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        let action = try args.text("action")
        if action == "broadband_levels" {
            let channelIDs = args["channelIDs"] as? [String]
                ?? (args["channelID"] as? String).map { [$0] }
            let includeActiveFIR = args.flag("includeActiveFIR", true)
            let report = try c.estimateBroadbandESSTrims(
                router: r,
                channelIDs: channelIDs,
                includeActiveFIR: includeActiveFIR
            )
            return try MCPJSON.object(report)
        }
        if action == "crossover_optimize" {
            let channelIDs = args["channelIDs"] as? [String]
                ?? (args["channelID"] as? String).map { [$0] }
                ?? []
            let span = args.number("searchSpanMS", CrossoverPhaseOptimizer.defaultSearchSpanMS)
            var options = WorkbenchMeasurementOptions()
            options.masterDB = r.masterAttenuationDB
            if let signal = args["signalDBFS"] as? Double { options.signalDBFS = signal }
            if let refID = args["referenceID"] as? String { options.referenceID = refID }
            if let rawExclusion = args["mainsHumExclusion"] as? String,
               let exclusion = MainsHumFrequencyExclusion(rawValue: rawExclusion)
            {
                options.mainsHumExclusion = exclusion
            }
            let hasExplicitContext = args["signalDBFS"] != nil && args["referenceID"] != nil
            let result = try c.crossoverPhaseOptimization(
                router: r,
                channelIDs: channelIDs,
                options: options,
                searchSpanMS: span,
                matchCurrentPlaybackReceipt: !hasExplicitContext
            )
            return try MCPJSON.object(result)
        }
        if action == "rew" {
            c.checkREWAPI()
            return try startJob(tool: "amr_calibration_analysis", title: L("REW 連線檢查", "REW Connection Check")) { id in
                while c.rewConnectionStatus == L("檢查中…", "Checking…")
                    || c.rewConnectionStatus.lowercased().hasPrefix("checking")
                {
                    try await Task.sleep(for: .milliseconds(100))
                }
                self.progress(id, c.rewConnectionStatus)
                let rewReady = c.rewConnectionStatus == L("REW API 可用", "REW API available")
                    || (c.rewConnectionStatus.localizedCaseInsensitiveContains("REW API")
                        && (c.rewConnectionStatus.localizedCaseInsensitiveContains("available")
                            || c.rewConnectionStatus.localizedCaseInsensitiveContains("ready")
                            || c.rewConnectionStatus.localizedCaseInsensitiveContains("ok")))
                guard rewReady else {
                    throw CalibrationFailure(c.rewConnectionStatus)
                }
                return ["status": c.rewConnectionStatus]
            }
        }
        let ids: [MeasurementSessionID]
        if action == "exit_gates" {
            ids = scopedSessions(c).filter { $0.appliedFIRFilterID == nil }.map(\.id)
        } else {
            let id = MeasurementSessionID(rawValue: try args.text("sessionID"))
            guard scopedSessions(c).contains(where: { $0.id == id }) else {
                throw CalibrationFailure(L("此 Profile 沒有指定 session。", "Specified session not found in this Profile."))
            }
            ids = [id]
        }
        let profileID = c.activeProfile.id
        return try startJob(tool: "amr_calibration_analysis", title: L("Raw ESS／重複性分析", "Raw ESS / Repeatability Analysis")) { jobID in
            for id in ids {
                try Task.checkCancellation()
                guard c.activeProfile.id == profileID else { throw CalibrationFailure(L("Profile 已切換。", "Active Profile changed.")) }
                self.progress(jobID, L("分析 ", "Analyzing ") + id.rawValue)
                if action == "raw" {
                    c.reanalyzeRawESSSession(id)
                    while c.rawESSReanalysisRunning.contains(id) {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    guard let report = c.rawESSReanalysisReports[id], report.passed else {
                        throw CalibrationFailure(c.rawESSReanalysisErrors[id] ?? L("Raw 重分析未通過。", "Raw reanalysis did not pass."))
                    }
                } else {
                    _ = await withCheckedContinuation { continuation in
                        c.evaluateRawESSRepeatability(containing: id) { continuation.resume(returning: $0) }
                    }
                }
            }
            return [
                "sessions": ids.map(\.rawValue), "gates": try MCPJSON.object(c.rawESSExitGateReports),
                "errors": Dictionary(
                    uniqueKeysWithValues: ids.compactMap { id in
                        c.rawESSReanalysisErrors[id].map { (id.rawValue, $0) }
                    }),
            ]
        }
    }
    func output(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        let action = try args.text("action")
        if action != "import_measurement" || args.flag("resetTiming") { try requirePermission() }
        let old = c.workspace
        switch action {
        case "enable":
            guard let enabled = args["enabled"] as? Bool else { throw CalibrationFailure(L("缺少 enabled。", "Missing enabled.")) }
            c.updateActiveProfile { $0.playbackDSPEnabled = enabled }
        case "timing_apply":
            guard c.commonTimingPlanIsCurrent(router: r),
                c.activeProfile.commonTimingPlan?.appliedAt == nil
            else { throw CalibrationFailure(L("尚無相容且未套用的共同參考方案。", "No compatible, unapplied common-reference timing plan is available.")) }
            let phase = args.flag("phase")
            let polarity = args.flag("polarity", true)
            guard !phase || polarity else { throw CalibrationFailure(L("交越 All-pass 需同時採用其 Polarity。", "Crossover all-pass phase alignment also requires adopting its polarity.")) }
            c.applyCommonTiming(router: r, polarity: polarity, phase: phase)
            guard c.activeProfile.commonTimingPlan?.appliedAt != nil else {
                throw CalibrationFailure(c.commonTimingStatus)
            }
        case "timing_restore":
            guard c.commonTimingPlanIsCurrent(router: r, requireCurrentAnalysis: false),
                c.activeProfile.commonTimingPlan?.appliedAt != nil
            else { throw CalibrationFailure(L("沒有可復原的已套用方案。", "No applied timing plan available to restore.")) }
            c.restoreBeforeCommonTiming(router: r)
        case "match_levels": c.matchMeasuredLevelsToQuietest(router: r)
        case "lfe_restore":
            guard c.lfeLevelApplyUndo != nil else { throw CalibrationFailure(L("沒有本次可復原的 LFE 配對。", "No LFE level alignment from this session available to restore.")) }
            c.restoreLFELevelApplication()
        default:
            let selected = try channel(args.text("channelID"), c)
            switch action {
            case "update":
                c.updateChannel(id: selected.id) {
                    if let value = args["included"] as? Bool {
                        $0.isIncluded = value
                        $0.inclusionIsManual = true
                    }
                    if let value = args["role"] as? String {
                        $0.role = CalibrationChannelRole(rawValue: value)
                    }
                    if let value = args["trimDB"] as? Double { $0.levelTrimDB = value }
                    if let value = args["delayMS"] as? Double { $0.delayMilliseconds = value }
                    if let value = args["invertPolarity"] as? Bool { $0.invertPolarity = value }
                    if let value = args["phaseEnabled"] as? Bool { $0.phaseAlignmentEnabled = value }
                    if let value = args["phaseHz"] as? Double { $0.phaseReferenceFrequencyHz = value }
                    if let value = args["phaseDegrees"] as? Double { $0.phaseLagDegrees = value }
                    if let value = args["measuredSPL"] as? Double { $0.measuredLevelDBSPL = value }
                    if let value = args["notes"] as? String { $0.notes = value }
                }
            case "reset_timing":
                c.updateChannel(id: selected.id) {
                    $0.delayMilliseconds = 0
                    $0.invertPolarity = false
                    $0.phaseAlignmentEnabled = false
                    $0.phaseLagDegrees = 0
                    $0.timingCorrectionResetAt = Date()
                }
            case "import_measurement":
                let bankState = r.controller.playbackFIRHotSwapDiagnostics.state
                guard bankState == .stable || bankState == .unavailable else {
                    throw CalibrationFailure(L("Bank 正在切換，請等待穩定後再帶入。", "FIR Bank is transitioning. Wait for it to stabilize before importing measurements."))
                }
                let id = try measurementSource(for: selected, args: args, c, r)
                guard let session = scopedSessions(c).first(where: { $0.id == id }),
                    let report = c.rawESSReanalysisReports[id],
                    let speaker = selected.physicalSpeakerID,
                    let imported = OutputCorrectionMeasurement.importing(
                        into: selected, speakerID: speaker, session: session, report: report,
                        magnitudeEligible: c.drcMagnitudeEligibleMeasurementSessionIDs.contains(id),
                        profileCompatible: session.measurementPositionID
                            == c.activeProfile.measurementPositionID
                            && session.microphoneInputDeviceUID == c.activeProfile.measurementInputDeviceUID
                            && session.microphoneCalibrationAssetID
                                == c.activeMicrophoneCalibrationAsset()?.id
                            && session.microphoneOrientation == c.activeProfile.microphoneOrientation,
                        resetTiming: args.flag("resetTiming"))
                else {
                    throw CalibrationFailure(L("來源、Profile、Raw 分析或幅頻重複性尚未通過。請先執行 analysis/repeatability。", "Source, Profile, Raw analysis, or magnitude repeatability has not passed. Run analysis/repeatability first."))
                }
                c.updateChannel(id: selected.id) {
                    $0 = imported
                    if args["sessionID"] != nil { $0.essMeasurementSourceIsManual = true }
                }
                drcWorkspace?.linkMeasurementSession(id, to: speaker)
            case "level_alignment_remove":
                c.updateChannel(id: selected.id) {
                    $0.lowFrequencyLevelAlignment = nil
                    $0.lfeInBandAlignment = nil
                }
            case "lfe_apply":
                let low = try target(selected.id, c, r)
                let reference = try target(args.text("referenceID"), c, r)
                guard let attempt = c.inBandAttempt(for: low),
                    c.inBandCanApply(router: r, reference: reference, low: low, attempt: attempt)
                else { throw CalibrationFailure(L("本組 LFE 帶內品質、建議或目前播放條件不符。", "LFE in-band quality, recommendation, or current playback conditions do not match.")) }
                c.applyLFEInBand(router: r, reference: reference, low: low, attempt: attempt)
                guard
                    c.activeProfile.channels.first(where: { $0.id == low.channelID })?.lfeInBandAlignment
                        != selected.lfeInBandAlignment
                else { throw CalibrationFailure(c.workbenchStatus) }
            case "level_pair_apply":
                let low = try target(selected.id, c, r, bass: true)
                let reference = try target(args.text("referenceID"), c, r)
                guard
                    c.lowFrequencyLevelMatch(
                        router: r, reference: reference, low: low, options: c.workbenchOptions)?.canApply
                        == true
                else { throw CalibrationFailure(L("同組 Level 配對資料或播放條件不符。", "Level pairing data or current playback conditions do not match.")) }
                c.applyLowFrequencyLevelMatch(
                    router: r, reference: reference, low: low, options: c.workbenchOptions)
            case "peq_add": c.addFilter(channelID: selected.id)
            case "peq_update", "peq_remove":
                guard let id = UUID(uuidString: try args.text("filterID")),
                    selected.filters.contains(where: { $0.id == id })
                else { throw CalibrationFailure(L("找不到此 PEQ 設計紀錄。", "PEQ filter entry not found.")) }
                if action == "peq_remove" {
                    c.removeFilter(channelID: selected.id, filterID: id)
                } else {
                    c.updateFilter(channelID: selected.id, filterID: id) {
                        if let value = args["kind"] as? String,
                            let kind = CalibrationFilterKind(rawValue: value)
                        {
                            $0.kind = kind
                        }
                        if let value = args["enabled"] as? Bool { $0.isEnabled = value }
                        if let value = args["frequencyHz"] as? Double { $0.frequencyHz = value }
                        if let value = args["gainDB"] as? Double { $0.gainDB = value }
                        if let value = args["q"] as? Double { $0.q = value }
                    }
                }
            default: throw CalibrationFailure(L("未知輸出校正操作。", "Unknown output correction action."))
            }
        }
        try save(c, r, previous: old)
        return [
            "saved": true, "action": action, "profileID": c.activeProfile.id.uuidString,
            "channels": try MCPJSON.object(c.activeProfile.channels),
        ]
    }
}

@MainActor
extension CalibrationMCPController {
    func measurementSource(
        for channel: CalibrationChannel, args: [String: Any],
        _ c: CalibrationWorkspaceStore, _ r: RouterStore
    ) throws -> MeasurementSessionID {
        guard let speaker = channel.physicalSpeakerID else { throw CalibrationFailure(L("此輸出尚未指派實體喇叭。", "No physical speaker is assigned to this output.")) }
        let explicit = (args["sessionID"] as? String).map { MeasurementSessionID(rawValue: $0) }
        let manual =
            channel.essMeasurementSourceIsManual == true ? channel.essMeasurementSourceSessionID : nil
        let lane = r.controller.stagedFIRPlaybackDeployment?.lanes.first {
            $0.lane.speakerID == speaker && $0.lane.endpointBinding.deviceUID == channel.endpoint.deviceUID
                && $0.lane.endpointBinding.channel == channel.endpoint.channel
        }
        let bankSource = c.workspace.firFilters.first { $0.id == lane?.lane.filterID }?.measurementSessionID
        let preferred =
            explicit ?? manual ?? bankSource ?? drcWorkspace?.linkedMeasurementSessionID(for: speaker)
        let sessions = scopedSessions(c)
        let compatible = Set(
            sessions.filter {
                $0.measurementPositionID == c.activeProfile.measurementPositionID
                    && $0.microphoneInputDeviceUID == c.activeProfile.measurementInputDeviceUID
                    && $0.microphoneCalibrationAssetID == c.activeMicrophoneCalibrationAsset()?.id
                    && $0.microphoneOrientation == c.activeProfile.microphoneOrientation
            }.map(\.id))
        guard
            let source = OutputCorrectionMeasurement.resolve(
                speakerID: speaker,
                endpoint: .init(deviceUID: channel.endpoint.deviceUID, channel: channel.endpoint.channel),
                sampleRate: channel.endpoint.sampleRate, sessions: sessions,
                preferredSessionIDs: preferred.map { [$0] } ?? [], compatibleSessionIDs: compatible)
        else {
            throw CalibrationFailure(L("沒有目前 Bank／DRC 的相容量測來源。請讀取此輸出的 session。", "No compatible measurement source for the current Bank/DRC. Read sessions for this output."))
        }
        return source.id
    }
}

@MainActor
extension CalibrationWorkspaceStore {
    func matchMeasuredLevelsToQuietest(router: RouterStore, routedEndpointIDs: Set<String>? = nil) {
        var routed = routedEndpointIDs ?? Set<String>()
        if routedEndpointIDs == nil {
            var offset = 0
            for uid in router.configuration.selectedOutputDeviceUIDs {
                guard let device = router.catalog.devices.first(where: { $0.uid == uid }) else { continue }
                for channel in activeProfile.channels where channel.endpoint.deviceUID == uid {
                    if router.routedOutputIndices.contains(offset + channel.endpoint.channel - 1) {
                        routed.insert(channel.id)
                    }
                }
                offset += device.outputChannelCount
            }
        }
        let eligible = activeProfile.channels.filter {
            $0.isIncluded && ($0.measuredLevelDBSPL != nil || $0.automaticRelativeLevelDBFS != nil)
                && (routed.contains($0.id) || $0.inclusionIsManual == true)
                && ($0.role ?? .unassigned) != .unassigned
        }
        let full = eligible.filter { !($0.role ?? .unassigned).isLowFrequency }.compactMap {
            $0.automaticRelativeLevelDBFS ?? $0.measuredLevelDBSPL
        }.min()
        let low = eligible.filter {
            ($0.role ?? .unassigned).isLowFrequency && $0.effectiveLowFrequencyAlignmentDB == nil
        }.compactMap { $0.automaticRelativeLevelDBFS ?? $0.measuredLevelDBSPL }.min()
        updateActiveProfile { profile in
            for i in profile.channels.indices {
                let channel = profile.channels[i]
                let role = channel.role ?? .unassigned
                guard channel.isIncluded, channel.effectiveLowFrequencyAlignmentDB == nil,
                    role != .unassigned,
                    routed.contains(channel.id) || channel.inclusionIsManual == true,
                    let level = channel.automaticRelativeLevelDBFS ?? channel.measuredLevelDBSPL,
                    let reference = role.isLowFrequency ? low : full
                else { continue }
                profile.channels[i].levelTrimDB = min(0, reference - level)
            }
        }
    }
}

@MainActor
extension CalibrationMCPController {
    func automatic(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        var options = c.automatic.options
        if let signal = args["signalDBFS"] as? Double { options.probeDBFS = signal }
        if let sub = args["subCeilingDB"] as? Double { options.subCeilingOverrideDB = sub }
        if let cut = args["cutLimitDB"] as? Double { options.cutLimitDB = cut }
        if let taps = args["tapCount"] as? Int {
            guard [8192, 32768, 131072].contains(taps) else {
                throw CalibrationFailure(L("自動校準使用 8192、32768 或 131072 taps。", "Auto-calibration supports 8192, 32768, or 131072 taps."))
            }
            options.taps = taps
        }
        if let rounds = args["rounds"] as? Int { options.rounds = rounds }
        if let timing = args["timing"] as? Bool { options.timing = timing }
        if let bass = args["verifyBass"] as? Bool { options.verifyBass = bass }
        if try args.text("action") == "configure" {
            c.automatic.options = options
            return try MCPJSON.object(options)
        }
        let pair = try c.automatic.pair(c, r)
        try requirePermission(
            signal: options.probeDBFS,
            sub: options.subCeilingOverrideDB ?? c.automatic.ceiling(c, low: pair.1),
            masters: [r.masterAttenuationDB])
        c.automatic.options = options
        try c.automatic.arm(c, r)
        guard let token = c.automatic.armed else { throw CalibrationFailure(L("無法產生自動校準方案。", "Unable to prepare auto-calibration plan.")) }
        try c.automatic.start(c, r, token: token)
        guard let id = c.automatic.report?.id else { throw CalibrationFailure(L("自動校準未啟動。", "Auto-calibration did not start.")) }
        return try monitorAutomatic(id, c, r)
    }
    func lowFrequency(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        guard args["positionID"] as? String == c.activeProfile.measurementPositionID?.rawValue,
            let position = c.activeProfile.measurementPositionID,
            let ids = args["channelIDs"] as? [String]
        else { throw CalibrationFailure(L("請指定目前的聆聽位置與輸出。", "Specify the active listening position and output channels.")) }
        let targets = try ids.map { try target($0, c, r) }
        guard targets.allSatisfy({ $0.role.isLowFrequency }) else {
            throw CalibrationFailure(L("專用流程只接受 LFE／SUB。", "The dedicated low-frequency workflow only accepts LFE/SUB channels."))
        }
        let level = args.number("levelDBFS", min(-30, maximumSignalDBFS))
        let sweep = args.number("sweepDBFS", min(-30, maximumSignalDBFS))
        let sub = args.number(
            "subAttenuationDB",
            min(maximumSubDB, c.activeProfile.effectiveLowFrequencyLevelProbeAttenuationDB))
        try requirePermission(
            signal: max(level, sweep),
            sub: max(sub, c.activeProfile.effectiveLowFrequencyLevelProbeAttenuationDB),
            masters: [r.masterAttenuationDB])
        if let raw = args["groupID"] as? String {
            guard let id = UUID(uuidString: raw),
                c.workspace.measurementWorkbenchGroups.contains(where: {
                    $0.id == id && $0.profileID == c.activeProfile.id
                })
            else { throw CalibrationFailure(L("找不到目前 Profile 的量測組。", "Measurement group not found in the active Profile.")) }
            c.workbenchGroupID = id
        } else if c.workbenchGroup == nil {
            c.newWorkbenchGroup()
        }
        guard let groupID = c.workbenchGroupID else { throw CalibrationFailure(L("無法建立量測組。", "Unable to create measurement group.")) }
        let before = Set(c.workspace.measurementSessions.map(\.id))
        let references = c.workbenchTargets(router: r).filter { target in
            !target.role.isLowFrequency
                && c.activeProfile.channels.contains { channel in
                    channel.id == target.channelID && channel.automaticArrivalMilliseconds != nil
                        && (channel.automaticTimingConfidence ?? 0) >= 0.7
                }
        }.map(\.channelID)
        if let reference = args["referenceID"] as? String, !references.contains(reference) {
            throw CalibrationFailure(L("指定參考不是可用的全頻輸出。", "The specified reference is not an eligible full-range output."))
        }
        let original = c.workspace
        return try startJob(tool: "amr_calibration_low_frequency", title: L("LFE／SUB 專用量測", "Dedicated LFE / SUB Measurement")) { jobID in
            c.startLowFrequencyCalibration(
                router: r, targets: targets, preferredReferenceChannelID: args["referenceID"] as? String,
                eligibleReferenceChannelIDs: references, delaySeconds: Int(args.number("delaySeconds", 10)),
                levelSignalDBFS: level,
                sweepSignalDBFS: sweep, subSweepAttenuationDB: sub, applyCorrections: args.flag("apply"))
            guard c.measurementEngineBusy else {
                throw CalibrationFailure(c.lowFrequencyCalibrationPhase.label)
            }
            while c.measurementEngineBusy {
                self.progress(jobID, c.lowFrequencyCalibrationPhase.label)
                try? await Task.sleep(for: .milliseconds(200))
            }
            let sessions = c.workspace.measurementSessions.filter { !before.contains($0.id) }
            for target in targets {
                var attempt = MeasurementWorkbenchAttempt(
                    purpose: .before, positionID: position, channelID: target.channelID,
                    channelName: target.displayName, contextSignature: "dedicated-low-frequency/\(sub)")
                attempt.sessionIDs = sessions.filter {
                    $0.endpointBinding.deviceUID
                        == c.activeProfile.channels.first(where: { $0.id == target.channelID })?.endpoint
                        .deviceUID
                        && $0.endpointBinding.channel
                            == c.activeProfile.channels.first(where: { $0.id == target.channelID })?.endpoint
                            .channel
                }.map(\.id)
                attempt.rawAssetIDs = sessions.filter { attempt.sessionIDs.contains($0.id) }.flatMap(
                    \.rawAssetIDs)
                attempt.outcome =
                    Task.isCancelled ? .cancelled : attempt.sessionIDs.isEmpty ? .failed : .usable
                attempt.detail = L("專用低頻單次錄音，DRC 幅頻仍需另查重複性。", "Dedicated low-frequency single capture; DRC magnitude still requires a separate repeatability check. ") + c.lowFrequencyCalibrationPhase.label
                try c.recordWorkbench(attempt, groupID: groupID)
            }
            if Task.isCancelled {
                if args.flag("apply") {
                    c.updateActiveProfile { profile in
                        for i in profile.channels.indices {
                            guard
                                let saved = original.profiles.first(where: { $0.id == profile.id })?.channels
                                    .first(
                                        where: { $0.id == profile.channels[i].id })
                            else { continue }
                            profile.channels[i].levelTrimDB = saved.levelTrimDB
                            profile.channels[i].delayMilliseconds = saved.delayMilliseconds
                            profile.channels[i].invertPolarity = saved.invertPolarity
                            profile.channels[i].phaseAlignmentEnabled = saved.phaseAlignmentEnabled
                            profile.channels[i].phaseReferenceFrequencyHz = saved.phaseReferenceFrequencyHz
                            profile.channels[i].phaseLagDegrees = saved.phaseLagDegrees
                        }
                    }
                    try c.saveNow()
                    r.applyCalibrationProfile(c.activeProfile)
                }
                throw CancellationError()
            }
            if args.flag("apply") { r.applyCalibrationProfile(c.activeProfile) }
            guard case .completed = c.lowFrequencyCalibrationPhase else {
                throw CalibrationFailure(c.lowFrequencyCalibrationPhase.label)
            }
            return [
                "groupID": groupID.uuidString, "sessions": sessions.map { $0.id.rawValue },
                "status": c.lowFrequencyCalibrationPhase.label,
            ]
        }
    }
}
