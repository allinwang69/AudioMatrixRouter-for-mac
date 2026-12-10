import AudioMatrixCore
import Darwin
import Foundation

private struct LatestRawESSContext {
    var store: CalibrationConfigurationStore
    var workspace: CalibrationWorkspace
    var groupID: ESSRepeatabilityGroupID
    var sessions: [MeasurementProvenance]
    var reports: [RawESSReanalysisReport]
    var repeatability: ESSRepeatabilityReport
    var exitGate: RawESSExitGateReport
}

private func latestRawESSContext() throws -> LatestRawESSContext {
    let store = CalibrationConfigurationStore()
    let workspace = store.load()
    guard let anchor = workspace.measurementSessions
        .filter({ ESSRepeatabilityAnalyzer.groupID(for: $0) != nil })
        .sorted(by: {
            $0.createdAt == $1.createdAt
                ? $0.id.rawValue > $1.id.rawValue
                : $0.createdAt > $1.createdAt
        })
        .first,
          let groupID = ESSRepeatabilityAnalyzer.groupID(for: anchor) else {
        throw NSError(
            domain: "AudioMatrixProbe.RawESS",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "找不到具有完整 repeatability provenance 的 Raw ESS session。"]
        )
    }
    let sessions = ESSRepeatabilityAnalyzer.latestPair(
        in: workspace.measurementSessions.filter {
            ESSRepeatabilityAnalyzer.groupID(for: $0) == groupID
        }
    )
    guard sessions.count == 2 else {
        throw NSError(
            domain: "AudioMatrixProbe.RawESS",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "最新同條件群組不足兩次 Raw ESS session。"]
        )
    }
    var seenAssetIDs = Set<UUID>()
    let assets = workspace.profiles.flatMap(\.assets).filter {
        seenAssetIDs.insert($0.id).inserted
    }
    var reports: [RawESSReanalysisReport] = []
    for session in sessions {
        guard let microphoneAssetID = session.microphoneCalibrationAssetID,
              let microphoneAsset = assets.first(where: {
                  $0.id == microphoneAssetID && $0.kind == .microphoneCalibration
              }) else {
            throw NSError(
                domain: "AudioMatrixProbe.RawESS",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "找不到 session 綁定的 microphone calibration asset。"]
            )
        }
        let curve = try MicrophoneCalibrationCurve(
            contentsOf: store.assetsDirectoryURL.appendingPathComponent(
                microphoneAsset.storedFilename
            )
        )
        let lowFrequencyRole = workspace.physicalSpeakers.first(where: {
            $0.id == session.physicalSpeakerID
        })?.role?.isLowFrequency == true
        let report = try RawESSSessionReanalyzer.reanalyze(
            session: session,
            assets: assets,
            assetsDirectoryURL: store.assetsDirectoryURL,
            microphoneCalibration: curve.points,
            lowFrequencyRole: lowFrequencyRole
        )
        reports.append(report)
    }
    let repeatability = try ESSRepeatabilityAnalyzer.evaluate(
        groupID: groupID,
        reports: reports
    )
    let exitGate = RawESSExitGateAnalyzer.evaluate(
        groupID: groupID,
        sessions: sessions,
        reanalysisReports: reports,
        repeatabilityReport: repeatability
    )
    return .init(
        store: store,
        workspace: workspace,
        groupID: groupID,
        sessions: sessions,
        reports: reports,
        repeatability: repeatability,
        exitGate: exitGate
    )
}

