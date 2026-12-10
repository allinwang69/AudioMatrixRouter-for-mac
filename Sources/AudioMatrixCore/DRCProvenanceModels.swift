import Foundation

public enum RawESSAnalyzerVersion {
    public static let broadbandPilot = "raw-ess-2-pilot"
    public static let roleBandPilot = "raw-ess-3-role-band-pilot"
    public static let capturedTemplatePilot = "raw-ess-4-captured-template-pilot"
    public static let externalReferencePilot = "raw-ess-5-external-reference-pilot"

    public static func supportsTimingPhase(_ value: String) -> Bool {
        value == broadbandPilot
            || value == roleBandPilot
            || value == capturedTemplatePilot
            || value == externalReferencePilot
    }

    public static func usesRoleBandPilot(_ value: String) -> Bool {
        value == roleBandPilot || value == capturedTemplatePilot
    }
}

public struct MeasurementSessionID: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    public var rawValue: String
    public var id: String { rawValue }

    public init(rawValue: String) { self.rawValue = rawValue }
    public init() { rawValue = UUID().uuidString.lowercased() }
}

/// Immutable metadata needed to reanalyse one measurement without guessing
/// which speaker, endpoint, microphone correction, or position produced it.
public struct MeasurementProvenance: Codable, Equatable, Identifiable, Sendable {
    public var id: MeasurementSessionID
    public var physicalSpeakerID: PhysicalSpeakerID
    public var endpointBinding: PhysicalSpeakerEndpointBinding
    public var measurementPositionID: MeasurementPositionID
    public var sampleRate: Double
    public var microphoneInputDeviceUID: String
    public var microphoneCalibrationAssetID: UUID?
    public var microphoneOrientation: CalibrationMicrophoneOrientation
    public var createdAt: Date
    public var analyzerVersion: String
    public var rawAssetIDs: [UUID]
    public var sweepDurationSeconds: Double?
    public var sweepStartFrequencyHz: Double?
    public var sweepEndFrequencyHz: Double?
    public var sweepLevelDBFS: Double?
    public var preRollFrames: Int?
    public var tailFrames: Int?
    public var capturePeakDBFS: Double?
    public var clippedSampleCount: Int?
    public var backgroundNoiseDBFS: Double?
    public var sweepRegionRMSDBFS: Double?
    public var signalToNoiseDB: Double?
    public var analysisSweepStartFrame: Int?
    public var analysisSweepFrameCount: Int?
    public var clockSyncPilotFrameCount: Int?
    public var clockSyncLeadingPilotStartFrame: Int?
    public var clockSyncTrailingPilotStartFrame: Int?
    /// Non-nil only for an acoustic after-verification sweep rendered through
    /// an admitted realtime FIR. These fields prevent corrected captures from
    /// being mistaken for uncorrected solver inputs.
    public var appliedFIRFilterID: FIRFilterID?
    public var appliedFIRCoefficientChecksum: String?
    public var appliedFIRWetMix: Double?
    public var appliedFIRInputTrimDB: Double?
    public var verificationSourceSessionID: MeasurementSessionID?
    /// External acoustic pilot route. Nil preserves legacy same-output pilots.
    public var acousticReferenceEndpoint: PhysicalSpeakerEndpointBinding?
    public var acousticPilotLevelDBFS: Double?
    public var measurementConditionSignature: String?

