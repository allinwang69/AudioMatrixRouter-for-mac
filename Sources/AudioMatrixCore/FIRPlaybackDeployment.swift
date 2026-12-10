import AudioMatrixDSP
import Foundation

/// User-facing comparison mode. Internal hot-swap slots are intentionally
/// separate from this enum: they are implementation details, not listening
/// choices.
public enum FIRPlaybackABMode: String, CaseIterable, Identifiable, Sendable {
    case fir
    case dry
    case comparisonFIR

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .fir: return L("A · 主要 FIR", "A · Primary FIR")
        case .dry: return L("B · 無 FIR", "B · No FIR")
        case .comparisonFIR: return L("B · 對照 FIR", "B · Comparison FIR")
        }
    }

    public var detail: String {
        switch self {
        case .fir: return L("目前主要校正 FIR", "Current primary correction FIR")
        case .dry: return L("延遲對齊乾聲路徑（預設）", "Latency-matched dry path (default)")
        case .comparisonFIR: return L("上一個可 rollback 的 FIR bank", "Previous rollbackable FIR bank")
        }
    }

    public var wetMix: Double {
        switch self {
        case .fir, .comparisonFIR: return 1
        case .dry: return 0
        }
    }
}

public struct FIRPlaybackLaneDeployment: Sendable {
    public var logicalOutputIndex: Int
    public var lane: FIRBankLane
    public var coefficients: [Float]
    /// Gain used by the latency-matched no-FIR side of the user-facing A/B
    /// comparison. It is derived offline from the FIR reference band and is
    /// never allowed to boost.
    public var dryReferenceGainDB: Double

    public var dryReferenceGain: Float {
        Float(pow(10, dryReferenceGainDB / 20))
    }

    public init(
        logicalOutputIndex: Int,
        lane: FIRBankLane,
        coefficients: [Float],
        dryReferenceGainDB: Double = 0
    ) {
        self.logicalOutputIndex = logicalOutputIndex
        self.lane = lane
        self.coefficients = coefficients
        self.dryReferenceGainDB = dryReferenceGainDB
    }
}

public struct FIRPlaybackDeployment: Sendable {
    public var id: UUID
    public var sampleRate: Double
    public var bufferFrames: Int
    /// Actual AUHAL slice size covered by the evidence.
    public var qualifiedCallbackFrames: Int
    public var outputDeviceUIDs: [String]
    public var maximumTapCount: Int
    public var partitionSize: Int
    public var headroomGain: Float
    public var evidenceID: UUID
    public var evidenceChecksum: String
    public var lanes: [FIRPlaybackLaneDeployment]

    public init(
        id: UUID = UUID(),
        sampleRate: Double,
        bufferFrames: Int,
        outputDeviceUIDs: [String],
        maximumTapCount: Int,
        partitionSize: Int,
        headroomGain: Float,
        evidenceID: UUID,
        evidenceChecksum: String,
        lanes: [FIRPlaybackLaneDeployment],
        qualifiedCallbackFrames: Int? = nil
    ) {
        self.id = id
        self.sampleRate = sampleRate
        self.bufferFrames = bufferFrames
        self.qualifiedCallbackFrames = qualifiedCallbackFrames ?? bufferFrames
        self.outputDeviceUIDs = outputDeviceUIDs
        self.maximumTapCount = maximumTapCount
        self.partitionSize = partitionSize
        self.headroomGain = headroomGain
        self.evidenceID = evidenceID
        self.evidenceChecksum = evidenceChecksum
        self.lanes = lanes
    }

    /// The common FIR pre-trim represented by this deployment.
    ///
    /// A synchronous bank can retain a different verified attenuation on each
    /// lane, but the most restrictive lane is also the bank-wide headroom
    /// budget.  Exposing that scalar lets the UI and acoustic reference tools
    /// describe the real effective Router Master without applying the trim a
    /// second time to the realtime FIR path.
    public var commonHeadroomAttenuationDB: Double {
        let laneTrims = lanes
            .filter { $0.lane.mode == .correction }
            .map { $0.lane.headroomTrimDB }
            .filter { $0.isFinite && (-24...0).contains($0) }
        if let trim = laneTrims.min() {
            return trim
        }
        let gain = Double(headroomGain)
        guard gain.isFinite, gain > 0, gain <= 1 else { return 0 }
        return min(0, max(-24, 20 * log10(gain)))
    }

