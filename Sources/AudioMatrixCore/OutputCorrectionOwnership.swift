import Foundation

/// One independently-owned correction responsibility. Two active owners for
/// the same domain are always a deployment error; serial DSP stages are not a
/// reason to apply the same correction twice.
public enum OutputCorrectionDomain: String, CaseIterable, Sendable {
    case matrixRouting
    case levelMatching
    case magnitudeResponse
    case arrivalTiming
    case polarity
    case phaseAlignment
    case headroom
    case commonFIRLatency

    public var title: String {
        switch self {
        case .matrixRouting: return "Routing gain／mute"
        case .levelMatching: return "Level matching"
        case .magnitudeResponse: return "Magnitude response"
        case .arrivalTiming: return "Arrival delay"
        case .polarity: return "Speaker polarity"
        case .phaseAlignment: return "Phase alignment"
        case .headroom: return "FIR headroom"
        case .commonFIRLatency: return "Common FIR latency"
        }
    }
}

public enum OutputCorrectionOwner: String, CaseIterable, Sendable {
    case matrixCrosspoint
    case liveOutputTrim
    case minimumPhaseFIR
    case firVerifiedHeadroom
    case legacyOutputDelay
    case legacyOutputPolarity
    case legacyOutputAllPass
    case firLatencyMatchedPath
    case legacyRealtimePEQ
    case futureTimingFIR

    public var title: String {
        switch self {
        case .matrixCrosspoint: return "Matrix crosspoint"
        case .liveOutputTrim: return "Live output trim"
        case .minimumPhaseFIR: return "Minimum-phase FIR"
        case .firVerifiedHeadroom: return "Verified FIR trim"
        case .legacyOutputDelay: return "Legacy fractional delay"
        case .legacyOutputPolarity: return "Legacy output polarity"
        case .legacyOutputAllPass: return "Legacy all-pass"
        case .firLatencyMatchedPath: return "FIR wet／delta bank"
        case .legacyRealtimePEQ: return "Legacy realtime PEQ"
        case .futureTimingFIR: return "Future timing／mixed-phase FIR"
        }
    }
}

public enum OutputCorrectionRuntimeState: String, CaseIterable, Identifiable, Sendable {
    case unstaged
    case stagedDry
    case wet
    case automaticDryFallback
    case rollbackDry

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .unstaged: return "Unstaged"
        case .stagedDry: return "Staged Dry"
        case .wet: return "Wet"
        case .automaticDryFallback: return "Auto Dry"
        case .rollbackDry: return "Rollback"
        }
    }

    public var firBankInstalled: Bool { self != .unstaged }
    public var correctionFIRActive: Bool { self == .wet }
}

public struct OutputCorrectionOwnershipInput: Equatable, Sendable {
    public var speakerID: PhysicalSpeakerID
    public var speakerName: String
    public var runtimeState: OutputCorrectionRuntimeState
    public var hasMinimumPhaseFIR: Bool
    public var firRequiredInputTrimDB: Double
    public var legacyDelayMilliseconds: Double
    public var legacyInvertPolarity: Bool
    public var legacyAllPassEnabled: Bool
    public var requestedLevelTrimDB: Double
    public var liveLevelTrimEnabled: Bool
    public var legacyRealtimePEQEnabled: Bool
    public var firClaimsTiming: Bool
    public var firIncludesLevelMatching: Bool

    public init(
        speakerID: PhysicalSpeakerID,
        speakerName: String,
        runtimeState: OutputCorrectionRuntimeState,
        hasMinimumPhaseFIR: Bool,
        firRequiredInputTrimDB: Double = 0,
        legacyDelayMilliseconds: Double = 0,
        legacyInvertPolarity: Bool = false,
        legacyAllPassEnabled: Bool = false,
        requestedLevelTrimDB: Double = 0,
        liveLevelTrimEnabled: Bool = false,
        legacyRealtimePEQEnabled: Bool = false,
        firClaimsTiming: Bool = false,
        firIncludesLevelMatching: Bool = false
    ) {
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.runtimeState = runtimeState
        self.hasMinimumPhaseFIR = hasMinimumPhaseFIR
        self.firRequiredInputTrimDB = firRequiredInputTrimDB
        self.legacyDelayMilliseconds = legacyDelayMilliseconds
        self.legacyInvertPolarity = legacyInvertPolarity
        self.legacyAllPassEnabled = legacyAllPassEnabled
        self.requestedLevelTrimDB = requestedLevelTrimDB
        self.liveLevelTrimEnabled = liveLevelTrimEnabled
        self.legacyRealtimePEQEnabled = legacyRealtimePEQEnabled
        self.firClaimsTiming = firClaimsTiming
        self.firIncludesLevelMatching = firIncludesLevelMatching
    }
}