    public init(
        id: MeasurementSessionID = .init(),
        physicalSpeakerID: PhysicalSpeakerID,
        endpointBinding: PhysicalSpeakerEndpointBinding,
        measurementPositionID: MeasurementPositionID,
        sampleRate: Double,
        microphoneInputDeviceUID: String,
        microphoneCalibrationAssetID: UUID?,
        microphoneOrientation: CalibrationMicrophoneOrientation,
        createdAt: Date = Date(),
        analyzerVersion: String,
        rawAssetIDs: [UUID] = [],
        sweepDurationSeconds: Double? = nil,
        sweepStartFrequencyHz: Double? = nil,
        sweepEndFrequencyHz: Double? = nil,
        sweepLevelDBFS: Double? = nil,
        preRollFrames: Int? = nil,
        tailFrames: Int? = nil,
        capturePeakDBFS: Double? = nil,
        clippedSampleCount: Int? = nil,
        backgroundNoiseDBFS: Double? = nil,
        sweepRegionRMSDBFS: Double? = nil,
        signalToNoiseDB: Double? = nil,
        analysisSweepStartFrame: Int? = nil,
        analysisSweepFrameCount: Int? = nil,
        clockSyncPilotFrameCount: Int? = nil,
        clockSyncLeadingPilotStartFrame: Int? = nil,
        clockSyncTrailingPilotStartFrame: Int? = nil,
        appliedFIRFilterID: FIRFilterID? = nil,
        appliedFIRCoefficientChecksum: String? = nil,
        appliedFIRWetMix: Double? = nil,
        appliedFIRInputTrimDB: Double? = nil,
        verificationSourceSessionID: MeasurementSessionID? = nil
    ) {
        self.id = id
        self.physicalSpeakerID = physicalSpeakerID
        self.endpointBinding = endpointBinding
        self.measurementPositionID = measurementPositionID
        self.sampleRate = sampleRate
        self.microphoneInputDeviceUID = microphoneInputDeviceUID
        self.microphoneCalibrationAssetID = microphoneCalibrationAssetID
        self.microphoneOrientation = microphoneOrientation
        self.createdAt = createdAt
        self.analyzerVersion = analyzerVersion
        self.rawAssetIDs = rawAssetIDs
        self.sweepDurationSeconds = sweepDurationSeconds
        self.sweepStartFrequencyHz = sweepStartFrequencyHz
        self.sweepEndFrequencyHz = sweepEndFrequencyHz
        self.sweepLevelDBFS = sweepLevelDBFS
        self.preRollFrames = preRollFrames
        self.tailFrames = tailFrames
        self.capturePeakDBFS = capturePeakDBFS
        self.clippedSampleCount = clippedSampleCount
        self.backgroundNoiseDBFS = backgroundNoiseDBFS
        self.sweepRegionRMSDBFS = sweepRegionRMSDBFS
        self.signalToNoiseDB = signalToNoiseDB
        self.analysisSweepStartFrame = analysisSweepStartFrame
        self.analysisSweepFrameCount = analysisSweepFrameCount
        self.clockSyncPilotFrameCount = clockSyncPilotFrameCount
        self.clockSyncLeadingPilotStartFrame = clockSyncLeadingPilotStartFrame
        self.clockSyncTrailingPilotStartFrame = clockSyncTrailingPilotStartFrame
        self.appliedFIRFilterID = appliedFIRFilterID
        self.appliedFIRCoefficientChecksum = appliedFIRCoefficientChecksum
        self.appliedFIRWetMix = appliedFIRWetMix
        self.appliedFIRInputTrimDB = appliedFIRInputTrimDB
        self.verificationSourceSessionID = verificationSourceSessionID
        normalize()
    }

    mutating func normalize() {
        endpointBinding.normalize()
        sampleRate = min(384_000, max(8_000, sampleRate.isFinite ? sampleRate : 48_000))
        rawAssetIDs = Self.uniqued(rawAssetIDs)
        appliedFIRCoefficientChecksum = appliedFIRCoefficientChecksum?
            .lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let wet = appliedFIRWetMix {
            appliedFIRWetMix = min(1, max(0, wet.isFinite ? wet : 0))
        }
        if let trim = appliedFIRInputTrimDB {
            appliedFIRInputTrimDB = min(0, max(-24, trim.isFinite ? trim : -24))
        }
    }

    private static func uniqued(_ values: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return values.filter { seen.insert($0).inserted }
    }
}

public struct FIRFilterID: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    public var rawValue: String
    public var id: String { rawValue }

    public init(rawValue: String) { self.rawValue = rawValue }
    public init() { rawValue = UUID().uuidString.lowercased() }
}

/// Complete, immutable design receipt for a solver-produced FIR. This is
/// deliberately metadata-only; coefficients remain in the checksummed asset.
public struct MinimumPhaseFIRDesignProvenance: Codable, Equatable, Sendable {
    public var configuration: MinimumPhaseDRCConfiguration
    public var sourceResponseChecksum: String
    public var configurationChecksum: String
    public var sourceResponsePointCount: Int
    public var maximumDesignedBoostDB: Double
    public var maximumRealizedBoostDB: Double
    public var maximumDesignedCutDB: Double
    public var requiredInputTrimDB: Double
    public var deepNullSuppressedPointCount: Int
    public var maximumPredictionErrorDB: Double
    public var rmsPredictionErrorDB: Double
    /// Optional design-time accounting receipt; never another DSP gain and
    /// never a replacement for coefficient/admission safety evidence.
    public var headroomDesignReceipt: OutputGainLedger? = nil

