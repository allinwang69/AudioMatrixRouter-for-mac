import AudioMatrixCore
import Foundation

struct MCPDRCPreview {
    var id = UUID()
    var signature: String
    var sessionID: MeasurementSessionID
    var speakerID: PhysicalSpeakerID
    var configuration: MinimumPhaseDRCConfiguration
    var result: MinimumPhaseDRCResult
    var ledger: OutputGainLedger
    var headroom: DRCHeadroomBudget
}

@MainActor
extension CalibrationMCPController {
    func designConfiguration(_ args: [String: Any], rate: Double, low: Bool) throws
        -> MinimumPhaseDRCConfiguration
    {
        let p = args["settings"] as? [String: Any] ?? [:]
        let taps = Int(p.number("tapCount", 32768))
        guard FIRDesignTapLimits.selectableTapCounts.contains(taps) else {
            throw CalibrationFailure(L("請使用工具清單中的有效 taps，最高 131072。", "Use a valid tap count from the tool schema, up to 131072."))
        }
        let bass = p.number("bassLiftDB", 3)
        let treble = p.number("trebleDB", -2)
        var config = MinimumPhaseDRCConfiguration(
            sampleRate: rate, tapCount: taps,
            lowerCorrectionFrequencyHz: p.number("lowerHz", 20),
            upperCorrectionFrequencyHz: p.number("upperHz", low ? 120 : 500),
            maximumBoostDB: p.number("maximumBoostDB", 0), maximumCutDB: p.number("maximumCutDB", 10),
            deepNullDepthDB: p.number("deepNullDB", 18),
            targetCurve: .init(points: [
                .init(frequencyHz: 20, gainDB: bass), .init(frequencyHz: 100, gainDB: bass * 0.55),
                .init(frequencyHz: 1000, gainDB: 0), .init(frequencyHz: 10000, gainDB: treble * 0.5),
                .init(frequencyHz: 20000, gainDB: treble),
            ]))
        guard config.lowerCorrectionFrequencyHz < config.upperCorrectionFrequencyHz,
            config.upperCorrectionFrequencyHz < rate / 2
        else { throw CalibrationFailure(L("修正頻帶起終點或取樣率不符。", "Correction band bounds or sample rate are invalid.")) }
        config.tonalTargetOwnership = .roomCorrectionOnly
        if p.flag("regularization", true) {
            config.regularization = .init(
                lowFrequencyStrength: p.number("lowStrength", 1),
                highFrequencyStrength: p.number("highStrength", 0.25))
            config.regularization?.strengthPoints = [
                .init(frequencyHz: 20, strength: p.number("lowStrength", 1)),
                .init(frequencyHz: 200, strength: p.number("lowMidStrength", 0.75)),
                .init(frequencyHz: 1000, strength: p.number("midStrength", 0.5)),
                .init(frequencyHz: 5000, strength: p.number("highStrength", 0.25)),
                .init(frequencyHz: 20000, strength: p.number("highStrength", 0.25)),
            ]
        }
        return config
    }
    func drc(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        let action = try args.text("action")
        if action == "save" {
            guard let id = UUID(uuidString: try args.text("previewID")), let preview = previews[id] else {
                throw CalibrationFailure(L("找不到設計預覽，請先執行 preview／optimize。", "Design preview not found. Run preview or optimize first."))
            }
            try requireUnchanged(preview.signature)
            let filter: FIRFilterProvenance
            filter = try c.saveMinimumPhaseFIR(
                sessionID: preview.sessionID, configuration: preview.configuration,
                result: preview.result, headroomDesignReceipt: preview.ledger)
            previews[id] = nil
            drcWorkspace?.singlePointPlaybackFilterID = filter.id
            drcWorkspace?.drcSolverResult = preview.result
            drcWorkspace?.drcSolverResultConfiguration = preview.configuration
            drcWorkspace?.drcSolverResultSessionID = preview.sessionID
            drcWorkspace?.linkMeasurementSession(preview.sessionID, to: preview.speakerID)
            return ["filter": try MCPJSON.object(filter), "saved": true, "playbackChanged": false]
        }
        let session: MeasurementProvenance
        if action == "multi_preview" {
            throw CalibrationFailure(L("公開版本僅開放單點 DRC 流程。", "The public build enables single-point DRC workflows only."))
        }
        let id = MeasurementSessionID(rawValue: try args.text("sessionID"))
        guard let found = scopedSessions(c).first(where: { $0.id == id }),
            found.appliedFIRFilterID == nil,
            found.measurementPositionID == c.activeProfile.measurementPositionID,
            found.microphoneCalibrationAssetID == c.activeMicrophoneCalibrationAsset()?.id,
            c.drcMagnitudeEligibleMeasurementSessionIDs.contains(id)
        else { throw CalibrationFailure(L("Session 與目前位置／麥克風不符，或尚未通過幅頻重複性。請先 analysis/repeatability。", "Session does not match the current listening position or microphone, or has not passed magnitude repeatability. Run analysis/repeatability first.")) }
        session = found
        guard let report = c.rawESSReanalysisReports[session.id],
            let channel = c.activeProfile.channels.first(where: {
                $0.physicalSpeakerID == session.physicalSpeakerID
            }),
            let target = try? target(channel.id, c, r),
            let ledger = r.gainLedger(forOutput: target.outputIndex),
            let budget = ledger.designBudget(
                requestedMaximumBoostDB: (args["settings"] as? [String: Any])?.number("maximumBoostDB", 0)
                    ?? 0)
        else { throw CalibrationFailure(L("Raw 分析、輸出身分或 Headroom 尚未具備。", "Raw analysis, output identity, or headroom budget is not ready.")) }
        var config = try designConfiguration(
            args, rate: report.captureSampleRate, low: target.role.isLowFrequency)
        config.maximumBoostDB = min(config.maximumBoostDB, budget.permittedMaximumBoostDB)
        let expected = try signature(c, r)
        let measured = report.repeatabilityFrequencyResponse
        let frozen = config
        return try startJob(
            tool: "amr_calibration_drc",
            title: L("單點 FIR 設計", "Single-Point FIR Design")
        ) { jobID in
            self.progress(jobID, L("離線計算 \(frozen.tapCount) taps", "Computing \(frozen.tapCount) taps offline"))
            let (result, configuration) = try await Task.detached(priority: .userInitiated) {
                () -> (MinimumPhaseDRCResult, MinimumPhaseDRCConfiguration) in
                if action == "optimize" {
                    let optimized = try DRCAutoFIROptimizer.design(
                        measuredResponse: measured, baseConfiguration: frozen, headroom: budget)
                    return (optimized.result, optimized.configuration)
                }
                return (
                    try MinimumPhaseDRCSolver.design(measuredResponse: measured, configuration: frozen),
                    frozen
                )
            }.value
            try self.requireUnchanged(expected)
            let preview = MCPDRCPreview(
                signature: expected, sessionID: session.id, speakerID: session.physicalSpeakerID,
                configuration: configuration, result: result, ledger: ledger, headroom: budget)
            self.storePreview(preview)
            return [
                "previewID": preview.id.uuidString, "sessionID": session.id.rawValue,
                "speakerID": session.physicalSpeakerID.rawValue,
                "configuration": try MCPJSON.object(configuration),
                "admissible": MinimumPhaseFIRAdmission.predictionPassed(result),
                "designedBoostDB": result.maximumDesignedBoostDB,
                "realizedBoostDB": result.maximumRealizedBoostDB, "inputTrimDB": result.requiredInputTrimDB,
                "predictionRMSDB": result.rmsPredictionErrorDB,
                "predictionMaximumDB": result.maximumPredictionErrorDB,
                "target": try MCPJSON.object(result.targetResponse),
                "predicted": try MCPJSON.object(result.predictedResponse),
            ] as [String: Any]
        }
    }

