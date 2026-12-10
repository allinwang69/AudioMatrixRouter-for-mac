import Foundation

public enum MinimumPhaseFIRAdmissionError: LocalizedError, Equatable {
    case exitGateNotPassed
    case sessionNotCoveredByGate
    case reanalysisNotCurrent
    case speakerIdentityMismatch
    case endpointBindingChanged
    case sampleRateMismatch
    case staleSourceResponse
    case staleConfiguration
    case invalidCoefficients
    case invalidMetrics
    case unsafeHeadroom
    case predictionToleranceExceeded

    public var errorDescription: String? {
        switch self {
        case .exitGateNotPassed:
            return L(
                "這組量測目前未通過 0.10 Magnitude EXIT EVIDENCE。",
                "This measurement set has not passed the 0.10 Magnitude EXIT EVIDENCE gate."
            )
        case .sessionNotCoveredByGate:
            return L(
                "選取的 session 不在目前通過的 exit-gate 集合內。",
                "The selected session is not in the currently passing exit-gate set."
            )
        case .reanalysisNotCurrent:
            return L(
                "目前的 deterministic raw reanalysis 不完整或不再通過。",
                "The current deterministic raw reanalysis is incomplete or no longer passing."
            )
        case .speakerIdentityMismatch:
            return L(
                "量測來源與目前實體喇叭身分不符。",
                "The measurement source does not match the current physical speaker identity."
            )
        case .endpointBindingChanged:
            return L(
                "量測後輸出 endpoint 已變更；請重新量測再產生濾波器。",
                "The output endpoint changed after measurement; re-measure before generating a filter."
            )
        case .sampleRateMismatch:
            return L(
                "Session、reanalysis、solver 或 FIR sample rate 不一致。",
                "Sample rate mismatch across session, reanalysis, solver, or FIR."
            )
        case .staleSourceResponse:
            return L(
                "量測 response 已變更；請重新產生預覽。",
                "The measured response has changed; regenerate the preview."
            )
        case .staleConfiguration:
            return L(
                "Solver 設定已變更；請重新產生預覽。",
                "The solver configuration has changed; regenerate the preview."
            )
        case .invalidCoefficients:
            return L(
                "FIR coefficient 數量或數值無效。",
                "Invalid FIR coefficient count or values."
            )
        case .invalidMetrics:
            return L(
                "Solver 指標不完整、非有限值或超出設計限制。",
                "Solver metrics are incomplete, non-finite, or outside design limits."
            )
        case .unsafeHeadroom:
            return L(
                "所需 input trim 無法安全覆蓋 FIR 的實際 boost。",
                "Required input trim does not safely cover the realized FIR boost."
            )
        case .predictionToleranceExceeded:
            return L(
                "FIR 重新預測誤差超過 1 dB admission 上限。",
                "FIR re-prediction error exceeds the 1 dB admission limit."
            )
        }
    }
}

public struct MinimumPhaseFIRAdmissionPlan: Equatable, Sendable {
    public var physicalSpeakerID: PhysicalSpeakerID
    public var endpointBinding: PhysicalSpeakerEndpointBinding
    public var measurementSessionID: MeasurementSessionID
    public var microphoneCalibrationAssetID: UUID?
    public var sampleRate: Double
    public var coefficients: [Float]
    public var designProvenance: MinimumPhaseFIRDesignProvenance
}

/// Fail-closed boundary between an offline preview and a persistent FIR asset.
/// It does not stage or engage realtime playback.
public enum MinimumPhaseFIRAdmission {
    public static let solverVersion = "minimum-phase-magnitude-v1"
    public static let maximumPredictionErrorDB = 1.0

    /// Shared offline prediction gate; not a substitute for source, headroom,
    /// asset or realtime admission. Rejected previews remain inspectable.
    public static func predictionPassed(_ result: MinimumPhaseDRCResult) -> Bool {
        result.maximumPredictionErrorDB.isFinite
            && result.rmsPredictionErrorDB.isFinite
            && result.maximumPredictionErrorDB >= 0
            && result.rmsPredictionErrorDB >= 0
            && result.maximumPredictionErrorDB <= maximumPredictionErrorDB + 1e-9
            && result.rmsPredictionErrorDB <= result.maximumPredictionErrorDB + 1e-9
    }