    public init(
        configuration: MinimumPhaseDRCConfiguration,
        sourceResponseChecksum: String,
        configurationChecksum: String,
        sourceResponsePointCount: Int,
        maximumDesignedBoostDB: Double,
        maximumRealizedBoostDB: Double,
        maximumDesignedCutDB: Double,
        requiredInputTrimDB: Double,
        deepNullSuppressedPointCount: Int,
        maximumPredictionErrorDB: Double,
        rmsPredictionErrorDB: Double
    ) {
        self.configuration = configuration
        self.sourceResponseChecksum = sourceResponseChecksum
        self.configurationChecksum = configurationChecksum
        self.sourceResponsePointCount = sourceResponsePointCount
        self.maximumDesignedBoostDB = maximumDesignedBoostDB
        self.maximumRealizedBoostDB = maximumRealizedBoostDB
        self.maximumDesignedCutDB = maximumDesignedCutDB
        self.requiredInputTrimDB = requiredInputTrimDB
        self.deepNullSuppressedPointCount = deepNullSuppressedPointCount
        self.maximumPredictionErrorDB = maximumPredictionErrorDB
        self.rmsPredictionErrorDB = rmsPredictionErrorDB
    }
}

/// Coefficients remain in a binary asset. This record is the compatibility
/// contract checked before a future realtime engine may enable that asset.
public struct FIRFilterProvenance: Codable, Equatable, Identifiable, Sendable {
    public var id: FIRFilterID
    public var physicalSpeakerID: PhysicalSpeakerID
    public var endpointBinding: PhysicalSpeakerEndpointBinding
    public var sampleRate: Double
    public var outputChannelCount: Int
    public var measurementSessionID: MeasurementSessionID
    public var microphoneCalibrationAssetID: UUID?
    public var solverVersion: String
    public var coefficientAssetID: UUID
    public var coefficientChecksum: String
    public var tapCount: Int
    public var minimumPhaseDesign: MinimumPhaseFIRDesignProvenance?
    /// Set until the owning automatic run passes every requested acoustic check.
    public var trialRunID: UUID? = nil
    /// Non-nil when the FIR was designed from a completed multi-position
    /// magnitude campaign rather than one MLP session.  The MLP session is
    /// still retained in `measurementSessionID` as the timing anchor.
    public var sourceCampaignID: UUID?
    public var createdAt: Date

    public var isMultiPositionDesign: Bool { sourceCampaignID != nil }

    public init(
        id: FIRFilterID = .init(),
        physicalSpeakerID: PhysicalSpeakerID,
        endpointBinding: PhysicalSpeakerEndpointBinding,
        sampleRate: Double,
        outputChannelCount: Int = 1,
        measurementSessionID: MeasurementSessionID,
        microphoneCalibrationAssetID: UUID?,
        solverVersion: String,
        coefficientAssetID: UUID,
        coefficientChecksum: String,
        tapCount: Int,
        minimumPhaseDesign: MinimumPhaseFIRDesignProvenance? = nil,
        sourceCampaignID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.physicalSpeakerID = physicalSpeakerID
        self.endpointBinding = endpointBinding
        self.sampleRate = sampleRate
        self.outputChannelCount = outputChannelCount
        self.measurementSessionID = measurementSessionID
        self.microphoneCalibrationAssetID = microphoneCalibrationAssetID
        self.solverVersion = solverVersion
        self.coefficientAssetID = coefficientAssetID
        self.coefficientChecksum = coefficientChecksum
        self.tapCount = tapCount
        self.minimumPhaseDesign = minimumPhaseDesign
        self.sourceCampaignID = sourceCampaignID
        self.createdAt = createdAt
        normalize()
    }