public struct OutputCorrectionOwnershipClaim: Identifiable, Equatable, Sendable {
    public var domain: OutputCorrectionDomain
    public var owner: OutputCorrectionOwner
    public var detail: String

    public var id: String { "\(domain.rawValue):\(owner.rawValue)" }
}

public struct OutputCorrectionOwnershipIssue: Identifiable, Equatable, Sendable {
    public var id: String
    public var message: String
    public var isBlocking: Bool
}

public struct OutputCorrectionOwnershipPlan: Identifiable, Equatable, Sendable {
    public var speakerID: PhysicalSpeakerID
    public var speakerName: String
    public var runtimeState: OutputCorrectionRuntimeState
    public var claims: [OutputCorrectionOwnershipClaim]
    public var issues: [OutputCorrectionOwnershipIssue]

    public var id: PhysicalSpeakerID { speakerID }
    public var passed: Bool { !issues.contains(where: \.isBlocking) }

    public func owners(for domain: OutputCorrectionDomain) -> [OutputCorrectionOwner] {
        claims.filter { $0.domain == domain }.map(\.owner)
    }
}

public struct OutputCorrectionStageDefinition: Identifiable, Equatable, Sendable {
    public var order: Int
    public var title: String
    public var owner: String
    public var responsibility: String
    public var bypassBehavior: String

    public var id: Int { order }
}

/// Pure 0.12 ownership contract. It documents the existing pipeline and
/// validates future combinations without staging or changing realtime DSP.
public enum OutputCorrectionOwnershipContract {
    public static let stages: [OutputCorrectionStageDefinition] = [
        .init(
            order: 1,
            title: "Matrix sum",
            owner: "Matrix crosspoints",
            responsibility: "Per-route gain, mute and route polarity",
            bypassBehavior: "Always active"
        ),
        .init(
            order: 2,
            title: "Output polarity",
            owner: "Legacy output correction",
            responsibility: "One speaker-wide 0°／180° polarity",
            bypassBehavior: "Remains active in FIR Dry／Rollback"
        ),
        .init(
            order: 3,
            title: "Fractional delay",
            owner: "Legacy output correction",
            responsibility: "Arrival-time alignment only",
            bypassBehavior: "Remains active in FIR Dry／Rollback"
        ),
        .init(
            order: 4,
            title: "All-pass",
            owner: "Legacy output correction",
            responsibility: "Single-frequency phase alignment only",
            bypassBehavior: "Remains active in FIR Dry／Rollback"
        ),
        .init(
            order: 5,
            title: "FIR wet／delta bank",
            owner: "Minimum-phase FIR bank",
            responsibility: "Magnitude + verified wet-only headroom; common latency in both paths",
            bypassBehavior: "Dry／Rollback uses unity latency-matched delta"
        ),
        .init(
            order: 6,
            title: "Live output trim",
            owner: "Calibration level + independent safety controls",
            responsibility: "Atomic attenuation-only Calibration／Master／Night／SUB composition",
            bypassBehavior: "Remains active in FIR Wet／Dry／Rollback"
        )
    ]

