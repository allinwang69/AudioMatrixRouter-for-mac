import Foundation

public struct BeforeAfterDRCVerificationThresholds: Codable, Equatable, Sendable {
    public var minimumSignalToNoiseDB: Double
    public var maximumCapturePeakDBFS: Double
    public var maximumPredictionAgreementRMSDB: Double
    public var maximumPredictionAgreementP95DB: Double
    public var maximumLevelShiftErrorDB: Double
    public var lowErrorWorseningAllowanceDB: Double

    public init(
        minimumSignalToNoiseDB: Double = 20,
        maximumCapturePeakDBFS: Double = -0.1,
        maximumPredictionAgreementRMSDB: Double = 3,
        maximumPredictionAgreementP95DB: Double = 5,
        maximumLevelShiftErrorDB: Double = 2.5,
        lowErrorWorseningAllowanceDB: Double = 0.25
    ) {
        self.minimumSignalToNoiseDB = minimumSignalToNoiseDB
        self.maximumCapturePeakDBFS = maximumCapturePeakDBFS
        self.maximumPredictionAgreementRMSDB = maximumPredictionAgreementRMSDB
        self.maximumPredictionAgreementP95DB = maximumPredictionAgreementP95DB
        self.maximumLevelShiftErrorDB = maximumLevelShiftErrorDB
        self.lowErrorWorseningAllowanceDB = lowErrorWorseningAllowanceDB
    }
}

public struct BeforeAfterDRCVerificationReport: Equatable, Sendable {
    public var filterID: FIRFilterID
    public var sourceSessionID: MeasurementSessionID
    public var afterSessionID: MeasurementSessionID
    public var evaluatedFrequencyPointCount: Int
    public var actionableFrequencyPointCount: Int
    public var beforeAlignmentOffsetDB: Double
    public var afterAlignmentOffsetDB: Double
    public var beforeTargetErrorRMSDB: Double
    public var afterTargetErrorRMSDB: Double
    public var beforeTargetErrorP95DB: Double
    public var afterTargetErrorP95DB: Double
    public var targetErrorImprovementDB: Double
    public var predictionAgreementRMSDB: Double
    public var predictionAgreementP95DB: Double
    public var observedBroadbandLevelShiftDB: Double
    public var expectedBroadbandLevelShiftDB: Double
    public var levelShiftErrorDB: Double
    public var afterSignalToNoiseDB: Double
    public var afterCapturePeakDBFS: Double
    public var passed: Bool
    public var failureReasons: [String]
}

public enum BeforeAfterDRCVerificationError: LocalizedError, Equatable {
    case sourceExitGateNotPassed
    case unsupportedFilter
    case sourceBindingMismatch
    case afterBindingMismatch
    case afterReanalysisNotPassed
    case frequencyGridMismatch
    case designReceiptMismatch
    case insufficientFrequencyData

    public var errorDescription: String? {
        switch self {
        case .sourceExitGateNotPassed:
            return L("來源 session 不再具有通過的 0.10 Magnitude EXIT EVIDENCE。", "The source session no longer has passing 0.10 Magnitude EXIT EVIDENCE.")
        case .unsupportedFilter:
            return L("濾波器不是目前支援的 minimum-phase magnitude solver 資產。", "The filter is not a supported minimum-phase magnitude solver asset.")
        case .sourceBindingMismatch:
            return L("濾波器與 before session／reanalysis 的來源綁定不一致。", "The filter's source binding does not match the before session or reanalysis.")
        case .afterBindingMismatch:
            return L("After session 未綁定完全相同的喇叭、位置、麥克風、sweep 與 FIR。", "The after session is not bound to the exact same speaker, position, microphone, sweep, and FIR.")
        case .afterReanalysisNotPassed:
            return L("After session 尚未通過 raw deterministic reanalysis。", "The after session has not passed raw deterministic reanalysis.")
        case .frequencyGridMismatch:
            return L("Before／after frequency grid 不一致。", "Before and after frequency grids do not match.")
        case .designReceiptMismatch:
            return L("保存的 solver design receipt 無法由來源 response 重現。", "The saved solver design receipt cannot be reproduced from the source response.")
        case .insufficientFrequencyData:
            return L("Correction band 內沒有足夠的 before／after 頻率資料。", "Insufficient before/after frequency data within the correction band.")
        }
    }
}

