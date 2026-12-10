import AudioMatrixDSP
import Combine
import Foundation

public enum FIRBankLaneMode: String, Codable, Sendable {
    case correction
    case latencyMatchedDelta

    public var title: String {
        switch self {
        case .correction: return "Correction FIR"
        case .latencyMatchedDelta: return "Delta · latency matched"
        }
    }
}

public enum FIRBankOverloadBehavior: String, Codable, Sendable {
    case rollbackAndBypass

    public var title: String { "Rollback → latency-matched delta" }
}

public struct FIRHeadroomPolicy: Codable, Equatable, Sendable {
    public var inputTrimDB: Double
    public var maximumDesignedBoostDB: Double
    public var overloadBehavior: FIRBankOverloadBehavior

    public init(
        inputTrimDB: Double = -6,
        maximumDesignedBoostDB: Double = 6,
        overloadBehavior: FIRBankOverloadBehavior = .rollbackAndBypass
    ) {
        self.inputTrimDB = min(0, max(-24, inputTrimDB.isFinite ? inputTrimDB : -6))
        self.maximumDesignedBoostDB = min(
            24, max(0, maximumDesignedBoostDB.isFinite ? maximumDesignedBoostDB : 6))
        self.overloadBehavior = overloadBehavior
    }

    public var linearInputGain: Float { Float(pow(10, inputTrimDB / 20)) }
    public var hasNominalBoostCoverage: Bool {
        -inputTrimDB + 1e-9 >= maximumDesignedBoostDB
    }
}

public struct FIRBankPlanIssue: Identifiable, Equatable, Sendable {
    public var id: String
    public var message: String
    public var isBlocking: Bool

    public init(id: String, message: String, isBlocking: Bool) {
        self.id = id
        self.message = message
        self.isBlocking = isBlocking
    }
}

public struct FIRBankLane: Identifiable, Equatable, Sendable {
    public var speakerID: PhysicalSpeakerID
    public var speakerName: String
    public var role: CalibrationChannelRole
    public var endpointBinding: PhysicalSpeakerEndpointBinding
    public var mode: FIRBankLaneMode
    public var filterID: FIRFilterID?
    public var headroomTrimDB: Double
    public var isValidationFixture = false

    public var id: PhysicalSpeakerID { speakerID }
    public var linearCorrectionGain: Float {
        guard headroomTrimDB.isFinite,
              headroomTrimDB >= -24,
              headroomTrimDB <= 0 else { return 0 }
        return Float(pow(10, headroomTrimDB / 20))
    }

    public init(
        speakerID: PhysicalSpeakerID,
        speakerName: String,
        role: CalibrationChannelRole,
        endpointBinding: PhysicalSpeakerEndpointBinding,
        mode: FIRBankLaneMode,
        filterID: FIRFilterID? = nil,
        headroomTrimDB: Double,
        isValidationFixture: Bool = false
    ) {
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.role = role
        self.endpointBinding = endpointBinding
        self.mode = mode
        self.filterID = filterID
        self.headroomTrimDB = headroomTrimDB
        self.isValidationFixture = isValidationFixture
    }
}

public struct FIRBankPlan: Equatable, Sendable {
    public var sampleRate: Double
    public var maximumChannelCount: Int
    public var maximumTapCount: Int
    public var partitionSize: Int
    public var headroomPolicy: FIRHeadroomPolicy
    public var lanes: [FIRBankLane]
    public var issues: [FIRBankPlanIssue]

    public var canLoad: Bool {
        !lanes.isEmpty && !issues.contains(where: \.isBlocking)
    }
    public var latencySamples: Int { partitionSize }
    public var latencyMilliseconds: Double {
        sampleRate > 0 ? Double(partitionSize) / sampleRate * 1_000 : 0
    }
    public var correctionLaneCount: Int { lanes.filter { $0.mode == .correction }.count }
    public var deltaLaneCount: Int { lanes.count - correctionLaneCount }

    public init(
        sampleRate: Double,
        maximumChannelCount: Int,
        maximumTapCount: Int,
        partitionSize: Int,
        headroomPolicy: FIRHeadroomPolicy,
        lanes: [FIRBankLane],
        issues: [FIRBankPlanIssue]
    ) {
        self.sampleRate = sampleRate
        self.maximumChannelCount = maximumChannelCount
        self.maximumTapCount = maximumTapCount
        self.partitionSize = partitionSize
        self.headroomPolicy = headroomPolicy
        self.lanes = lanes
        self.issues = issues
    }
}