    /// Returns the verified pre-trim for one logical output. Delta/no-FIR
    /// lanes are unity and therefore contribute no additional attenuation.
    public func headroomAttenuationDB(forLogicalOutput output: Int) -> Double {
        guard let lane = lanes.first(where: { $0.logicalOutputIndex == output }),
              lane.lane.mode == .correction,
              lane.lane.headroomTrimDB.isFinite else { return 0 }
        return min(0, max(-24, lane.lane.headroomTrimDB))
    }

    var logicalOutputIndices: [UInt32] { lanes.map { UInt32($0.logicalOutputIndex) } }

    func validateForStart(configuration: RouterConfiguration) throws {
        guard abs(sampleRate - configuration.sampleRate) < 0.5,
              bufferFrames == configuration.bufferFrameSize,
              (1...Int(UInt32.max)).contains(qualifiedCallbackFrames),
              outputDeviceUIDs == configuration.selectedOutputDeviceUIDs else {
            throw FIRPlaybackDeploymentError.evidenceTopologyMismatch
        }
        let mappedOutputs = Set(lanes.map(\.logicalOutputIndex))
        guard mappedOutputs.allSatisfy({ $0 >= 0 && configuration.matrixOutputCount > $0 }) else {
            throw FIRPlaybackDeploymentError.evidenceTopologyMismatch
        }
        let inputCount = configuration.matrixInputCount
        for output in 0..<configuration.matrixOutputCount where !mappedOutputs.contains(output) {
            let hasRouting = (0..<inputCount).contains { input in
                let index = output * inputCount + input
                return configuration.matrixGains.indices.contains(index)
                    && abs(configuration.matrixGains[index]) > 0.000_001
            }
            if hasRouting { throw FIRPlaybackDeploymentError.routedOutputHasNoFIR(output) }
        }
        let headroom = FIRSummedHeadroomPlanner.evaluate(
            deployment: self,
            configuration: configuration
        )
        guard headroom.isSafe else {
            throw FIRPlaybackDeploymentError.unsafeSummedHeadroom(
                headroom.blockingSummary
            )
        }
    }

    func makeBank() -> OpaquePointer? {
        guard !lanes.isEmpty,
              lanes.count <= Int(UInt32.max),
              maximumTapCount > 0,
              maximumTapCount <= Int(UInt32.max),
              partitionSize > 0,
              partitionSize <= Int(UInt32.max),
              lanes.allSatisfy({
              $0.logicalOutputIndex >= 0
                      && !$0.coefficients.isEmpty
                      && $0.coefficients.count <= maximumTapCount
                      && $0.coefficients.count <= Int(UInt32.max)
                      && $0.dryReferenceGainDB.isFinite
                      && (-24...0).contains($0.dryReferenceGainDB)
              }),
              let bank = AMRFIRBankCreate(
                UInt32(lanes.count), UInt32(maximumTapCount), UInt32(partitionSize)) else {
            return nil
        }
        for (index, deployed) in lanes.enumerated() {
            let configured = deployed.coefficients.withUnsafeBufferPointer {
                AMRFIRBankConfigureChannel(
                    bank,
                    UInt32(index),
                    $0.baseAddress!,
                    UInt32($0.count),
                    deployed.lane.linearCorrectionGain
                )
            }
            guard configured,
                  AMRFIRBankSetDryReferenceGain(
                    bank,
                    UInt32(index),
                    deployed.dryReferenceGain
                  ),
                  AMRFIRBankSetCorrectionEnabled(
                    bank, UInt32(index), deployed.lane.mode == .correction) else {
                AMRFIRBankDestroy(bank)
                return nil
            }
        }
        AMRFIRBankSetInterSamplePeakEstimatorEnabled(bank, true)
        AMRFIRBankSetWetMix(bank, 0, 0)
        return bank
    }
}

public enum FIRPlaybackDeploymentError: LocalizedError, Equatable {
    case routerMustBeStopped
    case routerMustBeRunning
    case planCannotLoad
    case evidenceInvalid
    case evidenceNotAdmitted
    case evidenceTopologyMismatch
    case evidenceWorkloadMismatch
    case activationValidationFailed
    case validationFixtureRequiresUnityHeadroom
    case invalidLaneHeadroom(String)
    case missingEndpoint(String)
    case routedOutputHasNoFIR(Int)
    case missingCoefficient(String)
    case unsafeSummedHeadroom(String)
    case hotSwapRejected
    case rollbackUnavailable