    public static func validate(
        session: MeasurementProvenance,
        speaker: PhysicalSpeaker,
        exitGateReport: RawESSExitGateReport,
        reanalysisReport: RawESSReanalysisReport,
        configuration: MinimumPhaseDRCConfiguration,
        result: MinimumPhaseDRCResult
    ) throws -> MinimumPhaseFIRAdmissionPlan {
        guard exitGateReport.magnitudePassed else {
            throw MinimumPhaseFIRAdmissionError.exitGateNotPassed
        }
        guard exitGateReport.sessionIDs.contains(session.id),
              ESSRepeatabilityAnalyzer.groupID(for: session) == exitGateReport.groupID else {
            throw MinimumPhaseFIRAdmissionError.sessionNotCoveredByGate
        }
        guard reanalysisReport.sessionID == session.id,
              reanalysisReport.passed else {
            throw MinimumPhaseFIRAdmissionError.reanalysisNotCurrent
        }
        guard speaker.id == session.physicalSpeakerID else {
            throw MinimumPhaseFIRAdmissionError.speakerIdentityMismatch
        }
        guard speaker.endpointBinding == session.endpointBinding else {
            throw MinimumPhaseFIRAdmissionError.endpointBindingChanged
        }
        guard approximatelyEqual(session.sampleRate, reanalysisReport.captureSampleRate),
              approximatelyEqual(session.sampleRate, configuration.sampleRate),
              approximatelyEqual(session.sampleRate, result.sampleRate) else {
            throw MinimumPhaseFIRAdmissionError.sampleRateMismatch
        }

        let sourceResponse = reanalysisReport.repeatabilityFrequencyResponse
        guard result.sourceResponseChecksum.count == 64,
              result.sourceResponseChecksum
                == MinimumPhaseDRCSolver.fingerprint(measuredResponse: sourceResponse) else {
            throw MinimumPhaseFIRAdmissionError.staleSourceResponse
        }
        guard result.configurationChecksum.count == 64,
              result.configurationChecksum
                == MinimumPhaseDRCSolver.fingerprint(configuration: configuration) else {
            throw MinimumPhaseFIRAdmissionError.staleConfiguration
        }
        guard result.coefficients.count == configuration.tapCount,
              !result.coefficients.isEmpty,
              result.coefficients.allSatisfy(\.isFinite) else {
            throw MinimumPhaseFIRAdmissionError.invalidCoefficients
        }
        let metrics = [
            result.maximumDesignedBoostDB,
            result.maximumRealizedBoostDB,
            result.maximumDesignedCutDB,
            result.requiredInputTrimDB,
            result.maximumPredictionErrorDB,
            result.rmsPredictionErrorDB,
            result.maximumPredictionErrorFrequencyHz
        ]
        guard metrics.allSatisfy(\.isFinite),
              result.maximumDesignedBoostDB >= -0.001,
              result.maximumDesignedBoostDB <= configuration.maximumBoostDB + 0.01,
              result.maximumDesignedCutDB >= -0.001,
              result.maximumDesignedCutDB <= configuration.maximumCutDB + 0.01,
              result.maximumRealizedBoostDB >= -0.001,
              result.maximumRealizedBoostDB <= 24,
              result.deepNullSuppressedPointCount >= 0,
              result.targetResponse.count == sourceResponse.count,
              result.requestedCorrectionResponse.count == sourceResponse.count,
              result.predictedResponse.count == sourceResponse.count else {
            throw MinimumPhaseFIRAdmissionError.invalidMetrics
        }
        guard predictionPassed(result) else {
            throw MinimumPhaseFIRAdmissionError.predictionToleranceExceeded
        }
        let expectedTrim = MinimumPhaseDRCSolver.requiredInputTrimDB(
            maximumDesignedBoostDB: result.maximumDesignedBoostDB,
            maximumRealizedBoostDB: result.maximumRealizedBoostDB,
            headroomSafetyDB: configuration.headroomSafetyDB
        )
        guard result.requiredInputTrimDB <= 0,
              result.requiredInputTrimDB >= -24,
              abs(result.requiredInputTrimDB - expectedTrim) <= 0.02 else {
            throw MinimumPhaseFIRAdmissionError.unsafeHeadroom
        }

        return .init(
            physicalSpeakerID: session.physicalSpeakerID,
            endpointBinding: session.endpointBinding,
            measurementSessionID: session.id,
            microphoneCalibrationAssetID: session.microphoneCalibrationAssetID,
            sampleRate: session.sampleRate,
            coefficients: result.coefficients,
            designProvenance: .init(
                configuration: configuration,
                sourceResponseChecksum: result.sourceResponseChecksum,
                configurationChecksum: result.configurationChecksum,
                sourceResponsePointCount: sourceResponse.count,
                maximumDesignedBoostDB: result.maximumDesignedBoostDB,
                maximumRealizedBoostDB: result.maximumRealizedBoostDB,
                maximumDesignedCutDB: result.maximumDesignedCutDB,
                requiredInputTrimDB: result.requiredInputTrimDB,
                deepNullSuppressedPointCount: result.deepNullSuppressedPointCount,
                maximumPredictionErrorDB: result.maximumPredictionErrorDB,
                rmsPredictionErrorDB: result.rmsPredictionErrorDB
            )
        )
    }

    private static func approximatelyEqual(_ lhs: Double, _ rhs: Double) -> Bool {
        lhs.isFinite && rhs.isFinite && abs(lhs - rhs) < 0.5
    }
}
