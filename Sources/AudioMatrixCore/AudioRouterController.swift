import Combine
import CoreAudio
import Foundation

@MainActor
public final class AudioRouterController: ObservableObject {
    @Published public private(set) var state: RouterRunState = .stopped
    @Published public private(set) var inputLabels: [String] = [L("IN 1 · 未綁定", "IN 1 · Unbound")]
    @Published public private(set) var outputLabels: [String] = [L("OUT 1 · 未綁定", "OUT 1 · Unbound")]
    @Published public private(set) var stagedFIRPlaybackDeployment: FIRPlaybackDeployment?
    @Published public private(set) var matrixHeadroomProtectionGeneration: UInt64 = 0
    @Published public private(set) var matrixHeadroomProtectionMessage: String?

    public let matrixDSP: MatrixDSP
    private let tapController = ProcessTapController()
    private let tapInputController = TapInputDeviceController()
    private let auhalRouter: AUHALRouter
    private var runningConfiguration: RouterConfiguration?
    /// Optional control-thread journal, enabled only for a recording session.
    public var programRecordingCommandObserver: ((String, [String: Double]) -> Void)?
    private var activeFIRPlaybackDeployment: FIRPlaybackDeployment?
    private var pendingFIRPlaybackDeployment: FIRPlaybackDeployment?
    private var pendingDepartingFIRPlaybackDeployment: FIRPlaybackDeployment?
    private var rollbackFIRPlaybackDeployment: FIRPlaybackDeployment?
    private var pendingFIRHotSwapGeneration: UInt64?
    private var firHeadroomReportsByDeploymentID: [UUID: FIRSummedHeadroomReport] = [:]

    /// Small metadata receipt only; never scans FIR coefficients in a UI poll.
    public func firGainLedgerReferences(forOutput output: Int) -> [FIRGainLedgerReference] {
        let states: [(String, FIRPlaybackDeployment?)] = [
            ("active", activeFIRPlaybackDeployment), ("pending", pendingFIRPlaybackDeployment),
            ("departing", pendingDepartingFIRPlaybackDeployment),
            ("rollback", rollbackFIRPlaybackDeployment)
        ]
        return states.compactMap { state, bank in
            guard let bank, let lane = bank.lanes.first(where: { $0.logicalOutputIndex == output }) else { return nil }
            return .init(bankID: bank.id, filterID: lane.lane.filterID, state: state,
                         preTrimDB: lane.lane.mode == .correction ? lane.lane.headroomTrimDB : 0,
                         dryReferenceDB: lane.dryReferenceGainDB)
        }
    }

    public init() throws {
        let dsp = try MatrixDSP()
        matrixDSP = dsp
        auhalRouter = AUHALRouter(dsp: dsp)
    }