    public var errorDescription: String? {
        switch self {
        case .routerMustBeStopped: return L("必須先停止 Router 才能 stage FIR playback。", "Stop Router before staging FIR playback.")
        case .routerMustBeRunning: return L("Live FIR hot-swap 需要運行中的 Router。", "Live FIR hot-swap requires Router to be running.")
        case .planCannotLoad: return L("FIR plan 尚未通過載入條件。", "FIR plan has not met loading requirements.")
        case .evidenceInvalid: return L("Admission evidence checksum 無效。", "Admission evidence checksum is invalid.")
        case .evidenceNotAdmitted: return L("Admission evidence 沒有通過 offline＋shadow gate。", "Admission evidence did not pass the offline + shadow gate.")
        case .evidenceTopologyMismatch: return L("Evidence 的 sample rate、buffer 或輸出裝置與目前 Router 不符。", "Evidence sample rate, buffer size, or output devices do not match the current Router configuration.")
        case .evidenceWorkloadMismatch: return L("Evidence 沒有驗證這個 FIR bank 的 lane／tap／partition workload。", "Evidence does not qualify this FIR bank's lane/tap/partition workload.")
        case .activationValidationFailed: return L("目前 FIR coefficient bank 沒有通過 stopped-only activation 驗證。", "The current FIR coefficient bank failed stopped-only activation validation.")
        case .validationFixtureRequiresUnityHeadroom:
            return L("Validation unity fixture 只能使用 0 dB input trim／0 dB maximum boost。", "Validation unity fixture only allows 0 dB input trim / 0 dB maximum boost.")
        case .invalidLaneHeadroom(let name):
            return L("\(name) 的 per-lane correction gain 無效。", "Invalid per-lane correction gain for \(name).")
        case .missingEndpoint(let value): return L("找不到輸出 endpoint：\(value)。", "Output endpoint not found: \(value).")
        case .routedOutputHasNoFIR(let channel):
            return L("OUT \(channel + 1) 仍有 Matrix routing，但沒有 FIR lane；已拒絕部分延遲部署。", "OUT \(channel + 1) still has Matrix routing without a FIR lane; partial-latency deployment rejected.")
        case .missingCoefficient(let name): return L("\(name) 缺少已驗證 FIR coefficient。", "Missing validated FIR coefficients for \(name).")
        case .unsafeSummedHeadroom(let detail):
            return L("Summed headroom gate 拒絕：\(detail)", "Rejected by summed headroom gate: \(detail)")
        case .hotSwapRejected:
            return L("Live FIR hot-swap 已拒絕：需為相同 topology／latency、目前 100% wet，且沒有進行中的切換。", "Live FIR hot-swap rejected: requires identical topology/latency, 100% wet mix, and no transition in progress.")
        case .rollbackUnavailable: return L("目前沒有可 rollback 的上一個 FIR bank。", "No previous FIR bank is available for rollback.")
        }
    }
}

public enum FIRPlaybackDeploymentBuilder {
    public static func summedHeadroomReport(
        plan: FIRBankPlan,
        validatedAssets: [FIRFilterID: ValidatedFIRCoefficientAsset],
        configuration: RouterConfiguration,
        devices: [AudioDeviceDescriptor]
    ) throws -> FIRSummedHeadroomReport {
        guard plan.canLoad, !plan.lanes.isEmpty else {
            throw FIRPlaybackDeploymentError.planCannotLoad
        }
        let lanes = try makeLaneDeployments(
            plan: plan,
            validatedAssets: validatedAssets,
            configuration: configuration,
            devices: devices
        )
        let preview = FIRPlaybackDeployment(
            sampleRate: configuration.sampleRate,
            bufferFrames: configuration.bufferFrameSize,
            outputDeviceUIDs: configuration.selectedOutputDeviceUIDs,
            maximumTapCount: plan.maximumTapCount,
            partitionSize: plan.partitionSize,
            headroomGain: plan.headroomPolicy.linearInputGain,
            evidenceID: UUID(),
            evidenceChecksum: "preview",
            lanes: lanes
        )
        return FIRSummedHeadroomPlanner.evaluate(
            deployment: preview,
            configuration: configuration
        )
    }