public enum BeforeAfterDRCVerifier {
    /// Safety ceiling for optional FIR After pre-trim compensation so digital
    /// excitation remains safely below full scale and acoustic output after FIR
    /// pre-trim never exceeds the Before measurement drive.
    public static let maximumCompensatedSweepLevelDBFS: Double = -18.0

    public static func effectiveAfterSweepLevelDBFS(
        sourceLevelDBFS: Double,
        appliedInputTrimDB: Double,
        isLowFrequency: Bool,
        compensatePreTrim: Bool,
        maximumAllowedDBFS: Double = maximumCompensatedSweepLevelDBFS
    ) -> Double {
        guard compensatePreTrim,
              !isLowFrequency,
              sourceLevelDBFS.isFinite,
              appliedInputTrimDB.isFinite,
              appliedInputTrimDB < -0.05 else {
            return sourceLevelDBFS
        }
        let ceiling = min(maximumCompensatedSweepLevelDBFS, maximumAllowedDBFS)
        let target = min(ceiling, sourceLevelDBFS - appliedInputTrimDB)
        return max(sourceLevelDBFS, target)
    }

    public static func evaluate(
        filter: FIRFilterProvenance,
        sourceSession: MeasurementProvenance,
        sourceReanalysis: RawESSReanalysisReport,
        sourceExitGate: RawESSExitGateReport,
        afterSession: MeasurementProvenance,
        afterReanalysis: RawESSReanalysisReport,
        thresholds: BeforeAfterDRCVerificationThresholds = .init()
    ) throws -> BeforeAfterDRCVerificationReport {
        guard sourceExitGate.magnitudePassed,
              sourceExitGate.sessionIDs.contains(sourceSession.id) else {
            throw BeforeAfterDRCVerificationError.sourceExitGateNotPassed
        }
        guard filter.solverVersion == MinimumPhaseFIRAdmission.solverVersion,
              let design = filter.minimumPhaseDesign else {
            throw BeforeAfterDRCVerificationError.unsupportedFilter
        }
        guard sourceSession.appliedFIRFilterID == nil,
              filter.measurementSessionID == sourceSession.id,
              filter.physicalSpeakerID == sourceSession.physicalSpeakerID,
              filter.endpointBinding == sourceSession.endpointBinding,
              abs(filter.sampleRate - sourceSession.sampleRate) < 0.5,
              filter.microphoneCalibrationAssetID
                == sourceSession.microphoneCalibrationAssetID,
              sourceReanalysis.sessionID == sourceSession.id,
              sourceReanalysis.passed else {
            throw BeforeAfterDRCVerificationError.sourceBindingMismatch
        }
        guard afterSession.appliedFIRFilterID == filter.id,
              afterSession.appliedFIRCoefficientChecksum == filter.coefficientChecksum,
              afterSession.verificationSourceSessionID == sourceSession.id,
              (afterSession.appliedFIRWetMix ?? 0) >= 0.999,
              let appliedTrim = afterSession.appliedFIRInputTrimDB,
              appliedTrim <= design.requiredInputTrimDB + 0.02,
              Set(afterSession.rawAssetIDs).count == 3,
              sameAcousticConditions(sourceSession, afterSession) else {
            throw BeforeAfterDRCVerificationError.afterBindingMismatch
        }
        guard afterReanalysis.sessionID == afterSession.id,
              afterReanalysis.passed else {
            throw BeforeAfterDRCVerificationError.afterReanalysisNotPassed
        }

        let before = sourceReanalysis.repeatabilityFrequencyResponse
        let after = afterReanalysis.repeatabilityFrequencyResponse
        let beforeAbsolute = sourceReanalysis.spatialMagnitudeResponse.isEmpty
            ? before : sourceReanalysis.spatialMagnitudeResponse
        let afterAbsolute = afterReanalysis.spatialMagnitudeResponse.isEmpty
            ? after : afterReanalysis.spatialMagnitudeResponse
        guard before.count == after.count,
              zip(before, after).allSatisfy({
                  abs($0.frequencyHz - $1.frequencyHz)
                    <= max(0.001, $0.frequencyHz * 1.0e-6)
              }),
              beforeAbsolute.count == before.count,
              afterAbsolute.count == after.count,
              zip(beforeAbsolute, afterAbsolute).allSatisfy({
                  abs($0.frequencyHz - $1.frequencyHz)
                    <= max(0.001, $0.frequencyHz * 1.0e-6)
              }) else {
            throw BeforeAfterDRCVerificationError.frequencyGridMismatch
        }
        let reproduced: MinimumPhaseDRCResult
        do {
            reproduced = try MinimumPhaseDRCSolver.design(
                measuredResponse: before,
                configuration: design.configuration
            )
        } catch {
            throw BeforeAfterDRCVerificationError.designReceiptMismatch
        }
        guard reproduced.sourceResponseChecksum == design.sourceResponseChecksum,
              reproduced.configurationChecksum == design.configurationChecksum,
              approximatelyEqual(
                reproduced.maximumDesignedBoostDB,
                design.maximumDesignedBoostDB
              ),
              approximatelyEqual(
                reproduced.maximumRealizedBoostDB,
                design.maximumRealizedBoostDB
              ),
              approximatelyEqual(
                reproduced.maximumDesignedCutDB,
                design.maximumDesignedCutDB
              ),
              reproduced.deepNullSuppressedPointCount
                == design.deepNullSuppressedPointCount else {
            throw BeforeAfterDRCVerificationError.designReceiptMismatch
        }

        let upper = min(
            design.configuration.upperCorrectionFrequencyHz,
            design.configuration.sampleRate * 0.48
        )
        let indices = before.indices.filter {
            before[$0].frequencyHz >= design.configuration.lowerCorrectionFrequencyHz
                && before[$0].frequencyHz <= upper
        }
        guard indices.count >= 16 else {
            throw BeforeAfterDRCVerificationError.insufficientFrequencyData
        }
        let actionableIndices = indices.filter {
            abs(reproduced.requestedCorrectionResponse[$0].magnitudeDB) >= 0.25
        }
        guard actionableIndices.count >= 8 else {
            throw BeforeAfterDRCVerificationError.insufficientFrequencyData
        }
        let beforeMagnitudes = indices.map { before[$0].magnitudeDB }
        let afterMagnitudes = indices.map { after[$0].magnitudeDB }
        let targetMagnitudes = indices.map {
            design.configuration.targetCurve.gainDB(at: before[$0].frequencyHz)
        }
        let predictedMagnitudes = indices.map { reproduced.predictedResponse[$0].magnitudeDB }
        let beforeOffset = median(zip(targetMagnitudes, beforeMagnitudes).map(-))
        let afterOffset = median(zip(targetMagnitudes, afterMagnitudes).map(-))
        let beforeErrors = actionableIndices.map {
            abs(before[$0].magnitudeDB + beforeOffset
                - design.configuration.targetCurve.gainDB(at: before[$0].frequencyHz))
        }
        let afterErrors = actionableIndices.map {
            abs(after[$0].magnitudeDB + afterOffset
                - design.configuration.targetCurve.gainDB(at: after[$0].frequencyHz))
        }
        // Shape metrics intentionally use normalized responses. Broadband
        // gain must use the unnormalized transfer response; normalized curves
        // remove exactly the FIR trim this gate is meant to verify.
        let observedDelta = indices.map {
            afterAbsolute[$0].magnitudeDB - beforeAbsolute[$0].magnitudeDB
        }
        let predictedDelta = zip(predictedMagnitudes, beforeMagnitudes).map(-)
        let observedDeltaOffset = median(observedDelta)
        let predictedDeltaOffset = median(predictedDelta)
        let predictionResiduals = zip(observedDelta, predictedDelta).map {
            abs(($0 - observedDeltaOffset) - ($1 - predictedDeltaOffset))
        }
        let beforeRMS = rms(beforeErrors)
        let afterRMS = rms(afterErrors)
        let beforeP95 = percentile95(beforeErrors)
        let afterP95 = percentile95(afterErrors)
        let levelShift = median(observedDelta)
        let expectedLevelShift = median(predictedDelta) + appliedTrim
        let levelShiftError = abs(levelShift - expectedLevelShift)
        let predictionRMS = rms(predictionResiduals)
        let predictionP95 = percentile95(predictionResiduals)
        let requiredImprovement = beforeRMS > 1
            ? min(1, max(0.25, beforeRMS * 0.10))
            : 0

        var reasons: [String] = []
        if afterReanalysis.quality.clippedSampleCount > 0 {
            reasons.append(L("after capture 發生 clipping", "Clipping occurred during the after capture"))
        }
        if afterReanalysis.quality.signalToNoiseDB < thresholds.minimumSignalToNoiseDB {
            reasons.append(String(
                format: L("after SNR %.1f dB 低於 %.1f dB", "After SNR %.1f dB is below %.1f dB"),
                afterReanalysis.quality.signalToNoiseDB,
                thresholds.minimumSignalToNoiseDB
            ))
        }
        if afterReanalysis.quality.capturePeakDBFS > thresholds.maximumCapturePeakDBFS {
            reasons.append(String(
                format: L("after peak %.2f dBFS 高於 %.2f dBFS", "After peak %.2f dBFS exceeds %.2f dBFS"),
                afterReanalysis.quality.capturePeakDBFS,
                thresholds.maximumCapturePeakDBFS
            ))
        }
        if beforeRMS > 1, beforeRMS - afterRMS < requiredImprovement {
            reasons.append(String(
                format: L("可修正點 target RMS 只改善 %.2f dB，至少需要 %.2f dB", "Actionable target RMS improved by only %.2f dB; at least %.2f dB is required"),
                beforeRMS - afterRMS,
                requiredImprovement
            ))
        } else if beforeRMS <= 1,
                  afterRMS > beforeRMS + thresholds.lowErrorWorseningAllowanceDB {
            reasons.append(String(
                format: L("原 response 已接近 target，after RMS 反而惡化 %.2f dB", "Original response was already close to target, and after RMS worsened by %.2f dB"),
                afterRMS - beforeRMS
            ))
        }
        if afterP95 > beforeP95 + thresholds.lowErrorWorseningAllowanceDB {
            reasons.append(String(
                format: L("可修正點 target P95 由 %.2f 增至 %.2f dB", "Actionable target P95 increased from %.2f to %.2f dB"),
                beforeP95,
                afterP95
            ))
        }
        if predictionRMS > thresholds.maximumPredictionAgreementRMSDB {
            reasons.append(String(
                format: L("shape prediction RMS residual %.2f dB 超過 %.2f dB", "Shape prediction RMS residual %.2f dB exceeds %.2f dB"),
                predictionRMS,
                thresholds.maximumPredictionAgreementRMSDB
            ))
        }
        if predictionP95 > thresholds.maximumPredictionAgreementP95DB {
            reasons.append(String(
                format: L("shape prediction P95 residual %.2f dB 超過 %.2f dB", "Shape prediction P95 residual %.2f dB exceeds %.2f dB"),
                predictionP95,
                thresholds.maximumPredictionAgreementP95DB
            ))
        }
        if levelShiftError > thresholds.maximumLevelShiftErrorDB {
            reasons.append(String(
                format: L("broadband level shift 與 FIR＋trim 預期相差 %.2f dB", "Broadband level shift differs from expected FIR + trim by %.2f dB"),
                levelShiftError
            ))
        }
        return .init(
            filterID: filter.id,
            sourceSessionID: sourceSession.id,
            afterSessionID: afterSession.id,
            evaluatedFrequencyPointCount: indices.count,
            actionableFrequencyPointCount: actionableIndices.count,
            beforeAlignmentOffsetDB: beforeOffset,
            afterAlignmentOffsetDB: afterOffset,
            beforeTargetErrorRMSDB: beforeRMS,
            afterTargetErrorRMSDB: afterRMS,
            beforeTargetErrorP95DB: beforeP95,
            afterTargetErrorP95DB: afterP95,
            targetErrorImprovementDB: beforeRMS - afterRMS,
            predictionAgreementRMSDB: predictionRMS,
            predictionAgreementP95DB: predictionP95,
            observedBroadbandLevelShiftDB: levelShift,
            expectedBroadbandLevelShiftDB: expectedLevelShift,
            levelShiftErrorDB: levelShiftError,
            afterSignalToNoiseDB: afterReanalysis.quality.signalToNoiseDB,
            afterCapturePeakDBFS: afterReanalysis.quality.capturePeakDBFS,
            passed: reasons.isEmpty,
            failureReasons: reasons
        )
    }