    func bankPlan(_ args: [String: Any], _ c: CalibrationWorkspaceStore, _ r: RouterStore)
        async throws -> (FIRBankPlan, [FIRFilterID: ValidatedFIRCoefficientAsset])
    {
        var filters = scopedFilters(c).filter {
            !$0.isValidationFixture && $0.trialRunID == nil && $0.sampleRate == r.configuration.sampleRate
        }
        if let ids = args["filterIDs"] as? [String] {
            guard Set(ids).isSubset(of: Set(filters.map { $0.id.rawValue })),
                Set(filters.filter { ids.contains($0.id.rawValue) }.map(\.physicalSpeakerID)).count
                    == ids.count
            else { throw CalibrationFailure(L("FIR 不相容、重複喇叭或仍在試驗中。", "FIR filter is incompatible, duplicates a speaker, or is still in trial.")) }
            filters = filters.filter { ids.contains($0.id.rawValue) }
        }
        let frozen = filters
        let assets = c.activeProfile.assets
        let root = c.rawMeasurementAssetsDirectoryURL
        let validations = await Task.detached(priority: .utility) {
            FIRCoefficientAssetCatalog.validate(
                filters: frozen, calibrationAssets: assets, assetsDirectoryURL: root)
        }.value
        let verified = Dictionary(
            uniqueKeysWithValues: validations.compactMap { value in
                value.validatedAsset.map { (value.filterID, $0) }
            })
        var plan = FIRBankPlanner.makePlan(
            speakers: c.workspace.physicalSpeakers, filters: filters,
            availableCoefficientAssetIDs: Set(verified.values.map(\.calibrationAssetID)),
            allowedOutputDeviceUIDs: Set(r.configuration.selectedOutputDeviceUIDs),
            sampleRate: r.configuration.sampleRate,
            headroomPolicy: .init(inputTrimDB: 0, maximumDesignedBoostDB: 0),
            maximumTapCount: FIRDesignTapLimits.maximumTapCount, rightSizeAllocation: true)
        for i in plan.lanes.indices {
            guard let id = plan.lanes[i].filterID, let filter = filters.first(where: { $0.id == id })
            else { continue }
            let design = filter.minimumPhaseDesign
            plan.lanes[i].headroomTrimDB = min(
                design?.requiredInputTrimDB ?? 0,
                -max(design?.maximumDesignedBoostDB ?? 0, design?.maximumRealizedBoostDB ?? 0))
        }
        guard plan.canLoad, plan.lanes.contains(where: { $0.filterID != nil }),
            plan.lanes.compactMap(\.filterID).allSatisfy({ verified[$0] != nil })
        else { throw CalibrationFailure(plan.issues.map(\.message).joined(separator: " · ")) }
        return (plan, verified)
    }