private func runLatestRawESSReanalysis() throws {
    let context = try latestRawESSContext()
    for (session, report) in zip(context.sessions, context.reports) {
        print(String(
            format: "session=%@ rawArrival=%.6f ms pilotNormalized=%.6f ms SNR=%.2f dB pass=%@",
            session.id.rawValue,
            report.arrivalMilliseconds,
            report.transportNormalizedArrivalMilliseconds ?? .nan,
            report.quality.signalToNoiseDB,
            report.passed ? "true" : "false"
        ))
    }
    print(String(
        format: "repeatability=%@ magnitude=%@ timing=%@ arrivalSpread=%.6f ms magnitudeRMS=%.3f dB magnitudeP95=%.3f dB minimumSNR=%.2f dB",
        context.repeatability.passed ? "PASS" : "FAIL",
        context.repeatability.magnitudePassed ? "PASS" : "FAIL",
        context.repeatability.timingPassed ? "PASS" : "FAIL",
        context.repeatability.arrivalSpreadMilliseconds,
        context.repeatability.magnitudeRMSSpreadDB,
        context.repeatability.magnitudeP95SpreadDB,
        context.repeatability.minimumSignalToNoiseDB
    ))
    for reason in context.repeatability.failureReasons { print("reason=\(reason)") }
    print("exitGate=\(context.exitGate.passed ? "PASS" : "FAIL") magnitude=\(context.exitGate.magnitudePassed ? "PASS" : "FAIL") timing=\(context.exitGate.timingPassed ? "PASS" : "FAIL")")
}

private func runLatestMinimumPhasePreview() throws {
    let context = try latestRawESSContext()
    guard context.exitGate.magnitudePassed,
          let session = context.sessions.first,
          let report = context.reports.first(where: { $0.sessionID == session.id }),
          let speaker = context.workspace.physicalSpeakers.first(where: {
              $0.id == session.physicalSpeakerID
          }) else {
        throw NSError(
            domain: "AudioMatrixProbe.MinimumPhasePreview",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "最新 Raw group 未通過 exit gate 或找不到 speaker。"]
        )
    }
    var admittedCount = 0
    for tapCount in [4_096, 8_192, 16_384, 32_768] {
        var configuration = MinimumPhaseDRCConfiguration(
            sampleRate: report.captureSampleRate,
            tapCount: tapCount,
            lowerCorrectionFrequencyHz: 20,
            upperCorrectionFrequencyHz: 500,
            maximumBoostDB: 0,
            maximumCutDB: 10,
            deepNullDepthDB: 8,
            targetCurve: .init(points: [
                .init(frequencyHz: 20, gainDB: 3),
                .init(frequencyHz: 100, gainDB: 1.65),
                .init(frequencyHz: 1_000, gainDB: 0),
                .init(frequencyHz: 10_000, gainDB: -1),
                .init(frequencyHz: 20_000, gainDB: -2)
            ])
        )
        configuration.regularization = .init(
            lowFrequencyStrength: 1,
            highFrequencyStrength: 0.25
        )
        let result = try MinimumPhaseDRCSolver.design(
            measuredResponse: report.repeatabilityFrequencyResponse,
            configuration: configuration
        )
        let admission: String
        do {
            _ = try MinimumPhaseFIRAdmission.validate(
                session: session,
                speaker: speaker,
                exitGateReport: context.exitGate,
                reanalysisReport: report,
                configuration: configuration,
                result: result
            )
            admittedCount += 1
            admission = "PASS"
        } catch {
            admission = "FAIL(\(error.localizedDescription))"
        }
        print(String(
            format: "preview=%@ speaker=%@ taps=%d rate=%.0f boost=%.3f/%.3f dB cut=%.3f dB trim=%.3f dB predictionRMS=%.6f dB predictionMax=%.6f dB @ %.3f Hz",
            admission,
            speaker.name,
            tapCount,
            result.sampleRate,
            result.maximumDesignedBoostDB,
            result.maximumRealizedBoostDB,
            result.maximumDesignedCutDB,
            result.requiredInputTrimDB,
            result.rmsPredictionErrorDB,
            result.maximumPredictionErrorDB,
            result.maximumPredictionErrorFrequencyHz
        ))
    }
    guard admittedCount > 0 else {
        throw NSError(
            domain: "AudioMatrixProbe.MinimumPhasePreview",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "所有可選 tap count 都未通過 admission。"]
        )
    }
}