    private static func sameAcousticConditions(
        _ source: MeasurementProvenance,
        _ after: MeasurementProvenance
    ) -> Bool {
        source.physicalSpeakerID == after.physicalSpeakerID
            && source.endpointBinding == after.endpointBinding
            && source.measurementPositionID == after.measurementPositionID
            && abs(source.sampleRate - after.sampleRate) < 0.5
            && source.microphoneInputDeviceUID == after.microphoneInputDeviceUID
            && source.microphoneCalibrationAssetID == after.microphoneCalibrationAssetID
            && source.microphoneOrientation == after.microphoneOrientation
            && approximatelyEqual(source.sweepDurationSeconds, after.sweepDurationSeconds)
            && approximatelyEqual(source.sweepStartFrequencyHz, after.sweepStartFrequencyHz)
            && approximatelyEqual(source.sweepEndFrequencyHz, after.sweepEndFrequencyHz)
            && compatibleAfterSweepLevel(source, after)
            && source.preRollFrames == after.preRollFrames
            && source.tailFrames == after.tailFrames
            && source.analyzerVersion == after.analyzerVersion
            && source.acousticReferenceEndpoint == after.acousticReferenceEndpoint
            && source.acousticPilotLevelDBFS == after.acousticPilotLevelDBFS
            && source.measurementConditionSignature == after.measurementConditionSignature
            && source.analysisSweepStartFrame == after.analysisSweepStartFrame
            && source.analysisSweepFrameCount == after.analysisSweepFrameCount
            && source.clockSyncPilotFrameCount == after.clockSyncPilotFrameCount
            && source.clockSyncLeadingPilotStartFrame
                == after.clockSyncLeadingPilotStartFrame
            && source.clockSyncTrailingPilotStartFrame
                == after.clockSyncTrailingPilotStartFrame
    }