    func playback(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        let action = try args.text("action")
        if action != "plan" { try requirePermission() }
        if action == "plan" || action == "admit" {
            let expected = try signature(c, r)
            return try startJob(
                tool: "amr_calibration_playback",
                title: action == "plan"
                    ? L("建立 FIR Bank 計畫", "Build FIR Bank Plan")
                    : L("FIR Bank 硬體 Admission", "FIR Bank Hardware Admission")
            ) { jobID in
                let (plan, verified) = try await self.bankPlan(args, c, r)
                try self.requireUnchanged(expected)
                if action == "plan" {
                    return [
                        "plan": try MCPJSON.object(plan), "validatedFilters": verified.keys.map(\.rawValue),
                    ]
                }
                self.progress(jobID, L("執行離線成本及真實 IOProc 驗證", "Running offline cost benchmark and real IOProc verification"))
                let deployment = try await CalibrationFIRAdmission.prepare(
                    c, r, plan: plan, verified: verified
                ) { try self.requireUnchanged(expected) }
                try self.requireUnchanged(expected)
                self.storeBank(deployment)
                return ["bankID": deployment.id.uuidString, "deployment": try MCPJSON.object(deployment)]
            }
        }
        switch action {
        case "wet":
            let d = r.controller.playbackFIRDiagnostics
            guard d.installed, d.automaticDryFallbackCount == 0 else {
                throw CalibrationFailure(L("FIR 未安裝或已自動回退，請檢查播放證據。", "FIR is not installed or has automatically fallen back to dry. Check playback evidence."))
            }
            r.controller.setPlaybackFIRWetMix(
                args.number("mix", 1), rampMilliseconds: args.number("rampMS", 50))
        case "routing":
            guard let enabled = args["enabled"] as? Bool else {
                throw CalibrationFailure(L("routing 操作需明確指定 enabled（true／false）。", "The routing action requires an explicit enabled boolean (true/false)."))
            }
            if !enabled {
                r.controller.setPlaybackFIRWetMix(0, rampMilliseconds: args.number("rampMS", 50))
            } else {
                let bank: FIRPlaybackDeployment
                if let rawBankID = args["bankID"] as? String {
                    guard let id = UUID(uuidString: rawBankID) else {
                        throw CalibrationFailure(L("bankID 格式無效。", "Invalid bankID format."))
                    }
                    if let value = banks[id] {
                        bank = value
                    } else if let staged = r.controller.stagedFIRPlaybackDeployment, staged.id == id {
                        bank = staged
                    } else {
                        throw CalibrationFailure(L("找不到指定的 bankID；請重新執行 admit 取得有效 bankID。", "Specified bankID not found; run admit again to obtain a valid bankID."))
                    }
                } else if let value = r.controller.stagedFIRPlaybackDeployment {
                    bank = value
                } else {
                    throw CalibrationFailure(L("請先執行 admit 並提供 bankID。", "Run admit first and provide a bankID."))
                }
                let before = r.controller.stagedFIRPlaybackDeployment
                let running = r.state.isRunning
                let previousWet = r.controller.playbackFIRDiagnostics.targetWetMix
                return try startJob(tool: "amr_calibration_playback", title: L("FIR Routing 接入播放", "Engage FIR Routing Playback")) { jobID in
                    do {
                        if r.state.isRunning { r.stop() }
                        try r.controller.stageFIRPlayback(bank)
                        r.startOrStop()
                        guard r.state.isRunning else { throw CalibrationFailure(r.state.label) }
                        self.progress(jobID, L("等待新 Bank 的實際硬體回呼", "Waiting for real hardware callback on new Bank"))
                        var matched = false
                        for _ in 0..<40 {
                            try Task.checkCancellation()
                            let d = r.controller.playbackFIRDiagnostics
                            let frames = Int(r.controller.outputDiagnostics?.lastFrameCount ?? 0)
                            if d.installed && frames == bank.qualifiedCallbackFrames {
                                matched = true
                                break
                            }
                            try await Task.sleep(for: .milliseconds(50))
                        }
                        guard matched else { throw CalibrationFailure(L("FIR 未安裝或實際回呼與證據不符。", "FIR is not installed or the actual hardware callback does not match admission evidence.")) }
                        r.controller.setPlaybackFIRWetMix(1, rampMilliseconds: 50)
                        return ["bankID": bank.id.uuidString, "installed": true, "targetWetMix": 1]
                    } catch {
                        if r.controller.stagedFIRPlaybackDeployment?.id == bank.id {
                            r.stop()
                            if let before {
                                try r.controller.stageFIRPlayback(before)
                            } else {
                                try r.controller.clearStagedFIRPlayback()
                            }
                            if running {
                                r.startOrStop()
                                r.controller.setPlaybackFIRWetMix(previousWet, rampMilliseconds: 50)
                            }
                        }
                        throw error
                    }
                }
            }
        case "stage", "hot_swap":
            guard let id = UUID(uuidString: try args.text("bankID")), let bank = banks[id] else {
                throw CalibrationFailure(L("找不到本次已驗證 Bank。", "Admitted Bank from this session not found."))
            }
            if action == "stage" {
                try r.controller.stageFIRPlayback(bank)
            } else {
                try r.controller.hotSwapFIRPlayback(bank, rampMilliseconds: args.number("rampMS", 250))
            }
        case "rollback":
            try r.controller.rollbackFIRPlayback(rampMilliseconds: args.number("rampMS", 250))
        case "clear": try r.controller.clearStagedFIRPlayback()
        case "soak":
            return try startJob(tool: "amr_calibration_playback", title: L("FIR 真實播放 Soak", "FIR Live Playback Soak")) { jobID in
                r.firPlaybackSoakMonitor.start(
                    controller: r.controller, requestedSeconds: Int(args.number("seconds", 60)),
                    appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                    appBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")
                guard r.firPlaybackSoakMonitor.isRunning else {
                    throw CalibrationFailure(r.firPlaybackSoakMonitor.message)
                }
                while r.firPlaybackSoakMonitor.isRunning {
                    self.progress(jobID, r.firPlaybackSoakMonitor.message)
                    try? await Task.sleep(for: .milliseconds(200))
                }
                try Task.checkCancellation()
                guard let evidence = r.firPlaybackSoakMonitor.evidence else {
                    throw CalibrationFailure(r.firPlaybackSoakMonitor.message)
                }
                return [
                    "evidence": try MCPJSON.object(evidence), "message": r.firPlaybackSoakMonitor.message,
                ]
            }
        default: throw CalibrationFailure(L("未知播放操作。停止進行中的工作請使用 amr_calibration_stop。", "Unknown playback action. Use amr_calibration_stop to stop an active job."))
        }
        return [
            "action": action, "installed": r.controller.playbackFIRDiagnostics.installed,
            "targetWetMix": r.controller.playbackFIRDiagnostics.targetWetMix,
            "stagedBankID": r.controller.stagedFIRPlaybackDeployment?.id.uuidString as Any? ?? NSNull(),
        ]
    }
}