public enum FIRBankPlanner {
    public static func makePlan(
        speakers: [PhysicalSpeaker],
        filters: [FIRFilterProvenance],
        availableCoefficientAssetIDs: Set<UUID> = [],
        allowedOutputDeviceUIDs: Set<String>? = nil,
        sampleRate: Double,
        headroomPolicy: FIRHeadroomPolicy = .init(),
        maximumChannelCount: Int = Int(AMR_MAX_FIR_BANK_CHANNELS),
        maximumTapCount: Int = 32_768,
        partitionSize: Int = 256,
        rightSizeAllocation: Bool = false
    ) -> FIRBankPlan {
        let channelLimit = min(Int(AMR_MAX_FIR_BANK_CHANNELS), max(1, maximumChannelCount))
        let tapLimit = min(1_048_576, max(1, maximumTapCount))
        let roleAndEndpointAssigned = speakers.filter {
            $0.endpointBinding != nil && ($0.role ?? .unassigned) != .unassigned
        }
        let assigned = roleAndEndpointAssigned.filter { speaker in
            guard let allowedOutputDeviceUIDs else { return true }
            guard let uid = speaker.endpointBinding?.deviceUID else { return false }
            return allowedOutputDeviceUIDs.contains(uid)
        }
        var issues: [FIRBankPlanIssue] = []
        let excludedCount = roleAndEndpointAssigned.count - assigned.count
        if excludedCount > 0 {
            issues.append(.init(
                id: "inactive-output-device",
                message: L("\(excludedCount) 個舊 endpoint 不在目前 Matrix 硬體輸出中，已排除。", "\(excludedCount) legacy endpoint(s) are not in the current Matrix hardware outputs and were excluded."),
                isBlocking: false
            ))
        }
        if assigned.isEmpty {
            issues.append(.init(
                id: "no-assigned-output",
                message: L("沒有已指派角色與 endpoint 的實體輸出。", "No physical outputs have both a role and an endpoint assigned."),
                isBlocking: true
            ))
        }
        if assigned.count > channelLimit {
            issues.append(.init(
                id: "channel-limit",
                message: L("已指派 \(assigned.count) 個輸出，超過 FIR bank 上限 \(channelLimit)。", "\(assigned.count) outputs assigned, exceeding the FIR bank limit of \(channelLimit)."),
                isBlocking: true
            ))
        }
        if !sampleRate.isFinite || sampleRate < 8_000 || sampleRate > 384_000 {
            issues.append(.init(
                id: "sample-rate",
                message: L("Engine sample rate 無效。", "Engine sample rate is invalid."),
                isBlocking: true
            ))
        }
        if !headroomPolicy.hasNominalBoostCoverage {
            issues.append(.init(
                id: "headroom",
                message: L("Input trim 不足以覆蓋允許的最大 FIR boost。", "Input trim is insufficient to cover the maximum permitted FIR boost."),
                isBlocking: true
            ))
        }
        let partitionIsValid = partitionSize >= 16
            && partitionSize <= 4_096
            && (partitionSize & (partitionSize - 1)) == 0
        if !partitionIsValid {
            issues.append(.init(
                id: "partition-size",
                message: L("Partition size 必須是 16…4096 的 2 次方。", "Partition size must be a power of 2 between 16 and 4096."),
                isBlocking: true
            ))
        }

        var seenEndpoints = Set<String>()
        var lanes: [FIRBankLane] = []
        var requiredTapCount = 1
        for speaker in assigned.prefix(channelLimit) {
            guard let endpoint = speaker.endpointBinding else { continue }
            let endpointKey = "\(endpoint.deviceUID)#\(endpoint.channel)"
            if !seenEndpoints.insert(endpointKey).inserted {
                issues.append(.init(
                    id: "duplicate-\(endpointKey)",
                    message: L("多顆實體喇叭重複指派到同一個 endpoint：\(endpointKey)。", "Multiple physical speakers are assigned to the same endpoint: \(endpointKey)."),
                    isBlocking: true
                ))
            }
            let compatibleFilter = filters
                .filter {
                    $0.trialRunID == nil && $0.physicalSpeakerID == speaker.id
                        && $0.endpointBinding == endpoint
                        && abs($0.sampleRate - sampleRate) < 0.5
                        && $0.outputChannelCount == 1
                        && !$0.coefficientChecksum.isEmpty
                        && availableCoefficientAssetIDs.contains($0.coefficientAssetID)
                }
                .max { lhs, rhs in
                    if lhs.isValidationFixture != rhs.isValidationFixture {
                        // A measured/solver-produced correction always wins over
                        // a newer validation-only unity fixture.
                        return lhs.isValidationFixture && !rhs.isValidationFixture
                    }
                    return lhs.createdAt < rhs.createdAt
                }
            if let compatibleFilter {
                if !(1...tapLimit).contains(compatibleFilter.tapCount) {
                    issues.append(.init(id: "tap-limit-\(speaker.id.rawValue)",
                        message: L("\(speaker.name) 的 FIR 長度 \(compatibleFilter.tapCount) 超過 Bank 限制 \(tapLimit)，或長度無效。", "\(speaker.name)'s FIR length of \(compatibleFilter.tapCount) exceeds the bank limit of \(tapLimit) or is invalid."),
                        isBlocking: true))
                }
                requiredTapCount = max(requiredTapCount, min(tapLimit, compatibleFilter.tapCount))
            }
            lanes.append(.init(
                speakerID: speaker.id,
                speakerName: speaker.name,
                role: speaker.role ?? .fullRangeOther,
                endpointBinding: endpoint,
                mode: compatibleFilter == nil ? .latencyMatchedDelta : .correction,
                filterID: compatibleFilter?.id,
                headroomTrimDB: headroomPolicy.inputTrimDB,
                isValidationFixture: compatibleFilter?.isValidationFixture == true
            ))
        }

        if lanes.contains(where: \.isValidationFixture)
            && (abs(headroomPolicy.inputTrimDB) > 0.001
                || abs(headroomPolicy.maximumDesignedBoostDB) > 0.001) {
            issues.append(.init(
                id: "validation-fixture-headroom",
                message: L("Validation unity fixture 要求 Input trim 與最大 boost 都固定為 0 dB。", "Validation unity fixture requires both Input trim and maximum boost to be fixed at 0 dB."),
                isBlocking: true
            ))
        }

        if !lanes.isEmpty && lanes.allSatisfy({ $0.mode == .latencyMatchedDelta }) {
            issues.append(.init(
                id: "delta-only",
                message: L("尚無已驗證 coefficient asset；目前所有 lane 使用相同延遲的 delta FIR。", "No validated coefficient asset yet; all lanes currently use latency-matched delta FIRs."),
                isBlocking: false
            ))
        }
        return .init(
            sampleRate: sampleRate,
            maximumChannelCount: channelLimit,
            maximumTapCount: rightSizeAllocation ? requiredTapCount : tapLimit,
            partitionSize: partitionSize,
            headroomPolicy: headroomPolicy,
            lanes: lanes,
            issues: issues
        )
    }
}