    public func start(
        configuration: RouterConfiguration,
        devices: [AudioDeviceDescriptor],
        processes: [AudioProcessDescriptor],
        useStagedFIRPlayback: Bool = true,
        initialOutputLevelTrimDB: [Double]? = nil,
        initialLFEPlaybackModes: [UInt32]? = nil,
        bassManagementPlan: BassManagementPlaybackPlan? = nil,
        measurementFrameCapacity: Int? = nil
    ) {
        stop()
        state = .starting

        do {
            var normalized = configuration
            normalized.normalize()

            let inputs = try Self.resolveDevices(
                normalized.selectedInputDeviceUIDs,
                from: devices
            )
            let outputs = try Self.resolveDevices(
                normalized.selectedOutputDeviceUIDs,
                from: devices
            )
            guard !outputs.isEmpty else { throw AudioRouterError.noOutputSelected }

            let matrixBundleIDs = normalized.appRoutes
                .filter { $0.isEnabled && $0.mode == .matrix }
                .map(\.bundleID)
            let taps = try tapController.createTaps(
                selectedBundleIDs: matrixBundleIDs,
                availableProcesses: processes,
                redirect: true
            )
            guard !inputs.isEmpty || !taps.isEmpty else { throw AudioRouterError.noInputSelected }

            var inputEndpoints = try inputs.map { descriptor -> AudioInputEndpoint in
                guard let device = try AudioHardwareSystem.shared.device(forUID: descriptor.uid) else {
                    throw AudioRouterError.noMatchingDevice(descriptor.uid)
                }
                return AudioInputEndpoint(
                    device: device,
                    name: descriptor.name,
                    channelCount: descriptor.inputChannelCount
                )
            }
            if let tapEndpoint = try tapInputController.create(taps: taps) {
                inputEndpoints.append(tapEndpoint)
            }
            let outputEndpoints = try outputs.map { descriptor in
                guard let device = try AudioHardwareSystem.shared.device(forUID: descriptor.uid) else {
                    throw AudioRouterError.noMatchingDevice(descriptor.uid)
                }
                return (device: device, descriptor: descriptor)
            }
            let inputCount = min(
                routerMaximumChannelCount,
                inputEndpoints.reduce(0) { $0 + $1.channelCount }
            )
            let outputCount = min(
                routerMaximumChannelCount,
                outputs.reduce(0) { $0 + $1.outputChannelCount }
            )
            let initialOutputTrimLinearGains: [Float]?
            if let initialOutputLevelTrimDB {
                guard initialOutputLevelTrimDB.count == outputCount else {
                    throw AudioRouterError.invalidConfiguration(
                        L("啟動前 Output trim snapshot 聲道數不符。", "Pre-start output trim snapshot channel count mismatch.")
                    )
                }
                guard let gains = DolbyLFEGainPolicy.playbackLinearGains(
                    decibels: initialOutputLevelTrimDB,
                    lfeModes: initialLFEPlaybackModes ?? Array(repeating: 0, count: outputCount)
                ) else {
                    throw AudioRouterError.invalidConfiguration(
                        L("啟動前 Output trim snapshot 包含非法增益。", "Pre-start output trim snapshot contains invalid gain values.")
                    )
                }
                initialOutputTrimLinearGains = gains
            } else {
                initialOutputTrimLinearGains = nil
            }
            normalized.resizeMatrix(inputCount: inputCount, outputCount: outputCount)
            let playbackDeployment = useStagedFIRPlayback
                ? stagedFIRPlaybackDeployment : nil
            try playbackDeployment?.validateForStart(configuration: normalized)
            try matrixDSP.configure(inputCount: inputCount, outputCount: outputCount)
            try matrixDSP.configureBass(bassManagementPlan)
            try matrixDSP.configureOutputCorrection(
                sampleRate: Float(normalized.sampleRate),
                maximumDelayMilliseconds: 100
            )
            try matrixDSP.configureMeasurement(
                maximumFrameCount: measurementFrameCapacity ?? CalibrationMeasurementBufferSizing.capacityFrameCount(
                    sampleRate: normalized.sampleRate
                )
            )
            matrixDSP.setAllGains(
                normalized.matrixGains,
                inputCount: inputCount,
                outputCount: outputCount
            )
            let layout = try auhalRouter.start(
                inputs: inputEndpoints,
                outputs: outputEndpoints,
                engineSampleRate: normalized.sampleRate,
                requestedBufferFrames: normalized.bufferFrameSize,
                firPlaybackDeployment: playbackDeployment,
                initialOutputTrimLinearGains: initialOutputTrimLinearGains,
                initialLFEPlaybackModes: initialLFEPlaybackModes
            )
            inputLabels = layout.inputLabels
            outputLabels = layout.outputLabels
            state = .running(
                sampleRate: normalized.sampleRate,
                bufferFrames: normalized.bufferFrameSize
            )
            runningConfiguration = normalized
            activeFIRPlaybackDeployment = playbackDeployment
            if let playbackDeployment {
                firHeadroomReportsByDeploymentID[playbackDeployment.id] =
                    FIRSummedHeadroomPlanner.evaluate(
                        deployment: playbackDeployment,
                        configuration: normalized
                    )
            }
            pendingFIRPlaybackDeployment = nil
            pendingDepartingFIRPlaybackDeployment = nil
            rollbackFIRPlaybackDeployment = nil
            pendingFIRHotSwapGeneration = nil
        } catch {
            auhalRouter.stop()
            tapInputController.destroy()
            tapController.destroyTaps()
            state = .failed(error.localizedDescription)
            runningConfiguration = nil
            activeFIRPlaybackDeployment = nil
        }
    }