    private static func compatibleAfterSweepLevel(
        _ source: MeasurementProvenance,
        _ after: MeasurementProvenance
    ) -> Bool {
        if approximatelyEqual(source.sweepLevelDBFS, after.sweepLevelDBFS) {
            return true
        }
        guard let sourceLevel = source.sweepLevelDBFS,
              let afterLevel = after.sweepLevelDBFS,
              let appliedTrim = after.appliedFIRInputTrimDB,
              sourceLevel.isFinite, afterLevel.isFinite, appliedTrim.isFinite,
              appliedTrim < -0.05,
              (source.sweepEndFrequencyHz ?? 20_000) > 500 else {
            return false
        }
        let maxCompensated = min(maximumCompensatedSweepLevelDBFS, sourceLevel - appliedTrim)
        return afterLevel > sourceLevel && afterLevel <= maxCompensated + 1.0e-6
    }

    private static func approximatelyEqual(_ lhs: Double?, _ rhs: Double?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.isFinite && rhs.isFinite && abs(lhs - rhs) <= 1.0e-6
    }

    private static func approximatelyEqual(_ lhs: Double, _ rhs: Double) -> Bool {
        lhs.isFinite && rhs.isFinite && abs(lhs - rhs) <= 1.0e-4
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) * 0.5
            : sorted[middle]
    }

    private static func rms(_ values: [Double]) -> Double {
        sqrt(values.reduce(0) { $0 + $1 * $1 } / Double(max(1, values.count)))
    }

    private static func percentile95(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * 0.95)) - 1))]
    }
}