public enum FIRBankLaboratoryState: String, Sendable {
    case empty
    case stoppedLoaded
    case running
    case fault

    public var title: String {
        switch self {
        case .empty: return "Empty"
        case .stoppedLoaded: return "Stopped · bank loaded"
        case .running: return "Running · reload locked"
        case .fault: return "Fault"
        }
    }
}

/// Owns active and last-known-good banks for control-path validation. It is not
/// attached to the Matrix render callback in 0.9.x.
@MainActor
public final class FIRBankLaboratorySession: ObservableObject {
    @Published public private(set) var state: FIRBankLaboratoryState = .empty
    @Published public private(set) var activePlan: FIRBankPlan?
    @Published public private(set) var rollbackPlan: FIRBankPlan?
    @Published public private(set) var loadGeneration = 0
    @Published public private(set) var lastMessage = L("建立 plan 後可載入 FIR bank。", "Create a plan to load the FIR bank.")
    @Published public private(set) var activationMix = 0.0
    @Published public private(set) var interSamplePeakEstimatorEnabled = true
    @Published public private(set) var consecutiveOverloadObservations = 0
    @Published public private(set) var automaticRollbackCount = 0

    private var activeBank: OpaquePointer?
    private var rollbackBank: OpaquePointer?

    public init() {}

    deinit {
        if let activeBank {
            AMRFIRBankEndProcessing(activeBank)
            AMRFIRBankDestroy(activeBank)
        }
        if let rollbackBank { AMRFIRBankDestroy(rollbackBank) }
    }

    public var rollbackAvailable: Bool { rollbackBank != nil }