    public func stop() {
        auhalRouter.stop()
        tapInputController.destroy()
        tapController.destroyTaps()
        runningConfiguration = nil
        activeFIRPlaybackDeployment = nil
        pendingFIRPlaybackDeployment = nil
        pendingDepartingFIRPlaybackDeployment = nil
        rollbackFIRPlaybackDeployment = nil
        pendingFIRHotSwapGeneration = nil
        firHeadroomReportsByDeploymentID.removeAll(keepingCapacity: true)
        state = .stopped
    }

    public func stopWithFailure(_ message: String) {
        stop()
        state = .failed(message)
    }

    @discardableResult
    public func setGain(output: Int, input: Int, linearGain: Float) -> Bool {
        let normalizedGain = linearGain.isFinite ? min(2, max(-2, linearGain)) : 0
        programRecordingCommandObserver?("matrix-gain-request", ["output": Double(output), "input": Double(input), "linearGain": Double(normalizedGain)])
        guard var configuration = runningConfiguration else {
            matrixDSP.setGain(output: output, input: input, linearGain: normalizedGain)
            return true
        }
        guard output >= 0, output < configuration.matrixOutputCount,
              input >= 0, input < configuration.matrixInputCount else { return false }
        configuration.matrixGains[output * configuration.matrixInputCount + input] = normalizedGain
        return applyRunningMatrixConfiguration(configuration)
    }

    @discardableResult
    public func setAllGains(_ gains: [Float]) -> Bool {
        programRecordingCommandObserver?("matrix-snapshot-request", ["crosspointCount": Double(gains.count)])
        let normalizedGains = RouterConfiguration.normalizedMatrix(
            gains,
            inputCount: matrixDSP.inputChannelCount,
            outputCount: matrixDSP.outputChannelCount
        )
        guard var configuration = runningConfiguration else {
            matrixDSP.setAllGains(
                normalizedGains,
                inputCount: matrixDSP.inputChannelCount,
                outputCount: matrixDSP.outputChannelCount
            )
            return true
        }
        guard normalizedGains.count == configuration.matrixInputCount
                * configuration.matrixOutputCount else { return false }
        configuration.matrixGains = normalizedGains
        return applyRunningMatrixConfiguration(configuration)
    }

    /// Read-only preflight for explicit whole-profile changes. Unlike the live
    /// editor's emergency-dry fallback, a rejected profile must change nothing.
    public func validateMatrixRoutingConfiguration(_ candidate: RouterConfiguration, checkingFIR: Bool = true) throws {
        guard candidate.matrixInputCount > 0, candidate.matrixInputCount <= routerMaximumChannelCount,
              candidate.matrixOutputCount > 0, candidate.matrixOutputCount <= routerMaximumChannelCount,
              candidate.matrixGains.count == candidate.matrixInputCount * candidate.matrixOutputCount,
              candidate.matrixGains.allSatisfy({ $0.isFinite && abs($0) <= 2 }) else {
            throw AudioRouterError.invalidConfiguration(
                L("Matrix Profile 尺寸或增益不合法。", "Invalid Matrix Profile dimensions or gain values.")
            )
        }
        guard state != .starting else {
            throw AudioRouterError.invalidConfiguration(
                L("請等待 Router 啟動完成。", "Please wait for the Router to finish starting.")
            )
        }
        guard state.isRunning else { return }
        guard let running = runningConfiguration,
              running.matrixInputCount == candidate.matrixInputCount,
              running.matrixOutputCount == candidate.matrixOutputCount,
              running.selectedInputDeviceUIDs == candidate.selectedInputDeviceUIDs,
              running.selectedOutputDeviceUIDs == candidate.selectedOutputDeviceUIDs,
              running.appRoutes.filter({ $0.isEnabled && $0.mode == .matrix }).map(\.bundleID)
                == candidate.appRoutes.filter({ $0.isEnabled && $0.mode == .matrix }).map(\.bundleID),
              matrixDSP.inputChannelCount == candidate.matrixInputCount,
              matrixDSP.outputChannelCount == candidate.matrixOutputCount else {
            throw AudioRouterError.invalidConfiguration(
                L("運作中的聲道與 Matrix 設定不同；請先停止 Router 並確認裝置。", "Active channels differ from Matrix settings; stop the Router and verify devices first.")
            )
        }
        guard checkingFIR else { return } // Saving metadata never changes playback.
        try MatrixRoutingPlaybackAdmission.validateFIR(configuration: candidate,
            deployments: [activeFIRPlaybackDeployment, pendingFIRPlaybackDeployment].compactMap { $0 },
            cachedReports: firHeadroomReportsByDeploymentID)
    }