    mutating func normalize() {
        endpointBinding.normalize()
        sampleRate = min(384_000, max(8_000, sampleRate.isFinite ? sampleRate : 48_000))
        outputChannelCount = min(64, max(1, outputChannelCount))
        tapCount = min(1_048_576, max(1, tapCount))
        coefficientChecksum = coefficientChecksum.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct FIRPlaybackContext: Equatable, Sendable {
    public var physicalSpeakerID: PhysicalSpeakerID
    public var endpointBinding: PhysicalSpeakerEndpointBinding
    public var sampleRate: Double
    public var outputChannelCount: Int
    public var availableMeasurements: [MeasurementSessionID: MeasurementProvenance]
    public var availableCoefficientAssetIDs: Set<UUID>

    public init(
        physicalSpeakerID: PhysicalSpeakerID,
        endpointBinding: PhysicalSpeakerEndpointBinding,
        sampleRate: Double,
        outputChannelCount: Int = 1,
        availableMeasurements: [MeasurementSessionID: MeasurementProvenance],
        availableCoefficientAssetIDs: Set<UUID>
    ) {
        self.physicalSpeakerID = physicalSpeakerID
        self.endpointBinding = endpointBinding
        self.sampleRate = sampleRate
        self.outputChannelCount = outputChannelCount
        self.availableMeasurements = availableMeasurements
        self.availableCoefficientAssetIDs = availableCoefficientAssetIDs
    }
}

public enum FIRCompatibilityIssue: String, Codable, CaseIterable, Sendable {
    case physicalSpeakerMismatch
    case endpointBindingMismatch
    case sampleRateMismatch
    case channelTopologyMismatch
    case measurementSessionMissing
    case measurementProvenanceMismatch
    case microphoneCalibrationMismatch
    case coefficientAssetMissing
    case coefficientChecksumMissing

    public var title: String {
        switch self {
        case .physicalSpeakerMismatch: return L("喇叭身分不符", "Speaker identity mismatch")
        case .endpointBindingMismatch: return L("Endpoint 不符", "Endpoint mismatch")
        case .sampleRateMismatch: return L("Sample rate 不符", "Sample rate mismatch")
        case .channelTopologyMismatch: return L("聲道拓撲不符", "Channel topology mismatch")
        case .measurementSessionMissing: return L("找不到來源量測", "Source measurement not found")
        case .measurementProvenanceMismatch: return L("量測來源不符", "Measurement provenance mismatch")
        case .microphoneCalibrationMismatch: return L("麥克風校正檔不符", "Microphone calibration file mismatch")
        case .coefficientAssetMissing: return L("找不到 FIR 資產", "FIR asset not found")
        case .coefficientChecksumMissing: return L("FIR checksum 缺失", "FIR checksum missing")
        }
    }
}

public struct FIRCompatibilityResult: Equatable, Sendable {
    public var issues: [FIRCompatibilityIssue]
    public var isCompatible: Bool { issues.isEmpty }
}

public extension FIRFilterProvenance {
    func compatibility(with context: FIRPlaybackContext) -> FIRCompatibilityResult {
        var issues: [FIRCompatibilityIssue] = []
        if physicalSpeakerID != context.physicalSpeakerID { issues.append(.physicalSpeakerMismatch) }
        if endpointBinding != context.endpointBinding { issues.append(.endpointBindingMismatch) }
        if abs(sampleRate - context.sampleRate) >= 0.5 { issues.append(.sampleRateMismatch) }
        if outputChannelCount != context.outputChannelCount { issues.append(.channelTopologyMismatch) }
        if let measurement = context.availableMeasurements[measurementSessionID] {
            if measurement.physicalSpeakerID != physicalSpeakerID
                || measurement.endpointBinding != endpointBinding
                || abs(measurement.sampleRate - sampleRate) >= 0.5 {
                issues.append(.measurementProvenanceMismatch)
            }
            if measurement.microphoneCalibrationAssetID != microphoneCalibrationAssetID {
                issues.append(.microphoneCalibrationMismatch)
            }
        } else {
            issues.append(.measurementSessionMissing)
        }
        if !context.availableCoefficientAssetIDs.contains(coefficientAssetID) {
            issues.append(.coefficientAssetMissing)
        }
        if coefficientChecksum.isEmpty { issues.append(.coefficientChecksumMissing) }
        return .init(issues: issues)
    }
}