    public static func makePlan(
        _ input: OutputCorrectionOwnershipInput
    ) -> OutputCorrectionOwnershipPlan {
        var claims: [OutputCorrectionOwnershipClaim] = [
            .init(
                domain: .matrixRouting,
                owner: .matrixCrosspoint,
                detail: "Per-route semantics only"
            )
        ]
        var issues: [OutputCorrectionOwnershipIssue] = []

        if input.runtimeState.firBankInstalled {
            claims.append(.init(
                domain: .commonFIRLatency,
                owner: .firLatencyMatchedPath,
                detail: input.runtimeState.correctionFIRActive
                    ? "Wet and dry paths share partition latency"
                    : "Unity delta path retains partition latency"
            ))
        }
        if input.runtimeState.correctionFIRActive {
            if input.hasMinimumPhaseFIR {
                claims.append(.init(
                    domain: .magnitudeResponse,
                    owner: .minimumPhaseFIR,
                    detail: "0.11 admitted magnitude correction"
                ))
                claims.append(.init(
                    domain: .headroom,
                    owner: .firVerifiedHeadroom,
                    detail: String(format: "Wet-only %.2f dB", input.firRequiredInputTrimDB)
                ))
                if input.firClaimsTiming {
                    for domain in [
                        OutputCorrectionDomain.arrivalTiming,
                        .polarity,
                        .phaseAlignment
                    ] {
                        claims.append(.init(
                            domain: domain,
                            owner: .futureTimingFIR,
                            detail: "Timing-capable FIR claim"
                        ))
                    }
                }
                if input.firIncludesLevelMatching {
                    claims.append(.init(
                        domain: .levelMatching,
                        owner: .minimumPhaseFIR,
                        detail: "FIR contains output level matching"
                    ))
                }
            } else {
                issues.append(.init(
                    id: "wet-without-fir",
                    message: L(
                        "Wet state 沒有 admitted minimum-phase FIR。",
                        "Wet state has no admitted minimum-phase FIR."
                    ),
                    isBlocking: true
                ))
            }
        }
        if input.legacyRealtimePEQEnabled {
            claims.append(.init(
                domain: .magnitudeResponse,
                owner: .legacyRealtimePEQ,
                detail: "Legacy PEQ magnitude path"
            ))
        }
        if input.legacyDelayMilliseconds > 0.000_1 {
            claims.append(.init(
                domain: .arrivalTiming,
                owner: .legacyOutputDelay,
                detail: String(format: "%.3f ms", input.legacyDelayMilliseconds)
            ))
        }
        if input.legacyInvertPolarity {
            claims.append(.init(
                domain: .polarity,
                owner: .legacyOutputPolarity,
                detail: "180° inversion"
            ))
        }
        if input.legacyAllPassEnabled {
            claims.append(.init(
                domain: .phaseAlignment,
                owner: .legacyOutputAllPass,
                detail: "Realtime first-order all-pass"
            ))
        }
        if input.liveLevelTrimEnabled {
            claims.append(.init(
                domain: .levelMatching,
                owner: .liveOutputTrim,
                detail: String(format: "%.2f dB", input.requestedLevelTrimDB)
            ))
        } else if abs(input.requestedLevelTrimDB) > 0.001 {
            issues.append(.init(
                id: "level-trim-pending",
                message: String(
                    format: L(
                        "Level trim %.2f dB 目前只保存、尚未接入 realtime；不會暗中套用。",
                        "Level trim %.2f dB is currently saved only and not yet wired to realtime; it will not be applied silently."
                    ),
                    input.requestedLevelTrimDB
                ),
                isBlocking: false
            ))
        }

        if !input.firRequiredInputTrimDB.isFinite
            || input.firRequiredInputTrimDB < -24
            || input.firRequiredInputTrimDB > 0 {
            issues.append(.init(
                id: "invalid-fir-headroom",
                message: L(
                    "FIR verified trim 必須是有限的 −24…0 dB。",
                    "FIR verified trim must be finite and within −24…0 dB."
                ),
                isBlocking: true
            ))
        }
        if !input.requestedLevelTrimDB.isFinite
            || input.requestedLevelTrimDB < -48
            || input.requestedLevelTrimDB > 0 {
            issues.append(.init(
                id: "invalid-level-trim",
                message: L(
                    "Output level trim 必須是有限的 −48…0 dB。",
                    "Output level trim must be finite and within −48…0 dB."
                ),
                isBlocking: true
            ))
        }

        for domain in OutputCorrectionDomain.allCases {
            let owners = claims.filter { $0.domain == domain }.map(\.owner)
            guard owners.count > 1 else { continue }
            issues.append(.init(
                id: "duplicate-\(domain.rawValue)",
                message: L(
                    "\(domain.title) 有重複 owner：\(owners.map(\.title).joined(separator: " + "))。",
                    "\(domain.title) has duplicate owners: \(owners.map(\.title).joined(separator: " + "))."
                ),
                isBlocking: true
            ))
        }
        return .init(
            speakerID: input.speakerID,
            speakerName: input.speakerName,
            runtimeState: input.runtimeState,
            claims: claims,
            issues: issues
        )
    }
}