    private func applyRunningMatrixConfiguration(
        _ configuration: RouterConfiguration
    ) -> Bool {
        guard let previous = runningConfiguration,
              previous.matrixInputCount == configuration.matrixInputCount,
              previous.matrixOutputCount == configuration.matrixOutputCount,
              previous.matrixGains.count == configuration.matrixGains.count,
              rejectUnmappedFIRRoutingIfNeeded(configuration: configuration) == false else {
            return false
        }
        let changed = configuration.matrixGains.indices.filter {
            configuration.matrixGains[$0] != previous.matrixGains[$0]
        }
        // Publish attenuation first. Although crosspoints are independent
        // atomics, every intermediate row therefore stays at or below the
        // larger of its old/new absolute sum; Safe Sum cannot create a brief
        // over-unity transition while several cells are updated.
        let ordered = changed.sorted { lhs, rhs in
            let lhsDecreases = abs(configuration.matrixGains[lhs])
                <= abs(previous.matrixGains[lhs])
            let rhsDecreases = abs(configuration.matrixGains[rhs])
                <= abs(previous.matrixGains[rhs])
            if lhsDecreases != rhsDecreases { return lhsDecreases }
            return lhs < rhs
        }
        for index in ordered {
            matrixDSP.setGain(
                output: index / configuration.matrixInputCount,
                input: index % configuration.matrixInputCount,
                linearGain: configuration.matrixGains[index]
            )
        }
        runningConfiguration = configuration
        enforceLiveFIRHeadroom(configuration: configuration)
        return true
    }

    private func rejectUnmappedFIRRoutingIfNeeded(
        configuration: RouterConfiguration
    ) -> Bool {
        let deployments = [activeFIRPlaybackDeployment, pendingFIRPlaybackDeployment]
            .compactMap { $0 }
        guard !deployments.isEmpty else { return false }
        for deployment in deployments {
            let mapped = Set(deployment.lanes.map(\.logicalOutputIndex))
            for output in 0..<configuration.matrixOutputCount where !mapped.contains(output) {
                let row = output * configuration.matrixInputCount
                let routed = (0..<configuration.matrixInputCount).contains {
                    abs(configuration.matrixGains[row + $0]) > 0.000_001
                }
                if routed {
                    matrixHeadroomProtectionGeneration &+= 1
                    matrixHeadroomProtectionMessage = L(
                        "OUT \(output + 1) 沒有 latency-matched FIR lane；Matrix 變更已拒絕。",
                        "OUT \(output + 1) has no latency-matched FIR lane; Matrix change rejected."
                    )
                    return true
                }
            }
        }
        return false
    }

    private func enforceLiveFIRHeadroom(configuration: RouterConfiguration) {
        let deployments = [activeFIRPlaybackDeployment, pendingFIRPlaybackDeployment]
            .compactMap { $0 }
        guard !deployments.isEmpty,
              playbackFIRDiagnostics.currentWetMix > 0
                || playbackFIRDiagnostics.targetWetMix > 0 else { return }
        let reports = deployments.map { deployment in
            let staticReport = firHeadroomReportsByDeploymentID[deployment.id]
                ?? FIRSummedHeadroomPlanner.evaluate(
                    deployment: deployment,
                    configuration: configuration
                )
            let report = FIRSummedHeadroomPlanner.reevaluateMatrix(
                report: staticReport,
                configuration: configuration
            )
            firHeadroomReportsByDeploymentID[deployment.id] = report
            return report
        }
        guard let unsafe = reports.first(where: { !$0.isSafe }) else { return }
        auhalRouter.emergencyDryPlaybackFIR()
        matrixHeadroomProtectionGeneration &+= 1
        matrixHeadroomProtectionMessage = L(
            "Matrix 變更超出 FIR headroom；所有 FIR bank 已在下一個 callback 強制 dry。 \(unsafe.blockingSummary)",
            "Matrix change exceeds FIR headroom; all FIR banks forced dry on the next callback. \(unsafe.blockingSummary)"
        )
    }