    @discardableResult
    public func load(
        _ plan: FIRBankPlan,
        validatedAssets: [FIRFilterID: ValidatedFIRCoefficientAsset] = [:]
    ) -> Bool {
        guard state != .running else {
            lastMessage = L("載入已拒絕：先停止 active bank。", "Load rejected: stop the active bank first.")
            return false
        }
        guard plan.canLoad, let candidate = Self.makeCandidate(plan, validatedAssets: validatedAssets) else {
            state = .fault
            lastMessage = L("Bank plan 無法載入；請先處理 blocking issue。", "Bank plan cannot be loaded; resolve blocking issues first.")
            return false
        }
        if let rollbackBank { AMRFIRBankDestroy(rollbackBank) }
        rollbackBank = activeBank
        rollbackPlan = activePlan
        activeBank = candidate
        AMRFIRBankSetInterSamplePeakEstimatorEnabled(
            candidate, interSamplePeakEstimatorEnabled)
        AMRFIRBankSetWetMix(candidate, 0, 0)
        activePlan = plan
        loadGeneration += 1
        activationMix = 0
        consecutiveOverloadObservations = 0
        state = .stoppedLoaded
        lastMessage = rollbackAvailable
            ? L("Bank #\(loadGeneration) 已載入；上一個有效 bank 可 rollback。", "Bank #\(loadGeneration) loaded; previous valid bank is available for rollback.")
            : L("Bank #\(loadGeneration) 已載入；上一個有效 bank 尚不存在。", "Bank #\(loadGeneration) loaded; no previous valid bank is available yet.")
        return true
    }

    @discardableResult
    public func start() -> Bool {
        guard let activeBank, state == .stoppedLoaded else {
            lastMessage = L("請先載入有效 bank。", "Load a valid bank first.")
            return false
        }
        AMRFIRBankSetWetMix(activeBank, 0, 0)
        guard AMRFIRBankBeginProcessing(activeBank) else {
            state = .fault
            lastMessage = L("Bank 無法開始；已保持與播放路徑斷開。", "Bank failed to start; kept disconnected from the playback path.")
            return false
        }
        state = .running
        activationMix = 0
        consecutiveOverloadObservations = 0
        lastMessage = L("Running at dry boundary：先驗證，再逐步提高 wet mix。", "Running at dry boundary: verify first, then gradually raise wet mix.")
        return true
    }

    public func stop() {
        guard let activeBank, state == .running else { return }
        AMRFIRBankEndProcessing(activeBank)
        activationMix = 0
        consecutiveOverloadObservations = 0
        state = .stoppedLoaded
        lastMessage = L("Bank 已停止；現在可重新載入或 rollback。", "Bank stopped; you can now reload or roll back.")
    }

    @discardableResult
    public func rollback() -> Bool {
        guard state != .running, let rollbackBank, let rollbackPlan else {
            lastMessage = state == .running
                ? L("先停止才能 rollback。", "Stop first before rolling back.")
                : L("目前沒有上一個有效 bank。", "No previous valid bank is available.")
            return false
        }
        swapWithRollback(rollbackBank: rollbackBank, rollbackPlan: rollbackPlan)
        state = .stoppedLoaded
        activationMix = 0
        consecutiveOverloadObservations = 0
        lastMessage = L("已 rollback；被替換的 bank 保留為下一次 rollback。", "Rolled back; the replaced bank is retained for the next rollback.")
        return true
    }

    public func setActivationMix(_ value: Double) {
        guard state == .running else {
            lastMessage = L("只有 Running 狀態可調 dry/wet activation boundary。", "The dry/wet activation boundary can only be adjusted while running.")
            return
        }
        activationMix = min(1, max(0, value.isFinite ? value : 0))
        guard let activeBank else { return }
        let sampleRate = activePlan?.sampleRate ?? 48_000
        let rampFrames = UInt32(min(Double(UInt32.max), max(1, sampleRate * 0.05)))
        AMRFIRBankSetWetMix(activeBank, Float(activationMix), rampFrames)
        lastMessage = String(
            format: L(
                "Activation target %.0f%% wet；DSP 將以所有 lane 共用的 %u-frame ramp 切換（尚未接播放）。",
                "Activation target %.0f%% wet; DSP will transition using a shared %u-frame ramp across all lanes (not yet connected to playback)."
            ),
            activationMix * 100,
            rampFrames
        )
    }