public enum OutputLevelTrimPolicy {
    public static let minimumDecibels = -48.0
    public static let maximumDecibels = 0.0

    /// Returns nil instead of clamping so corrupted or positive-gain state can
    /// never silently reach the realtime output stage.
    public static func linearGain(decibels: Double) -> Float? {
        guard decibels.isFinite,
              (minimumDecibels...maximumDecibels).contains(decibels) else { return nil }
        let gain = pow(10, decibels / 20)
        guard gain.isFinite, gain > 0, gain <= 1 else { return nil }
        return Float(gain)
    }

    public static func rampFrameCount(
        sampleRate: Double,
        bufferFrames: Int,
        requestedMilliseconds: Double = 20
    ) -> Int? {
        guard sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 384_000,
              (1...8_192).contains(bufferFrames),
              requestedMilliseconds.isFinite,
              (0...10_000).contains(requestedMilliseconds) else { return nil }
        let requested = Int((sampleRate * requestedMilliseconds / 1_000).rounded(.up))
        return max(bufferFrames, requested)
    }
}

public struct OutputLevelTrimRuntimeDiagnostics: Equatable, Sendable {
    public var currentLinearGain: Float
    public var targetLinearGain: Float
    public var postTrimPeakLinear: Float
    public var postTrimHeldPeakLinear: Float
    public var snapshotGeneration: UInt64
    public var callbackIndex: UInt64
    public var rawMatrixPeakLinear: Float
    public var correctedMatrixPeakLinear: Float
    public var postFIRPeakLinear: Float
    public var rawMatrixHeldPeakLinear: Float
    public var correctedMatrixHeldPeakLinear: Float
    public var postFIRHeldPeakLinear: Float
    public var matrixOverRangeCount: UInt64
    public var timingOverRangeCount: UInt64
    public var firBypassMismatchCount: UInt64
    public var trimViolationCount: UInt64
    public var hardwareCopyMismatchCount: UInt64
    public var hardwareOverRangeCount: UInt64
    public var hardwareNonFiniteCount: UInt64
    public var outputUnderrunCount: UInt64
    public var outputDroppedFrameCount: UInt64
    public var hardwareBufferPeakLinear: Float
    public var hardwareBufferHeldPeakLinear: Float
    public var lfeLimitedSampleCount: UInt64
    public var lfeGatedBlockCount: UInt64
    public var lfeReductionDB: Float
    public var lfeProtectionMode: UInt32
    public var integratedBassHeadroom: Bool