    public var inputDiagnostics: [AudioInputRuntimeDiagnostics] {
        auhalRouter.inputDiagnostics()
    }

    public var outputDiagnostics: AudioOutputRuntimeDiagnostics? {
        auhalRouter.outputDiagnostics()
    }

    public var deviceControlDiagnostics: [AudioDeviceControlRuntimeDiagnostics] {
        auhalRouter.deviceControlDiagnostics()
    }

    public var outputDeadlineMissEvents: [AudioOutputDeadlineMissEvent] {
        auhalRouter.outputDeadlineMissEvents()
    }

    public func startShadowIOProcProbe(
        backend: FIRShadowProbeBackend,
        targetCallbackCount: Int
    ) -> Bool {
        guard state.isRunning else { return false }
        return auhalRouter.startShadowIOProcProbe(
            backend: backend,
            targetCallbackCount: targetCallbackCount
        )
    }

    public var shadowIOProcProbeSnapshot: FIRShadowIOProcProbeSnapshot? {
        auhalRouter.shadowIOProcProbeSnapshot()
    }

    public func stageFIRPlayback(_ deployment: FIRPlaybackDeployment) throws {
        guard !state.isRunning && state != .starting else {
            throw FIRPlaybackDeploymentError.routerMustBeStopped
        }
        stagedFIRPlaybackDeployment = deployment
    }

    public func clearStagedFIRPlayback() throws {
        guard !state.isRunning && state != .starting else {
            throw FIRPlaybackDeploymentError.routerMustBeStopped
        }
        stagedFIRPlaybackDeployment = nil
    }

    public func setPlaybackFIRWetMix(_ target: Double, rampMilliseconds: Double = 50) {
        guard state.isRunning else { return }
        let sampleRate: Double
        if case .running(let rate, _) = state { sampleRate = rate } else { return }
        let frames = max(0, Int(sampleRate * max(0, rampMilliseconds) / 1_000))
        auhalRouter.setPlaybackFIRWetMix(Float(min(1, max(0, target))), rampFrames: frames)
        programRecordingCommandObserver?("fir-wet-mix-command", ["target": min(1, max(0, target)), "rampFrames": Double(frames)])
    }

    public func hotSwapFIRPlayback(
        _ deployment: FIRPlaybackDeployment,
        rampMilliseconds: Double = 250
    ) throws {
        guard case .running(let sampleRate, let bufferFrames) = state,
              let runningConfiguration else {
            throw FIRPlaybackDeploymentError.routerMustBeRunning
        }
        try deployment.validateForStart(configuration: runningConfiguration)
        guard auhalRouter.outputDiagnostics()?.lastFrameCount == UInt32(deployment.qualifiedCallbackFrames),
              activeFIRPlaybackDeployment?.qualifiedCallbackFrames == deployment.qualifiedCallbackFrames else {
            throw FIRPlaybackDeploymentError.evidenceTopologyMismatch
        }
        firHeadroomReportsByDeploymentID[deployment.id] =
            FIRSummedHeadroomPlanner.evaluate(
                deployment: deployment,
                configuration: runningConfiguration
            )
        let diagnostics = reconcileFIRHotSwapState()
        guard let activeFIRPlaybackDeployment,
              activeFIRPlaybackDeployment.partitionSize == deployment.partitionSize,
              activeFIRPlaybackDeployment.logicalOutputIndices
                == deployment.logicalOutputIndices else {
            throw FIRPlaybackDeploymentError.hotSwapRejected
        }
        guard diagnostics.state == .stable,
              playbackFIRDiagnostics.installed,
              playbackFIRDiagnostics.currentWetMix >= 0.999,
              playbackFIRDiagnostics.targetWetMix >= 0.999 else {
            throw FIRPlaybackDeploymentError.hotSwapRejected
        }
        let frames = max(
            bufferFrames,
            Int((sampleRate * max(10, rampMilliseconds) / 1_000).rounded())
        )
        let departing = activeFIRPlaybackDeployment
        guard auhalRouter.installPlaybackFIRCandidate(
            deployment, crossfadeFrames: frames) else {
            if !auhalRouter.playbackFIRHotSwapDiagnostics().rollbackBankAvailable {
                rollbackFIRPlaybackDeployment = nil
            }
            throw FIRPlaybackDeploymentError.hotSwapRejected
        }
        pendingFIRPlaybackDeployment = deployment
        pendingDepartingFIRPlaybackDeployment = departing
        rollbackFIRPlaybackDeployment = nil
        pendingFIRHotSwapGeneration = diagnostics.generation
    }