private func runLatestSinglePointPlaybackValidation() throws {
    let context = try latestRawESSContext()
    let router = ConfigurationStore().load()
    let assets = context.workspace.profiles.flatMap(\.assets)
    let validations = FIRCoefficientAssetCatalog.validate(
        filters: context.workspace.firFilters,
        calibrationAssets: assets,
        assetsDirectoryURL: context.store.assetsDirectoryURL
    )
    let validatedByFilterID = Dictionary(
        validations.compactMap { validation in
            validation.validatedAsset.map { (validation.filterID, $0) }
        },
        uniquingKeysWith: { first, _ in first }
    )
    let eligibleSessionIDs = Set(context.exitGate.magnitudePassed ? context.exitGate.sessionIDs : [])
    guard let filter = context.workspace.firFilters
        .filter({
            !$0.isValidationFixture
                && $0.trialRunID == nil
                && $0.minimumPhaseDesign != nil
                && eligibleSessionIDs.contains($0.measurementSessionID)
                && abs($0.sampleRate - router.sampleRate) < 0.5
                && router.selectedOutputDeviceUIDs.contains($0.endpointBinding.deviceUID)
        })
        .max(by: { $0.createdAt < $1.createdAt }) else {
        throw NSError(
            domain: "AudioMatrixProbe.SinglePointPlayback",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey:
                "找不到同時符合最新 Raw evidence、引擎取樣率與目前輸出裝置的真實 FIR。"]
        )
    }
    let base = FIRBankPlanner.makePlan(
        speakers: context.workspace.physicalSpeakers,
        filters: context.workspace.firFilters,
        availableCoefficientAssetIDs: Set(validatedByFilterID.values.map(\.calibrationAssetID)),
        allowedOutputDeviceUIDs: Set(router.selectedOutputDeviceUIDs),
        sampleRate: router.sampleRate,
        headroomPolicy: .init(inputTrimDB: 0, maximumDesignedBoostDB: 0),
        partitionSize: router.bufferFrameSize
    )
    let plan = SingleSpeakerDRCPlaybackPlanner.makePlan(
        base: base,
        filter: filter,
        assetValidated: validatedByFilterID[filter.id] != nil,
        sourceEligible: eligibleSessionIDs.contains(filter.measurementSessionID)
    )
    let catalog = AudioCatalog()
    RunLoop.main.run(until: Date().addingTimeInterval(0.20))
    var playbackDevices = catalog.devices
    if router.selectedOutputDeviceUIDs.count == 1,
       let uid = router.selectedOutputDeviceUIDs.first,
       uid.hasPrefix("~:AMS2_Aggregate:"),
       !playbackDevices.contains(where: { $0.uid == uid }) {
        // The app-owned aggregate exists only while the Router control plane
        // is alive. For a stopped, external dry-run its persisted flattened
        // Matrix output count is the authoritative channel topology.
        playbackDevices.append(.init(
            id: 0,
            uid: uid,
            name: "Persisted Router Aggregate",
            manufacturer: "Audio Matrix Router dry-run",
            inputChannelCount: 0,
            outputChannelCount: router.matrixOutputCount,
            nominalSampleRate: router.sampleRate,
            availableSampleRates: [.init(
                minimum: router.sampleRate,
                maximum: router.sampleRate
            )],
            isDefaultInput: false,
            isDefaultOutput: false
        ))
    }
    let summedHeadroom = try FIRPlaybackDeploymentBuilder.summedHeadroomReport(
        plan: plan,
        validatedAssets: validatedByFilterID,
        configuration: router,
        devices: playbackDevices
    )
    let cachedEvidence = FIRAdmissionEvidenceStore().latestCompatible(
        sampleRate: router.sampleRate,
        callbackFrames: router.bufferFrameSize,
        outputDeviceUIDs: router.selectedOutputDeviceUIDs,
        laneCount: plan.lanes.count,
        tapCount: plan.maximumTapCount,
        partitionSize: plan.partitionSize
    )
    print(String(
        format: "singlePointPlayback=%@ filter=%@ rate=%.0f taps=%d endpoint=%@#%d trim=%.3f dB correction=%d delta=%d latency=%.3f ms",
        plan.canLoad ? "PASS" : "FAIL",
        filter.id.rawValue,
        filter.sampleRate,
        filter.tapCount,
        filter.endpointBinding.deviceUID,
        filter.endpointBinding.channel,
        plan.headroomPolicy.inputTrimDB,
        plan.correctionLaneCount,
        plan.deltaLaneCount,
        plan.latencyMilliseconds
    ))
    print("cachedIOProcEvidence=\(cachedEvidence == nil ? "MISSING" : "PASS")")
    for lane in plan.lanes {
        print("lane=\(lane.speakerName) endpoint=\(lane.endpointBinding.deviceUID)#\(lane.endpointBinding.channel) mode=\(lane.mode.rawValue) filter=\(lane.filterID?.rawValue ?? "none") trim=\(String(format: "%.3f", lane.headroomTrimDB)) dB")
    }
    for issue in plan.issues {
        print("issue=\(issue.isBlocking ? "BLOCKING" : "INFO") \(issue.id): \(issue.message)")
    }
    print(String(
        format: "summedHeadroom=%@ maximumEndToEndPeak=%.9f (%+.6f dB)",
        summedHeadroom.isSafe ? "PASS" : "FAIL",
        summedHeadroom.maximumEndToEndPeakBound,
        summedHeadroom.maximumEndToEndPeakBound > 0
            ? 20 * log10(summedHeadroom.maximumEndToEndPeakBound) : -.infinity
    ))
    for lane in summedHeadroom.lanes where !lane.issues.isEmpty {
        print("headroomIssue=OUT\(lane.logicalOutputIndex + 1) \(lane.issues.joined(separator: " · "))")
    }
    guard plan.canLoad,
          plan.correctionLaneCount == 1,
          summedHeadroom.isSafe,
          cachedEvidence != nil else {
        throw NSError(
            domain: "AudioMatrixProbe.SinglePointPlayback",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "單點 playback plan 未通過。"]
        )
    }
}