    public func setInterSamplePeakEstimatorEnabled(_ enabled: Bool) {
        interSamplePeakEstimatorEnabled = enabled
        if let activeBank {
            AMRFIRBankSetInterSamplePeakEstimatorEnabled(activeBank, enabled)
        }
        lastMessage = enabled
            ? L("已啟用 4× inter-sample peak 安全估算；它不是認證 true-peak meter。", "Enabled 4× inter-sample peak safety estimation; this is not a certified true-peak meter.")
            : L("已停用 4× inter-sample peak 估算，可降低 bank 的診斷 CPU 負擔。", "Disabled 4× inter-sample peak estimation to reduce bank diagnostic CPU overhead.")
    }

    /// Exercises the control-plane trip policy. Three consecutive non-finite or
    /// > 0 dBFS observations force dry and use the last-known-good bank when available.
    public func observeSimulatedSamplePeak(_ linearPeak: Double) {
        guard state == .running else { return }
        if !linearPeak.isFinite || abs(linearPeak) > 1 {
            consecutiveOverloadObservations += 1
        } else {
            consecutiveOverloadObservations = 0
        }
        guard consecutiveOverloadObservations >= 3 else {
            lastMessage = L("Overload observation \(consecutiveOverloadObservations) / 3。", "Overload observation \(consecutiveOverloadObservations) / 3.")
            return
        }
        if let activeBank {
            AMRFIRBankSetWetMix(activeBank, 0, 0)
            AMRFIRBankEndProcessing(activeBank)
        }
        activationMix = 0
        consecutiveOverloadObservations = 0
        automaticRollbackCount += 1
        if let rollbackBank, let rollbackPlan {
            swapWithRollback(rollbackBank: rollbackBank, rollbackPlan: rollbackPlan)
            state = .stoppedLoaded
            lastMessage = L("Trip：已退回 dry 並 rollback 到上一個有效 bank。", "Trip: reverted to dry and rolled back to the previous valid bank.")
        } else {
            state = .stoppedLoaded
            lastMessage = L("Trip：已退回 dry；尚無上一個 bank 可 rollback。", "Trip: reverted to dry; no previous bank available for rollback.")
        }
    }

    private func swapWithRollback(
        rollbackBank: OpaquePointer,
        rollbackPlan: FIRBankPlan
    ) {
        let replacedBank = activeBank
        let replacedPlan = activePlan
        activeBank = rollbackBank
        activePlan = rollbackPlan
        self.rollbackBank = replacedBank
        self.rollbackPlan = replacedPlan
    }

    private static func makeCandidate(
        _ plan: FIRBankPlan,
        validatedAssets: [FIRFilterID: ValidatedFIRCoefficientAsset]
    ) -> OpaquePointer? {
        guard plan.canLoad,
              let bank = AMRFIRBankCreate(
                UInt32(plan.lanes.count),
                UInt32(plan.maximumTapCount),
                UInt32(plan.partitionSize)
              ) else { return nil }
        let delta: [Float] = [1]
        for (index, lane) in plan.lanes.enumerated() {
            let coefficients: [Float]
            let dryReferenceGain: Float
            switch lane.mode {
            case .latencyMatchedDelta:
                coefficients = delta
                dryReferenceGain = 1
            case .correction:
                guard let filterID = lane.filterID,
                      let validated = validatedAssets[filterID],
                      abs(validated.asset.sampleRate - plan.sampleRate) < 0.5,
                      validated.asset.tapCount <= plan.maximumTapCount else {
                    AMRFIRBankDestroy(bank)
                    return nil
                }
                coefficients = validated.asset.coefficients
                let report = FIRABLevelMatchPlanner.makeReport(
                    coefficients: coefficients,
                    sampleRate: plan.sampleRate,
                    role: lane.role,
                    headroomTrimDB: lane.headroomTrimDB
                )
                dryReferenceGain = report?.dryReferenceGain ?? lane.linearCorrectionGain
            }
            let configured = coefficients.withUnsafeBufferPointer { buffer in
                AMRFIRBankConfigureChannel(
                    bank,
                    UInt32(index),
                    buffer.baseAddress!,
                    UInt32(buffer.count),
                    plan.headroomPolicy.linearInputGain
                )
            }
            guard configured,
                  AMRFIRBankSetDryReferenceGain(
                    bank, UInt32(index), dryReferenceGain) else {
                AMRFIRBankDestroy(bank)
                return nil
            }
            guard AMRFIRBankSetCorrectionEnabled(
                bank,
                UInt32(index),
                lane.mode == .correction
            ) else {
                AMRFIRBankDestroy(bank)
                return nil
            }
        }
        return bank
    }
}