    @discardableResult
    public func cancelFIRPlaybackHotSwap() -> Bool {
        auhalRouter.cancelPlaybackFIRHotSwap()
    }

    public func rollbackFIRPlayback(rampMilliseconds: Double = 250) throws {
        let diagnostics = reconcileFIRHotSwapState()
        guard case .running(let sampleRate, let bufferFrames) = state,
              let rollback = rollbackFIRPlaybackDeployment else {
            throw FIRPlaybackDeploymentError.rollbackUnavailable
        }
        guard diagnostics.state == .stable, diagnostics.rollbackBankAvailable else {
            throw FIRPlaybackDeploymentError.rollbackUnavailable
        }
        let frames = max(
            bufferFrames,
            Int((sampleRate * max(10, rampMilliseconds) / 1_000).rounded())
        )
        guard auhalRouter.rollbackPlaybackFIRBank(crossfadeFrames: frames) else {
            throw FIRPlaybackDeploymentError.hotSwapRejected
        }
        pendingFIRPlaybackDeployment = rollback
        pendingDepartingFIRPlaybackDeployment = activeFIRPlaybackDeployment
        rollbackFIRPlaybackDeployment = nil
        pendingFIRHotSwapGeneration = diagnostics.generation
    }

    @discardableResult
    public func setOutputLevelTrimDB(
        _ decibels: Double,
        output: Int,
        rampMilliseconds: Double = 20
    ) -> Bool {
        guard case .running(let sampleRate, let bufferFrames) = state,
              let gain = OutputLevelTrimPolicy.linearGain(decibels: decibels),
              let rampFrames = OutputLevelTrimPolicy.rampFrameCount(
                sampleRate: sampleRate,
                bufferFrames: bufferFrames,
                requestedMilliseconds: rampMilliseconds
              ) else { return false }
        return auhalRouter.setOutputTrim(
            output: output,
            linearGain: gain,
            rampFrames: rampFrames
        )
    }

    public func clearOutputLevelTrims(rampMilliseconds: Double = 20) {
        guard case .running(let sampleRate, let bufferFrames) = state,
              let rampFrames = OutputLevelTrimPolicy.rampFrameCount(
                sampleRate: sampleRate,
                bufferFrames: bufferFrames,
                requestedMilliseconds: rampMilliseconds
              ) else { return }
        auhalRouter.clearOutputTrims(rampFrames: rampFrames)
    }

    @discardableResult
    public func setOutputLevelTrimSnapshotDB(
        _ decibels: [Double],
        rampMilliseconds: Double = 20
    ) -> Bool {
        guard case .running(let sampleRate, let bufferFrames) = state,
              decibels.count == matrixDSP.outputChannelCount,
              !decibels.isEmpty,
              let rampFrames = OutputLevelTrimPolicy.rampFrameCount(
                sampleRate: sampleRate,
                bufferFrames: bufferFrames,
                requestedMilliseconds: rampMilliseconds
              ) else { return false }
        let gains = decibels.compactMap { OutputLevelTrimPolicy.linearGain(decibels: $0) }
        guard gains.count == decibels.count else { return false }
        return auhalRouter.setOutputTrimSnapshot(
            linearGains: gains,
            rampFrames: rampFrames
        )
    }