private func runLatestSinglePointAfterValidation() throws {
    let store = CalibrationConfigurationStore()
    let workspace = store.load()
    guard let filter = workspace.firFilters
        .filter({ !$0.isValidationFixture && $0.trialRunID == nil && $0.minimumPhaseDesign != nil })
        .max(by: { $0.createdAt < $1.createdAt }),
          let source = workspace.measurementSessions.first(where: {
              $0.id == filter.measurementSessionID
          }),
          let groupID = ESSRepeatabilityAnalyzer.groupID(for: source) else {
        throw NSError(
            domain: "AudioMatrixProbe.SinglePointAfter",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "找不到最新真實 FIR 或其 Before session。"]
        )
    }
    var seenAssetIDs = Set<UUID>()
    let assets = workspace.profiles.flatMap(\.assets).filter {
        seenAssetIDs.insert($0.id).inserted
    }
    func reanalyze(_ session: MeasurementProvenance) throws -> RawESSReanalysisReport {
        guard let microphoneAssetID = session.microphoneCalibrationAssetID,
              let microphoneAsset = assets.first(where: {
                  $0.id == microphoneAssetID && $0.kind == .microphoneCalibration
              }) else {
            throw NSError(
                domain: "AudioMatrixProbe.SinglePointAfter",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "找不到 session 綁定的 microphone calibration asset。"]
            )
        }
        let curve = try MicrophoneCalibrationCurve(
            contentsOf: store.assetsDirectoryURL.appendingPathComponent(
                microphoneAsset.storedFilename
            )
        )
        let lowFrequencyRole = workspace.physicalSpeakers.first(where: {
            $0.id == session.physicalSpeakerID
        })?.role?.isLowFrequency == true
        return try RawESSSessionReanalyzer.reanalyze(
            session: session,
            assets: assets,
            assetsDirectoryURL: store.assetsDirectoryURL,
            microphoneCalibration: curve.points,
            lowFrequencyRole: lowFrequencyRole
        )
    }
    let beforePair = ESSRepeatabilityAnalyzer.latestPair(
        in: workspace.measurementSessions.filter {
            ESSRepeatabilityAnalyzer.groupID(for: $0) == groupID
        }
    )
    let beforeReports = try beforePair.map(reanalyze)
    let repeatability = try ESSRepeatabilityAnalyzer.evaluate(
        groupID: groupID,
        reports: beforeReports
    )
    let exitGate = RawESSExitGateAnalyzer.evaluate(
        groupID: groupID,
        sessions: beforePair,
        reanalysisReports: beforeReports,
        repeatabilityReport: repeatability
    )
    guard let sourceReport = beforeReports.first(where: { $0.sessionID == source.id }) else {
        throw NSError(
            domain: "AudioMatrixProbe.SinglePointAfter",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "FIR Before session 不在最新合格 pair。"]
        )
    }
    let afterSessions = workspace.measurementSessions
        .filter({
            $0.appliedFIRFilterID == filter.id
                && $0.verificationSourceSessionID == source.id
        })
        .sorted(by: { $0.createdAt > $1.createdAt })
    guard !afterSessions.isEmpty else {
        throw NSError(
            domain: "AudioMatrixProbe.SinglePointAfter",
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: "找不到此 FIR 的 After session。"]
        )
    }
    var passCount = 0
    for afterSession in afterSessions.prefix(2) {
        let afterReport = try reanalyze(afterSession)
        let report = try BeforeAfterDRCVerifier.evaluate(
            filter: filter,
            sourceSession: source,
            sourceReanalysis: sourceReport,
            sourceExitGate: exitGate,
            afterSession: afterSession,
            afterReanalysis: afterReport
        )
        if report.passed { passCount += 1 }
        print(String(
            format: "after=%@ result=%@ actionable=%d/%d targetRMS=%.3f->%.3f targetP95=%.3f->%.3f prediction=%.3fRMS/%.3fP95 level=%.3f(expected %.3f)",
            afterSession.id.rawValue,
            report.passed ? "PASS" : "FAIL",
            report.actionableFrequencyPointCount,
            report.evaluatedFrequencyPointCount,
            report.beforeTargetErrorRMSDB,
            report.afterTargetErrorRMSDB,
            report.beforeTargetErrorP95DB,
            report.afterTargetErrorP95DB,
            report.predictionAgreementRMSDB,
            report.predictionAgreementP95DB,
            report.observedBroadbandLevelShiftDB,
            report.expectedBroadbandLevelShiftDB
        ))
        for reason in report.failureReasons { print("reason=\(reason)") }
    }
    guard passCount == min(2, afterSessions.count) else {
        throw NSError(
            domain: "AudioMatrixProbe.SinglePointAfter",
            code: 5,
            userInfo: [NSLocalizedDescriptionKey: "最新 After 驗收仍未全部通過。"]
        )
    }
}