    public init(
        currentLinearGain: Float,
        targetLinearGain: Float,
        postTrimPeakLinear: Float = 0,
        postTrimHeldPeakLinear: Float = 0,
        snapshotGeneration: UInt64 = 0,
        callbackIndex: UInt64 = 0,
        rawMatrixPeakLinear: Float = 0,
        correctedMatrixPeakLinear: Float = 0,
        postFIRPeakLinear: Float = 0,
        rawMatrixHeldPeakLinear: Float = 0,
        correctedMatrixHeldPeakLinear: Float = 0,
        postFIRHeldPeakLinear: Float = 0,
        matrixOverRangeCount: UInt64 = 0,
        timingOverRangeCount: UInt64 = 0,
        firBypassMismatchCount: UInt64 = 0,
        trimViolationCount: UInt64 = 0,
        hardwareCopyMismatchCount: UInt64 = 0,
        hardwareOverRangeCount: UInt64 = 0,
        hardwareNonFiniteCount: UInt64 = 0,
        outputUnderrunCount: UInt64 = 0,
        outputDroppedFrameCount: UInt64 = 0,
        hardwareBufferPeakLinear: Float = 0,
        hardwareBufferHeldPeakLinear: Float = 0,
        lfeLimitedSampleCount: UInt64 = 0,
        lfeGatedBlockCount: UInt64 = 0,
        lfeReductionDB: Float = 0,
        lfeProtectionMode: UInt32 = 0,
        integratedBassHeadroom: Bool = false
    ) {
        self.currentLinearGain = currentLinearGain
        self.targetLinearGain = targetLinearGain
        self.postTrimPeakLinear = postTrimPeakLinear
        self.postTrimHeldPeakLinear = postTrimHeldPeakLinear
        self.snapshotGeneration = snapshotGeneration
        self.callbackIndex = callbackIndex
        self.rawMatrixPeakLinear = rawMatrixPeakLinear
        self.correctedMatrixPeakLinear = correctedMatrixPeakLinear
        self.postFIRPeakLinear = postFIRPeakLinear
        self.rawMatrixHeldPeakLinear = rawMatrixHeldPeakLinear
        self.correctedMatrixHeldPeakLinear = correctedMatrixHeldPeakLinear
        self.postFIRHeldPeakLinear = postFIRHeldPeakLinear
        self.matrixOverRangeCount = matrixOverRangeCount
        self.timingOverRangeCount = timingOverRangeCount
        self.firBypassMismatchCount = firBypassMismatchCount
        self.trimViolationCount = trimViolationCount
        self.hardwareCopyMismatchCount = hardwareCopyMismatchCount
        self.hardwareOverRangeCount = hardwareOverRangeCount
        self.hardwareNonFiniteCount = hardwareNonFiniteCount
        self.outputUnderrunCount = outputUnderrunCount
        self.outputDroppedFrameCount = outputDroppedFrameCount
        self.hardwareBufferPeakLinear = hardwareBufferPeakLinear
        self.hardwareBufferHeldPeakLinear = hardwareBufferHeldPeakLinear
        self.lfeLimitedSampleCount = lfeLimitedSampleCount
        self.lfeGatedBlockCount = lfeGatedBlockCount
        self.lfeReductionDB = lfeReductionDB
        self.lfeProtectionMode = lfeProtectionMode
        self.integratedBassHeadroom = integratedBassHeadroom
    }

    public var currentDecibels: Double {
        currentLinearGain > 0 ? 20 * log10(Double(currentLinearGain)) : -.infinity
    }

    public var targetDecibels: Double {
        targetLinearGain > 0 ? 20 * log10(Double(targetLinearGain)) : -.infinity
    }

    public var postTrimPeakDecibels: Double {
        postTrimPeakLinear > 0 ? 20 * log10(Double(postTrimPeakLinear)) : -.infinity
    }

    public var postTrimHeldPeakDecibels: Double {
        postTrimHeldPeakLinear > 0
            ? 20 * log10(Double(postTrimHeldPeakLinear))
            : -.infinity
    }

    public var rawMatrixPeakDecibels: Double { Self.decibels(rawMatrixPeakLinear) }
    public var correctedMatrixPeakDecibels: Double { Self.decibels(correctedMatrixPeakLinear) }
    public var postFIRPeakDecibels: Double { Self.decibels(postFIRPeakLinear) }
    public var rawMatrixHeldPeakDecibels: Double { Self.decibels(rawMatrixHeldPeakLinear) }
    public var correctedMatrixHeldPeakDecibels: Double { Self.decibels(correctedMatrixHeldPeakLinear) }
    public var postFIRHeldPeakDecibels: Double { Self.decibels(postFIRHeldPeakLinear) }
    public var hardwareBufferPeakDecibels: Double { Self.decibels(hardwareBufferPeakLinear) }
    public var hardwareBufferHeldPeakDecibels: Double { Self.decibels(hardwareBufferHeldPeakLinear) }

    public var hasBlockViolation: Bool {
        (!integratedBassHeadroom && matrixOverRangeCount > 0) || timingOverRangeCount > 0
            || (integratedBassHeadroom && lfeReductionDB > 0.01)
            || firBypassMismatchCount > 0 || trimViolationCount > 0
            || hardwareCopyMismatchCount > 0 || hardwareOverRangeCount > 0
            || hardwareNonFiniteCount > 0 || outputUnderrunCount > 0
            || outputDroppedFrameCount > 0
    }

    private static func decibels(_ linear: Float) -> Double {
        linear > 0 ? 20 * log10(Double(linear)) : -.infinity
    }
}
