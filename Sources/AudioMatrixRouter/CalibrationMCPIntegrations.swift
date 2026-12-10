import AudioMatrixCore
import Foundation

@MainActor
extension CalibrationMCPController {
    func bass(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        if try args.text("action") == "read" { return try MCPJSON.object(r.bassManagementSettings) }
        try requirePermission()
        guard let p = args["settings"] as? [String: Any] else {
            throw CalibrationFailure(L("缺少 settings。", "Missing settings."))
        }
        var settings = r.bassManagementSettings
        if let value = p["enabled"] as? Bool { settings.enabled = value }
        if let value = p["integratedHeadroom"] as? Bool { settings.integratedHeadroom = value }
        if let value = p["comparisonLevelMatch"] as? Bool { settings.comparisonLevelMatch = value }
        if let value = p["subChannelID"] as? String {
            settings.subEndpoint = try channel(value, c).endpoint
        }
        if let values = p["mains"] as? [[String: Any]] {
            settings.mains = try values.map {
                .init(
                    endpoint: try channel($0.text("channelID"), c).endpoint,
                    crossoverHz: $0.number("crossoverHz", 80))
            }
            guard Set(settings.mains.map(\.id)).count == settings.mains.count else {
                throw CalibrationFailure(L("主聲道重複。", "Duplicate main speaker channel."))
            }
        }
        if let value = p["highPassOrder"] as? String {
            settings.highPassOrder = value == "linkwitzRiley2" ? .linkwitzRiley2 : .linkwitzRiley4
        }
        if let value = p["lowPassOrder"] as? String {
            settings.lowPassOrder = value == "linkwitzRiley2" ? .linkwitzRiley2 : .linkwitzRiley4
        }
        if let value = p["lfeCutoffHz"] as? Double { settings.lfeCutoffHz = value }
        if let value = p["routeLFE"] as? Bool { settings.routeLFE = value }
        if let value = p["redirectedGainDB"] as? Double { settings.redirectedGainDB = value }
        if let value = p["lfeGainDB"] as? Double { settings.lfeGainDB = value }
        r.applyBassManagement(settings)
        guard r.bassManagementSettings == settings else {
            throw CalibrationFailure(r.bassManagementStatus)
        }
        return ["settings": try MCPJSON.object(settings), "status": r.bassManagementStatus]
    }
    func asset(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        let action = try args.text("action")
        if action == "import" {
            try requirePermission()
            let source = try localFile(args, existing: true)
            guard let kind = CalibrationAssetKind(rawValue: try args.text("kind")) else {
                throw CalibrationFailure(L("未知資產種類。", "Unknown asset kind."))
            }
            if let endpoint = args["channelID"] as? String { _ = try channel(endpoint, c) }
            let orientation = (args["orientation"] as? String).flatMap(
                CalibrationMicrophoneOrientation.init(rawValue:))
            let imported = try c.importLocalAsset(
                from: source, kind: kind, endpointID: args["channelID"] as? String, orientation: orientation
            )
            return try MCPJSON.object(imported)
        }
        guard let id = UUID(uuidString: try args.text("id")),
            let asset = c.activeProfile.assets.first(where: { $0.id == id }),
            asset.storedFilename == URL(fileURLWithPath: asset.storedFilename).lastPathComponent
        else { throw CalibrationFailure(L("找不到此 Profile 的資產。", "Asset not found in this Profile.")) }
        if action == "export" {
            let url = try localFile(args, existing: false)
            try FileManager.default.copyItem(
                at: c.rawMeasurementAssetsDirectoryURL.appendingPathComponent(asset.storedFilename), to: url
            )
            return ["assetID": id.uuidString, "path": url.path]
        }
        try requirePermission()
        guard args.flag("confirm"),
            !c.workspace.measurementSessions.contains(where: { $0.rawAssetIDs.contains(id) }),
            !c.workspace.firFilters.contains(where: { $0.coefficientAssetID == id })
        else { throw CalibrationFailure(L("刪除需 confirm=true。FIR 或 Raw 仍引用的資產需保留。", "Deletion requires confirm=true. Assets still referenced by FIR or Raw captures must be kept.")) }
        c.removeAsset(asset)
        guard !c.activeProfile.assets.contains(where: { $0.id == id }) else {
            throw CalibrationFailure(c.lastError ?? L("移除失敗。", "Removal failed."))
        }
        r.applyCalibrationProfile(c.activeProfile)
        return ["removed": id.uuidString]
    }
    func recording(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        if try args.text("action") == "analyze" {
            r.programRecording.loadLatestAnalysis()
            guard let analysis = r.programRecording.analysis else {
                throw CalibrationFailure(L("尚無已保存的同步錄音。", "No saved program recording yet."))
            }
            return try MCPJSON.object(analysis)
        }
        try requirePermission()
        let ids = args["channelIDs"] as? [String] ?? c.workbenchTargets(router: r).map(\.channelID)
        let outputs = try ids.map { try target($0, c, r).outputIndex }
        guard
            let microphone = r.catalog.devices.first(where: {
                $0.uid == c.activeProfile.measurementInputDeviceUID && $0.inputChannelCount > 0
            }),
            Int(args.number("microphoneChannel", 1)) <= microphone.inputChannelCount
        else { throw CalibrationFailure(L("找不到 Profile 麥克風或指定輸入聲道。", "Profile microphone or specified input channel not found.")) }
        let previous = r.programRecording.latestDirectory
        return try startJob(tool: "amr_calibration_recording", title: L("AMR 與麥克風同步錄音", "AMR & Microphone Program Recording")) { jobID in
            r.programRecording.start(
                router: r, calibration: c, microphone: microphone,
                microphoneChannel: Int(args.number("microphoneChannel", 1)), outputs: outputs,
                seconds: args.number("seconds", 10), note: args["note"] as? String ?? L("MCP 同步錄音", "MCP Program Recording"))
            guard r.programRecording.isBusy else { throw CalibrationFailure(r.programRecording.status) }
            while r.programRecording.isBusy {
                self.progress(jobID, r.programRecording.status)
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard let directory = r.programRecording.latestDirectory, directory != previous,
                let analysis = r.programRecording.analysis
            else { throw CalibrationFailure(r.programRecording.status) }
            return [
                "directory": directory.path, "analysis": try MCPJSON.object(analysis),
                "status": r.programRecording.status,
            ]
        }
    }
    func diagnostics(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        let action = try args.text("action")
        let config = r.configuration
        if action.hasPrefix("lifecycle_") {
            guard let session = drcWorkspace?.firControlSession else {
                throw CalibrationFailure(L("FIR laboratory 尚未準備。", "FIR laboratory is not ready."))
            }
            switch action {
            case "lifecycle_load":
                guard session.loadOrReload() else { throw CalibrationFailure(session.lastMessage) }
            case "lifecycle_start":
                guard session.start() else { throw CalibrationFailure(session.lastMessage) }
            case "lifecycle_stop": session.stop()
            default: throw CalibrationFailure(L("未知 lifecycle 操作。", "Unknown lifecycle action."))
            }
            return ["state": session.state.rawValue, "message": session.lastMessage, "isolated": true]
        }
        if ["bank_start", "bank_stop", "bank_rollback"].contains(action) {
            guard let session = drcWorkspace?.firBankSession else {
                throw CalibrationFailure(L("FIR Bank laboratory 尚未準備。", "FIR Bank laboratory is not ready."))
            }
            switch action {
            case "bank_start":
                guard session.start() else { throw CalibrationFailure(session.lastMessage) }
            case "bank_rollback":
                guard session.rollback() else { throw CalibrationFailure(session.lastMessage) }
            default: session.stop()
            }
            return ["state": session.state.rawValue, "message": session.lastMessage, "isolated": true]
        }
        if ["fixtures_create", "fixtures_remove"].contains(action) {
            try requirePermission()
            let count =
                action == "fixtures_create"
                ? try c.installFIRValidationFixtures(
                    allowedOutputDeviceUIDs: Set(config.selectedOutputDeviceUIDs),
                    sampleRate: config.sampleRate)
                : try c.removeFIRValidationFixtures()
            return ["count": count, "playbackChanged": false]
        }
        let rate = config.sampleRate
        let frames = Int(
            r.controller.outputDiagnostics?.lastFrameCount ?? UInt32(config.bufferFrameSize))
        let taps = Int(args.number("tapCount", 32768))
        let seconds = args.number("seconds", 2)
        let filters = scopedFilters(c)
        let assets = c.activeProfile.assets
        let root = c.rawMeasurementAssetsDirectoryURL
        return try startJob(tool: "amr_calibration_diagnostics", title: action) { jobID in
            self.progress(jobID, L("離線運算中，\(action)", "Running offline computation: \(action)"))
            let (plan, verified): (FIRBankPlan?, [FIRFilterID: ValidatedFIRCoefficientAsset])
            if ["headroom", "bank_cost", "complex_mac", "activation", "bank_load"].contains(action) {
                let built = try await self.bankPlan([:], c, r)
                plan = built.0
                verified = built.1
            } else {
                plan = nil
                verified = [:]
            }
            if action == "bank_load" {
                guard let plan, let session = self.drcWorkspace?.firBankSession,
                    session.load(plan, validatedAssets: verified)
                else { throw CalibrationFailure(L("Bank laboratory 無法載入。", "Unable to load Bank laboratory.")) }
                return ["isolated": true, "plan": try MCPJSON.object(plan)]
            }
            let devices = r.catalog.devices
            return try await Task.detached(priority: .utility) { () throws -> Any in
                switch action {
                case "reference":
                    guard let report = FIRLaboratory.run() else {
                        throw CalibrationFailure(L("無法建立 FIR reference。", "Unable to build FIR reference."))
                    }
                    return [
                        "passed": report.allPassed, "deltaResidualRMS": report.deltaResidualRMS,
                        "knownDelay": report.knownDelaySamples,
                        "detectedDelay": report.detectedDelaySamples as Any? ?? NSNull(),
                        "partitionedResidualRMS": report.partitionedResidualRMS,
                    ]
                case "dual_bank":
                    let report = FIRDualBankCrossfadeLaboratory.run()
                    return [
                        "passed": report.allPassed,
                        "identicalMaximumResidual": report.identicalBankMaximumResidual,
                        "segmentationMaximumResidual": report.segmentationMaximumResidual,
                        "cancelReturnedToA": report.cancelReturnedToA,
                        "rollbackReturnedToA": report.rollbackReturnedToA,
                        "nonFiniteFailedClosed": report.nonFiniteFailedClosed,
                        "incompatibleLatencyRejected": report.incompatibleLatencyRejected,
                    ]
                case "long_run":
                    guard
                        let report = FIRLongRunValidation.run(
                            simulatedDurationSeconds: seconds, sampleRate: rate, tapCount: taps)
                    else { throw CalibrationFailure(L("離線長時間驗證失敗。", "Offline long-run validation failed.")) }
                    return [
                        "passed": report.passed, "tapCount": report.tapCount,
                        "residualRMS": report.residualRMS,
                        "maximumResidual": report.maximumResidual,
                        "discontinuities": report.discontinuityCount,
                        "nonFinite": report.nonFiniteSampleCount,
                    ]
                case "coefficients":
                    return FIRCoefficientAssetCatalog.validate(
                        filters: filters, calibrationAssets: assets, assetsDirectoryURL: root
                    ).map {
                        [
                            "filterID": $0.filterID.rawValue, "assetID": $0.calibrationAssetID.uuidString,
                            "valid": $0.isValid, "error": $0.errorMessage as Any? ?? NSNull(),
                        ]
                    }
                case "headroom":
                    let report = try FIRPlaybackDeploymentBuilder.summedHeadroomReport(
                        plan: plan!, validatedAssets: verified, configuration: config, devices: devices)
                    return [
                        "safe": report.isSafe, "issues": report.globalIssues,
                        "lanes": report.lanes.map {
                            [
                                "output": $0.logicalOutputIndex + 1,
                                "matrixAbsoluteSum": $0.matrixAbsoluteGainSum,
                                "endToEndPeakBound": $0.endToEndPeakBound,
                                "remainingHeadroomDB": $0.remainingHeadroomDecibels.isFinite
                                    ? $0.remainingHeadroomDecibels as Any : NSNull(), "issues": $0.issues,
                            ] as [String: Any]
                        },
                    ]
                case "activation":
                    guard
                        let report = FIRBankActivationValidator.validate(
                            plan: plan!, validatedAssets: verified)
                    else { throw CalibrationFailure(L("無法建立 Activation 測試 Bank。", "Unable to build activation test Bank.")) }
                    return [
                        "passed": report.passed, "lanes": report.laneCount,
                        "latencySamples": report.latencySamples, "dryResidual": report.maximumDryResidual,
                        "gainResidual": report.maximumCorrectionGainResidual,
                        "segmentationResidual": report.maximumSegmentationResidual,
                        "nonFinite": report.nonFiniteSampleCount, "overloads": report.overloadSampleCount,
                    ]
                case "fir_benchmark":
                    guard
                        let report = FIRPerformanceBenchmark.run(
                            simulatedDurationSeconds: seconds, tapCount: taps)
                    else { throw CalibrationFailure(L("FIR benchmark 失敗。", "FIR benchmark failed.")) }
                    return [
                        "tapCount": report.tapCount, "partitionSize": report.partitionSize,
                        "simulatedDeadlinesPassed": report.metEverySimulatedDeadline,
                        "results": report.results.map {
                            [
                                "sampleRate": $0.sampleRate, "callbackFrames": $0.callbackFrames,
                                "averagePercent": $0.averageDeadlineUtilizationPercent,
                                "maximumPercent": $0.peakDeadlineUtilizationPercent,
                                "simulatedMisses": $0.simulatedDeadlineMissCount,
                            ] as [String: Any]
                        },
                    ]
                case "matrix_benchmark":
                    guard
                        let report = MatrixMixMicrobenchmark.run(
                            sampleRate: rate, callbackFrames: frames,
                            inputChannelCount: config.matrixInputCount,
                            outputChannelCount: config.matrixOutputCount, actualGains: config.matrixGains)
                    else { throw CalibrationFailure(L("Matrix benchmark 失敗。", "Matrix benchmark failed.")) }
                    return [
                        "scenarios": report.scenarios.map {
                            [
                                "title": $0.title, "numericalTolerancePassed": $0.numericalTolerancePassed,
                                "timings": $0.timings.map {
                                    [
                                        "backend": $0.backend.rawValue, "averageUS": $0.averageMicroseconds,
                                        "p99US": $0.p99Microseconds,
                                        "p99Percent": $0.p99DeadlineUtilizationPercent,
                                    ] as [String: Any]
                                },
                            ] as [String: Any]
                        }
                    ]
                case "bank_cost":
                    guard
                        let report = FIRBankRealtimeCostBenchmark.run(
                            sampleRate: rate, callbackFrames: frames, laneCount: plan!.lanes.count,
                            simulatedDurationSeconds: seconds, tapCount: plan!.maximumTapCount,
                            partitionSize: plan!.partitionSize)
                    else { throw CalibrationFailure(L("Bank cost 失敗。", "Bank cost benchmark failed.")) }
                    return [
                        "recommendation": report.recommendation,
                        "results": report.results.map {
                            [
                                "mode": $0.mode.rawValue, "averageUS": $0.averageMicroseconds,
                                "p99US": $0.p99Microseconds, "p99Percent": $0.p99DeadlineUtilizationPercent,
                                "misses": $0.simulatedDeadlineMissCount,
                            ] as [String: Any]
                        },
                    ]
                case "complex_mac":
                    guard
                        let report = FIRComplexMACABBenchmark.run(
                            sampleRate: rate, callbackFrames: frames, simulatedDurationSeconds: seconds,
                            tapCount: plan!.maximumTapCount, partitionSize: plan!.partitionSize)
                    else { throw CalibrationFailure(L("Complex MAC benchmark 失敗。", "Complex MAC benchmark failed.")) }
                    return [
                        "decision": report.decision,
                        "numericalTolerancePassed": report.numericalTolerancePassed,
                        "scalarP99US": report.scalar.p99Microseconds,
                        "vdspP99US": report.vdsp.p99Microseconds,
                        "rms": report.residualRMS, "maximumResidual": report.maximumResidual,
                    ]
                default: throw CalibrationFailure(L("未知診斷。", "Unknown diagnostics action."))
                }
            }.value
        }
    }
}