private func runCachedIOProcEvidenceValidation() throws {
    let store = CalibrationConfigurationStore()
    let workspace = store.load()
    let router = ConfigurationStore().load()
    let assets = workspace.profiles.flatMap(\.assets)
    let validations = FIRCoefficientAssetCatalog.validate(
        filters: workspace.firFilters,
        calibrationAssets: assets,
        assetsDirectoryURL: store.assetsDirectoryURL
    )
    let plan = FIRBankPlanner.makePlan(
        speakers: workspace.physicalSpeakers,
        filters: workspace.firFilters,
        availableCoefficientAssetIDs: Set(
            validations.compactMap { $0.validatedAsset?.calibrationAssetID }
        ),
        allowedOutputDeviceUIDs: Set(router.selectedOutputDeviceUIDs),
        sampleRate: router.sampleRate,
        partitionSize: router.bufferFrameSize
    )
    let restored = FIRAdmissionEvidenceStore().latestCompatible(
        sampleRate: router.sampleRate,
        callbackFrames: router.bufferFrameSize,
        outputDeviceUIDs: router.selectedOutputDeviceUIDs,
        laneCount: plan.lanes.count,
        tapCount: plan.maximumTapCount,
        partitionSize: plan.partitionSize
    )
    print(String(
        format: "cachedIOProcEvidence=%@ rate=%.0f requestedFrames=%d outputs=%d lanes=%d taps=%d partition=%d",
        restored == nil ? "MISSING" : "PASS",
        router.sampleRate,
        router.bufferFrameSize,
        router.selectedOutputDeviceUIDs.count,
        plan.lanes.count,
        plan.maximumTapCount,
        plan.partitionSize
    ))
    if let evidence = restored?.evidence {
        print("evidence=\(evidence.id.uuidString) created=\(evidence.createdAt) observedFrames=\(evidence.callbackFrames) workload=\(evidence.qualifiedLaneCount)x\(evidence.qualifiedTapCount) partition=\(evidence.qualifiedPartitionSize)")
    }
    guard restored != nil else {
        throw NSError(
            domain: "AudioMatrixProbe.CachedIOProcEvidence",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "目前播放條件沒有相容的已保存 IOProc evidence。"]
        )
    }
}