    public var outputLevelTrimDiagnostics: [OutputLevelTrimRuntimeDiagnostics] {
        auhalRouter.outputTrimDiagnostics(outputCount: matrixDSP.outputChannelCount)
    }
    public func outputPeakProtectionActivity(outputs: [Int]) -> UInt64 {
        auhalRouter.outputPeakProtectionActivity(outputs: outputs.filter {
            matrixDSP.usesIntegratedBassHeadroom(output: $0)
        })
    }
    public var outputLevelTrimsSettled: Bool {
        auhalRouter.outputTrimsSettled(outputCount: matrixDSP.outputChannelCount)
    }

    /// Explicitly authorized LFE lanes only. Ordinary trim APIs stay attenuation-only.
    @discardableResult
    public func setLFEPlaybackSnapshotDB(_ decibels: [Double], modes: [UInt32]) -> Bool {
        guard case .running(let rate, let frames) = state,
              decibels.count == matrixDSP.outputChannelCount,
              let gains = DolbyLFEGainPolicy.playbackLinearGains(decibels: decibels, lfeModes: modes),
              let ramp = OutputLevelTrimPolicy.rampFrameCount(sampleRate: rate, bufferFrames: frames) else { return false }
        let accepted = auhalRouter.setLFEPlaybackSnapshot(linearGains: gains, modes: modes, rampFrames: ramp)
        if accepted {
            programRecordingCommandObserver?("final-output-gain-command", Dictionary(uniqueKeysWithValues:
                decibels.enumerated().map { ("output-\($0.offset + 1)-dB", $0.element) }))
        }
        return accepted
    }

    @discardableResult
    public func applyLoudness(
        configuration: LoudnessRuntimeConfiguration,
        outputRoles: [CalibrationChannelRole]
    ) -> Bool {
        guard case .running(let sampleRate, _) = state,
              outputRoles.count == matrixDSP.outputChannelCount else {
            return false
        }
        return auhalRouter.applyLoudness(
            configuration: configuration.normalized,
            outputRoles: outputRoles,
            sampleRate: sampleRate
        )
    }

    @discardableResult
    public func applyLoudness(
        configuration: LoudnessRuntimeConfiguration,
        filters: LoudnessDesignedFilterSet,
        enabledOutputChannels: [Bool]? = nil
    ) -> Bool {
        guard case .running(let sampleRate, _) = state,
              filters.firCoefficientsByChannel.count == matrixDSP.outputChannelCount,
              abs(filters.sampleRate - sampleRate) < 0.5 else {
            return false
        }
        let applied = auhalRouter.applyLoudness(
            configuration: configuration.normalized,
            filters: filters,
            enabledOutputChannels: enabledOutputChannels
        )
        if applied { programRecordingCommandObserver?("loudness-filter-command", ["targetPhon": configuration.targetPhon]) }
        return applied
    }

    public var loudnessDiagnostics: LoudnessRuntimeDiagnostics {
        auhalRouter.loudnessDiagnostics()
    }

    public var loudnessLastApplyFailure: String? {
        auhalRouter.lastLoudnessApplyFailure
    }
    public var loudnessLastCommittedBank: UInt32? { auhalRouter.lastLoudnessCommittedBank }