    public static func build(
        plan: FIRBankPlan,
        validatedAssets: [FIRFilterID: ValidatedFIRCoefficientAsset],
        evidence: FIRAdmissionEvidence,
        configuration: RouterConfiguration,
        devices: [AudioDeviceDescriptor],
        evidenceStore: FIRAdmissionEvidenceStore = .init()
    ) throws -> FIRPlaybackDeployment {
        guard plan.canLoad, !plan.lanes.isEmpty else {
            throw FIRPlaybackDeploymentError.planCannotLoad
        }
        for lane in plan.lanes where lane.linearCorrectionGain <= 0
            || lane.linearCorrectionGain > 1 {
            throw FIRPlaybackDeploymentError.invalidLaneHeadroom(lane.speakerName)
        }
        guard !plan.lanes.contains(where: \.isValidationFixture)
                || (abs(plan.headroomPolicy.inputTrimDB) <= 0.001
                    && abs(plan.headroomPolicy.maximumDesignedBoostDB) <= 0.001) else {
            throw FIRPlaybackDeploymentError.validationFixtureRequiresUnityHeadroom
        }
        guard evidenceStore.verify(evidence) else {
            throw FIRPlaybackDeploymentError.evidenceInvalid
        }
        guard evidence.admitted else { throw FIRPlaybackDeploymentError.evidenceNotAdmitted }
        guard abs(evidence.sampleRate - configuration.sampleRate) < 0.5,
              evidence.qualifiedRequestedBufferFrames == configuration.bufferFrameSize,
              evidence.callbackFrames > 0,
              evidence.outputDeviceUIDs == configuration.selectedOutputDeviceUIDs,
              abs(plan.sampleRate - configuration.sampleRate) < 0.5 else {
            throw FIRPlaybackDeploymentError.evidenceTopologyMismatch
        }
        guard evidence.schemaVersion == 11,
              evidence.backend == .scalar,
              evidence.qualifiedLaneCount == plan.lanes.count,
              evidence.qualifiedTapCount == plan.maximumTapCount,
              evidence.qualifiedPartitionSize == plan.partitionSize,
              evidence.bankSimulatedDeadlineMissCount == 0,
              evidence.bankP99DeadlineUtilizationPercent < 80 else {
            throw FIRPlaybackDeploymentError.evidenceWorkloadMismatch
        }
        guard let activation = FIRBankActivationValidator.validate(
            plan: plan, validatedAssets: validatedAssets), activation.passed else {
            throw FIRPlaybackDeploymentError.activationValidationFailed
        }

        let deployments = try makeLaneDeployments(
            plan: plan,
            validatedAssets: validatedAssets,
            configuration: configuration,
            devices: devices
        )
        let deployment = FIRPlaybackDeployment(
            id: UUID(),
            sampleRate: configuration.sampleRate,
            bufferFrames: configuration.bufferFrameSize,
            outputDeviceUIDs: configuration.selectedOutputDeviceUIDs,
            maximumTapCount: plan.maximumTapCount,
            partitionSize: plan.partitionSize,
            headroomGain: plan.headroomPolicy.linearInputGain,
            evidenceID: evidence.id,
            evidenceChecksum: evidence.integritySHA256,
            lanes: deployments,
            qualifiedCallbackFrames: evidence.callbackFrames
        )
        try deployment.validateForStart(configuration: configuration)
        return deployment
    }

    private static func makeLaneDeployments(
        plan: FIRBankPlan,
        validatedAssets: [FIRFilterID: ValidatedFIRCoefficientAsset],
        configuration: RouterConfiguration,
        devices: [AudioDeviceDescriptor]
    ) throws -> [FIRPlaybackLaneDeployment] {
        var endpointToLogical: [String: Int] = [:]
        var logical = 0
        for uid in configuration.selectedOutputDeviceUIDs {
            guard let device = devices.first(where: { $0.uid == uid }) else {
                throw FIRPlaybackDeploymentError.missingEndpoint(uid)
            }
            guard device.outputChannelCount > 0 else {
                throw FIRPlaybackDeploymentError.missingEndpoint(uid)
            }
            for channel in 1...device.outputChannelCount {
                endpointToLogical["\(uid)#\(channel)"] = logical
                logical += 1
            }
        }
        var deployments: [FIRPlaybackLaneDeployment] = []
        for lane in plan.lanes {
            let key = "\(lane.endpointBinding.deviceUID)#\(lane.endpointBinding.channel)"
            guard let output = endpointToLogical[key] else {
                throw FIRPlaybackDeploymentError.missingEndpoint(key)
            }
            let coefficients: [Float]
            let dryReferenceGainDB: Double
            switch lane.mode {
            case .latencyMatchedDelta:
                coefficients = [1]
                dryReferenceGainDB = 0
            case .correction:
                guard let filterID = lane.filterID,
                      let asset = validatedAssets[filterID],
                      asset.asset.tapCount <= plan.maximumTapCount,
                      abs(asset.asset.sampleRate - plan.sampleRate) < 0.5 else {
                    throw FIRPlaybackDeploymentError.missingCoefficient(lane.speakerName)
                }
                coefficients = asset.asset.coefficients
                dryReferenceGainDB = FIRABLevelMatchPlanner.makeReport(
                    coefficients: coefficients,
                    sampleRate: plan.sampleRate,
                    role: lane.role,
                    headroomTrimDB: lane.headroomTrimDB
                )?.dryReferenceGainDB ?? min(0, max(-24, lane.headroomTrimDB))
            }
            deployments.append(.init(
                logicalOutputIndex: output,
                lane: lane,
                coefficients: coefficients,
                dryReferenceGainDB: dryReferenceGainDB
            ))
        }
        return deployments
    }
}