if CommandLine.arguments.dropFirst().contains("--reanalyze-latest") {
    do {
        try runLatestRawESSReanalysis()
        exit(EXIT_SUCCESS)
    } catch {
        fputs("Raw ESS reanalysis failed: \(error.localizedDescription)\n", stderr)
        exit(EXIT_FAILURE)
    }
}

if CommandLine.arguments.dropFirst().contains("--preview-latest-single-point") {
    do {
        try runLatestMinimumPhasePreview()
        exit(EXIT_SUCCESS)
    } catch {
        fputs("Minimum-phase preview failed: \(error.localizedDescription)\n", stderr)
        exit(EXIT_FAILURE)
    }
}

if CommandLine.arguments.dropFirst().contains("--validate-latest-single-point-playback") {
    do {
        try runLatestSinglePointPlaybackValidation()
        exit(EXIT_SUCCESS)
    } catch {
        fputs("Single-point playback validation failed: \(error.localizedDescription)\n", stderr)
        exit(EXIT_FAILURE)
    }
}

if CommandLine.arguments.dropFirst().contains("--validate-latest-single-point-after") {
    do {
        try runLatestSinglePointAfterValidation()
        exit(EXIT_SUCCESS)
    } catch {
        fputs("Single-point After validation failed: \(error.localizedDescription)\n", stderr)
        exit(EXIT_FAILURE)
    }
}

if CommandLine.arguments.dropFirst().contains("--validate-cached-ioproc-evidence") {
    do {
        try runCachedIOProcEvidenceValidation()
        exit(EXIT_SUCCESS)
    } catch {
        fputs("Cached IOProc evidence validation failed: \(error.localizedDescription)\n", stderr)
        exit(EXIT_FAILURE)
    }
}

let catalog = AudioCatalog()
RunLoop.main.run(until: Date().addingTimeInterval(0.15))

print("AudioMatrixProbe")
print("Devices: \(catalog.devices.count)")
for device in catalog.devices {
    let defaults = [device.isDefaultInput ? "default-in" : nil, device.isDefaultOutput ? "default-out" : nil]
        .compactMap { $0 }
        .joined(separator: ",")
    print("- \(device.name) | in=\(device.inputChannelCount) out=\(device.outputChannelCount) | \(Int(device.nominalSampleRate)) Hz | \(defaults)")
    print("  uid: \(device.uid)")
}

print("Running audio applications: \(catalog.processes.count)")
for process in catalog.processes {
    print("- \(process.name) | \(process.bundleID) | HAL objects=\(process.processObjectIDs.count)")
}

if let error = catalog.lastError {
    fputs("Catalog warning: \(error)\n", stderr)
}