    public func startProgramRecording(microphone: AudioDeviceDescriptor, microphoneChannel: Int,
                                      outputs: [Int], seconds: Double) throws -> ProgramRecordingPlan {
        guard state.isRunning, let rate = runningConfiguration?.sampleRate,
              let device = try AudioHardwareSystem.shared.device(forUID: microphone.uid) else {
            throw ProgramRecordingError(
                L("請先啟動 Router，並選擇可用的量測麥克風。", "Please start the Router first and select an available measurement microphone.")
            )
        }
        return try auhalRouter.startProgramRecording(device: device, microphoneUID: microphone.uid,
            microphoneChannels: microphone.inputChannelCount, microphoneChannel: microphoneChannel,
            outputs: outputs, seconds: seconds, outputRate: rate)
    }
    @discardableResult public func stopProgramRecording() -> Bool { auhalRouter.stopProgramRecording() }
    public var programRecordingDiagnostics: ProgramRecordingDiagnostics? { auhalRouter.programRecordingDiagnostics() }
    public func takeProgramRecordingBuffer() -> ProgramRecordingBuffer? { auhalRouter.takeProgramRecordingBuffer() }
    /// Small control snapshot reads, without triggering bank reconciliation.
    public var programRecordingFIRDiagnostics: FIRPlaybackRuntimeDiagnostics { auhalRouter.playbackFIRDiagnostics() }
    public var programRecordingFIRDeployments: [FIRPlaybackDeployment] {
        var seen = Set<UUID>()
        return [activeFIRPlaybackDeployment, stagedFIRPlaybackDeployment, pendingFIRPlaybackDeployment,
                pendingDepartingFIRPlaybackDeployment, rollbackFIRPlaybackDeployment].compactMap { bank in
            guard let bank, seen.insert(bank.id).inserted else { return nil }
            return bank
        }
    }

    public var incidentCaptureDiagnostics: AudioIncidentCaptureDiagnostics {
        auhalRouter.incidentCaptureDiagnostics()
    }

    @discardableResult
    public func startIncidentCapture(inputChannel: Int, outputChannel: Int) -> Bool {
        guard state.isRunning else { return false }
        return auhalRouter.startIncidentCapture(
            inputChannel: inputChannel,
            outputChannel: outputChannel
        )
    }

    @discardableResult
    public func freezeIncidentCapture() -> Bool {
        guard state.isRunning else { return false }
        return auhalRouter.freezeIncidentCapture()
    }

    public func copyIncidentCapture() -> AudioIncidentCaptureSnapshot? {
        guard state.isRunning else { return nil }
        return auhalRouter.copyIncidentCapture()
    }

    public func resetOutputPostTrimHeldPeaks() {
        auhalRouter.resetOutputPostTrimHeldPeaks()
    }

    public var playbackFIRDiagnostics: FIRPlaybackRuntimeDiagnostics {
        auhalRouter.playbackFIRDiagnostics()
    }

    public var playbackFIRHotSwapDiagnostics: FIRPlaybackHotSwapRuntimeDiagnostics {
        reconcileFIRHotSwapState()
    }

    @discardableResult
    private func reconcileFIRHotSwapState() -> FIRPlaybackHotSwapRuntimeDiagnostics {
        let diagnostics = auhalRouter.playbackFIRHotSwapDiagnostics()
        guard diagnostics.state == .stable,
              let pending = pendingFIRPlaybackDeployment,
              let baseline = pendingFIRHotSwapGeneration else { return diagnostics }
        if diagnostics.generation > baseline {
            activeFIRPlaybackDeployment = pending
            stagedFIRPlaybackDeployment = pending
            rollbackFIRPlaybackDeployment = pendingDepartingFIRPlaybackDeployment
        } else if !diagnostics.candidateInstalled {
            // Cancellation/failure leaves the old active bank untouched. The
            // rejected candidate is now safe to reclaim on this main thread.
            auhalRouter.collectRetiredPlaybackFIRBank()
            rollbackFIRPlaybackDeployment = nil
        } else {
            return diagnostics
        }
        pendingFIRPlaybackDeployment = nil
        pendingDepartingFIRPlaybackDeployment = nil
        pendingFIRHotSwapGeneration = nil
        return diagnostics
    }

    private static func resolveDevices(
        _ UIDs: [String],
        from devices: [AudioDeviceDescriptor]
    ) throws -> [AudioDeviceDescriptor] {
        try UIDs.map { uid in
            guard let device = devices.first(where: { $0.uid == uid }) else {
                throw AudioRouterError.noMatchingDevice(uid)
            }
            return device
        }
    }

    deinit {
        auhalRouter.stop()
        tapInputController.destroy()
        tapController.destroyTaps()
    }
}
