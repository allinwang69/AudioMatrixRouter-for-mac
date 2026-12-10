import Foundation

public enum FIRVerificationStagingError: LocalizedError, Equatable {
    case unsupportedFilter
    case sourceMismatch
    case deploymentMismatch
    case correctionLaneMissing
    case duplicateCorrectionLane
    case coefficientMismatch
    case unsafeHeadroom

    public var errorDescription: String? {
        switch self {
        case .unsupportedFilter:
            return L("FIR 不是可做 before／after 驗證的 admitted minimum-phase filter。", "FIR is not an admitted minimum-phase filter eligible for before/after verification.")
        case .sourceMismatch:
            return L("Filter 與 before measurement provenance 不一致。", "Filter does not match the before measurement provenance.")
        case .deploymentMismatch:
            return L("Staged deployment 的 sample rate 或輸出拓撲與 filter 不符。", "Staged deployment sample rate or output topology does not match the filter.")
        case .correctionLaneMissing:
            return L("Staged deployment 找不到指定 correction lane。", "Specified correction lane was not found in the staged deployment.")
        case .duplicateCorrectionLane:
            return L("Staged deployment 重複包含同一個 correction filter。", "Staged deployment contains duplicate entries for the same correction filter.")
        case .coefficientMismatch:
            return L("Staged lane 的 coefficient bytes／tap count 與 FIR checksum 不符。", "Staged lane coefficient bytes or tap count do not match the FIR checksum.")
        case .unsafeHeadroom:
            return L("Staged deployment 的 input trim 不足以覆蓋 filter required headroom。", "Staged deployment input trim is insufficient to cover the filter's required headroom.")
        }
    }
}

public struct FIRVerificationStagingContext: Equatable, Sendable {
    public var logicalOutputIndex: Int
    public var inputTrimDB: Double
    public var coefficientChecksum: String
}

public enum FIRVerificationStagingValidator {
    public static func validate(
        filter: FIRFilterProvenance,
        sourceSession: MeasurementProvenance,
        deployment: FIRPlaybackDeployment
    ) throws -> FIRVerificationStagingContext {
        guard filter.solverVersion == MinimumPhaseFIRAdmission.solverVersion,
              let design = filter.minimumPhaseDesign else {
            throw FIRVerificationStagingError.unsupportedFilter
        }
        guard filter.measurementSessionID == sourceSession.id,
              filter.physicalSpeakerID == sourceSession.physicalSpeakerID,
              filter.endpointBinding == sourceSession.endpointBinding,
              abs(filter.sampleRate - sourceSession.sampleRate) < 0.5,
              filter.microphoneCalibrationAssetID
                == sourceSession.microphoneCalibrationAssetID else {
            throw FIRVerificationStagingError.sourceMismatch
        }
        guard abs(deployment.sampleRate - filter.sampleRate) < 0.5,
              deployment.outputDeviceUIDs.contains(filter.endpointBinding.deviceUID),
              deployment.headroomGain.isFinite,
              deployment.headroomGain > 0,
              deployment.headroomGain <= 1 else {
            throw FIRVerificationStagingError.deploymentMismatch
        }
        let matches = deployment.lanes.filter {
            $0.lane.filterID == filter.id
                && $0.lane.mode == .correction
                && $0.lane.speakerID == filter.physicalSpeakerID
                && $0.lane.endpointBinding == filter.endpointBinding
        }
        guard !matches.isEmpty else {
            throw FIRVerificationStagingError.correctionLaneMissing
        }
        guard matches.count == 1, let lane = matches.first else {
            throw FIRVerificationStagingError.duplicateCorrectionLane
        }
        let encoded: Data
        do {
            encoded = try FIRCoefficientAssetCodec.encode(
                coefficients: lane.coefficients,
                sampleRate: deployment.sampleRate
            )
        } catch {
            throw FIRVerificationStagingError.coefficientMismatch
        }
        let checksum = FIRCoefficientAssetCodec.sha256Hex(encoded)
        guard lane.coefficients.count == filter.tapCount,
              checksum == filter.coefficientChecksum else {
            throw FIRVerificationStagingError.coefficientMismatch
        }
        let laneGain = lane.lane.linearCorrectionGain
        let trim = 20 * log10(Double(laneGain))
        guard trim.isFinite,
              trim >= -24,
              trim <= design.requiredInputTrimDB + 0.02 else {
            throw FIRVerificationStagingError.unsafeHeadroom
        }
        return .init(
            logicalOutputIndex: lane.logicalOutputIndex,
            inputTrimDB: trim,
            coefficientChecksum: checksum
        )
    }
}