public struct FIRPlaybackRuntimeDiagnostics: Equatable, Sendable {
    public var installed: Bool
    public var laneCount: Int
    public var latencySamples: Int
    public var currentWetMix: Double
    public var targetWetMix: Double
    public var automaticDryFallbackCount: UInt64
    public var overloadSampleCount: UInt64
    public var nonFiniteSampleCount: UInt64
    public var estimatedInterSampleOverloadCount: UInt64
    public var protectionFallbackCount: UInt64

    public init(
        installed: Bool,
        laneCount: Int,
        latencySamples: Int,
        currentWetMix: Double,
        targetWetMix: Double,
        automaticDryFallbackCount: UInt64,
        overloadSampleCount: UInt64,
        nonFiniteSampleCount: UInt64,
        estimatedInterSampleOverloadCount: UInt64 = 0,
        protectionFallbackCount: UInt64 = 0
    ) {
        self.installed = installed
        self.laneCount = laneCount
        self.latencySamples = latencySamples
        self.currentWetMix = currentWetMix
        self.targetWetMix = targetWetMix
        self.automaticDryFallbackCount = automaticDryFallbackCount
        self.overloadSampleCount = overloadSampleCount
        self.nonFiniteSampleCount = nonFiniteSampleCount
        self.estimatedInterSampleOverloadCount = estimatedInterSampleOverloadCount
        self.protectionFallbackCount = protectionFallbackCount
    }
}

public enum FIRPlaybackHotSwapState: String, Equatable, Sendable {
    case unavailable
    case stable
    case preparing
    case warming
    case crossfading
    case canceling

    public var label: String {
        switch self {
        case .unavailable: return L("未安裝", "Not Installed")
        case .stable: return L("穩定", "Stable")
        case .preparing: return L("準備中", "Preparing")
        case .warming: return L("預熱新 Bank", "Warming New Bank")
        case .crossfading: return L("交叉淡化", "Crossfading")
        case .canceling: return L("取消中", "Canceling")
        }
    }
}

public struct FIRPlaybackHotSwapRuntimeDiagnostics: Equatable, Sendable {
    public var state: FIRPlaybackHotSwapState
    public var activeSlot: Int
    public var candidateInstalled: Bool
    public var rollbackBankAvailable: Bool
    public var rollbackTransaction: Bool
    public var warmupFramesRemaining: Int
    public var crossfadeFramesRemaining: Int
    public var bankBMix: Double
    public var generation: UInt64
    public var completedSwapCount: UInt64
    public var canceledSwapCount: UInt64
    public var failedSwapCount: UInt64

    public init(
        state: FIRPlaybackHotSwapState = .unavailable,
        activeSlot: Int = 0,
        candidateInstalled: Bool = false,
        rollbackBankAvailable: Bool = false,
        rollbackTransaction: Bool = false,
        warmupFramesRemaining: Int = 0,
        crossfadeFramesRemaining: Int = 0,
        bankBMix: Double = 0,
        generation: UInt64 = 0,
        completedSwapCount: UInt64 = 0,
        canceledSwapCount: UInt64 = 0,
        failedSwapCount: UInt64 = 0
    ) {
        self.state = state
        self.activeSlot = activeSlot
        self.candidateInstalled = candidateInstalled
        self.rollbackBankAvailable = rollbackBankAvailable
        self.rollbackTransaction = rollbackTransaction
        self.warmupFramesRemaining = warmupFramesRemaining
        self.crossfadeFramesRemaining = crossfadeFramesRemaining
        self.bankBMix = bankBMix
        self.generation = generation
        self.completedSwapCount = completedSwapCount
        self.canceledSwapCount = canceledSwapCount
        self.failedSwapCount = failedSwapCount
    }
}
