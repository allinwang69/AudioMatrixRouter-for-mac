import Foundation

public struct RawESSReanalysisReport: Equatable, Sendable {
    public var sessionID: MeasurementSessionID
    public var reanalyzedAt: Date
    public var excitationSampleCount: Int
    public var captureSampleCount: Int
    public var impulseSampleCount: Int
    public var captureSampleRate: Double
    public var impulseSampleRate: Double
    public var arrivalMilliseconds: Double
    public var impulsePositive: Bool
    public var timingConfidence: Double
    public var quality: SweepMeasurementQuality
    public var frequencyResponse: [CalibrationFrequencyPoint]
    public var impulseRMSResidual: Double
    public var impulseMaximumResidual: Double
    public var checksumValidatedAssetCount: Int
    public var clockDriftEstimate: ESSClockDriftEstimate?
    public var pilotClockDriftEstimate: ESSPilotClockDriftEstimate?
    public var clockDriftCorrection: ESSClockDriftCorrectionReport?
    public var clockDriftCorrectionError: String?
    public var passed: Bool
    public var unnormalizedFrequencyResponse: [CalibrationFrequencyPoint] = []
    /// Sweep arrival after removing the per-take Core Audio / aggregate-device
    /// transport offset measured by the leading sync pilot. This keeps the
    /// repeatability gate sensitive to pilot-to-sweep alignment while avoiding
    /// false failures when HAL chooses a different fixed latency on restart.
    public var transportNormalizedArrivalMilliseconds: Double? = nil

    public var spatialMagnitudeResponse: [CalibrationFrequencyPoint] {
        if let correction = clockDriftCorrection, correction.passed {
            return correction.unnormalizedFrequencyResponse
        }
        return unnormalizedFrequencyResponse
    }

    /// Timing/phase requires either reliable near-zero pilot drift or a derived
    /// capture whose pilot residual passed. Magnitude/raw null stay independent.
    public var timingPhaseEligible: Bool {
        if let clockDriftCorrection { return clockDriftCorrection.passed }
        if let pilotClockDriftEstimate {
            return pilotClockDriftEstimate.reliable
                && abs(pilotClockDriftEstimate.estimatedPartsPerMillion) <= 5
        }
        guard let clockDriftEstimate else { return false }
        return clockDriftEstimate.reliable
            && abs(clockDriftEstimate.estimatedPartsPerMillion) <= 5
    }

    public var repeatabilityArrivalMilliseconds: Double {
        if let transportNormalizedArrivalMilliseconds,
           transportNormalizedArrivalMilliseconds.isFinite {
            return transportNormalizedArrivalMilliseconds
        }
        guard let clockDriftCorrection, clockDriftCorrection.passed else {
            return arrivalMilliseconds
        }
        return clockDriftCorrection.correctedArrivalMilliseconds
    }

    public var repeatabilityImpulsePositive: Bool {
        guard let clockDriftCorrection, clockDriftCorrection.passed else {
            return impulsePositive
        }
        return clockDriftCorrection.correctedImpulsePositive
    }

    public var repeatabilityFrequencyResponse: [CalibrationFrequencyPoint] {
        guard let clockDriftCorrection, clockDriftCorrection.passed else {
            return frequencyResponse
        }
        return clockDriftCorrection.correctedFrequencyResponse
    }
}

public enum RawESSSessionReanalyzer {
    public static func reanalyze(
        session: MeasurementProvenance,
        assets: [CalibrationAsset],
        assetsDirectoryURL: URL,
        microphoneCalibration: [CalibrationFrequencyPoint],
        lowFrequencyRole: Bool
    ) throws -> RawESSReanalysisReport {
        guard (session.analyzerVersion == RawESSAnalyzerVersion.externalReferencePilot)
                == (session.acousticReferenceEndpoint != nil) else {
            throw error(L(
                "外部參考協定與 endpoint receipt 不一致；不能以舊單聲道 pilot 猜測。",
                "External reference protocol and endpoint receipt do not match; cannot fall back to legacy single-channel pilot heuristics."
            ))
        }
        guard session.microphoneCalibrationAssetID != nil,
              microphoneCalibration.count >= 2,
              let preRollFrames = session.preRollFrames,
              preRollFrames >= 0 else {
            throw error(L(
                "Session 缺少原始 UMIK calibration 或 pre-roll provenance。",
                "Session is missing original UMIK calibration or pre-roll provenance."
            ))
        }
        let requestedIDs = Set(session.rawAssetIDs)
        var seenAssetIDs = Set<UUID>()
        let sessionAssets = assets.filter {
            requestedIDs.contains($0.id) && seenAssetIDs.insert($0.id).inserted
        }
        guard requestedIDs.count == 3, sessionAssets.count == 3 else {
            throw error(L(
                "Session 必須恰好具有三個 raw assets。",
                "Session must have exactly three raw assets."
            ))
        }
        let excitation = try load(
            kind: .rawSweepExcitation,
            assets: sessionAssets,
            directoryURL: assetsDirectoryURL
        )
        let capture = try load(
            kind: .rawMicrophoneCapture,
            assets: sessionAssets,
            directoryURL: assetsDirectoryURL
        )
        let storedImpulse = try load(
            kind: .rawImpulseResponse,
            assets: sessionAssets,
            directoryURL: assetsDirectoryURL
        )
        guard approximatelyEqual(excitation.sampleRate, session.sampleRate),
              approximatelyEqual(capture.sampleRate, session.sampleRate) else {
            throw error(L(
                "Excitation／capture sample rate 與 session provenance 不符。",
                "Excitation or capture sample rate does not match session provenance."
            ))
        }
        guard preRollFrames < capture.samples.count else {
            throw error(L(
                "pre-roll frames 超過 capture 長度。",
                "Pre-roll frames exceed capture length."
            ))
        }
        let analysis: (
            sweep: [Float],
            preRollFrames: Int,
            synchronizedProgram: ESSClockSynchronizedProgram?
        ) = try analysisInput(
            session: session,
            storedExcitation: excitation.samples,
            preRollFrames: preRollFrames
        )
        let result = try SweepMeasurementAnalyzer.analyze(
            excitation: analysis.sweep,
            capture: capture.samples,
            preRollFrames: analysis.preRollFrames,
            sampleRate: session.sampleRate,
            lowFrequencyRole: lowFrequencyRole,
            analysisFrequencyRange: analysisFrequencyRange(for: session),
            microphoneCalibration: microphoneCalibration,
            qualityPreRollFrames: preRollFrames,
            qualitySignalStartFrames: analysis.preRollFrames
        )
        guard approximatelyEqual(storedImpulse.sampleRate, result.rawImpulseSampleRate),
              storedImpulse.samples.count == result.rawImpulseResponse.count else {
            throw error(L(
                "保存的 raw impulse rate／sample count 與重新分析結果不符。",
                "Stored raw impulse sample rate or sample count does not match reanalysis output."
            ))
        }
        var sumSquares = 0.0
        var maximum = 0.0
        for (stored, current) in zip(storedImpulse.samples, result.rawImpulseResponse) {
            let residual = abs(Double(stored) - Double(current))
            sumSquares += residual * residual
            maximum = max(maximum, residual)
        }
        let rms = sqrt(sumSquares / Double(max(1, storedImpulse.samples.count)))
        let passed = rms <= 1.0e-6 && maximum <= 1.0e-5
        let clockDriftEstimate = try? ESSClockDriftEstimator.estimate(
            excitation: analysis.sweep,
            capture: capture.samples,
            preRollFrames: analysis.preRollFrames,
            sampleRate: session.sampleRate,
            approximateArrivalMilliseconds: result.arrivalMilliseconds
        )
        let pilotClockDriftEstimate: ESSPilotClockDriftEstimate?
        if let synchronizedProgram = analysis.synchronizedProgram, session.acousticReferenceEndpoint != nil {
            pilotClockDriftEstimate = try? ESSClockSyncPilot.estimateFixedReference(
                program: synchronizedProgram, capture: capture.samples, preRollFrames: preRollFrames)
        } else if let synchronizedProgram = analysis.synchronizedProgram {
            pilotClockDriftEstimate = try? ESSClockSyncPilot.estimate(
                program: synchronizedProgram,
                capture: capture.samples,
                preRollFrames: preRollFrames,
                approximateArrivalMilliseconds: result.arrivalMilliseconds
            )
        } else {
            pilotClockDriftEstimate = nil
        }
        let clockDriftCorrection: ESSClockDriftCorrectionReport?
        let clockDriftCorrectionError: String?
        do {
            clockDriftCorrection = try correctionReport(
                pilotEstimate: pilotClockDriftEstimate,
                synchronizedProgram: analysis.synchronizedProgram,
                rawCapture: capture.samples,
                analysisSweep: analysis.sweep,
                analysisPreRollFrames: analysis.preRollFrames,
                qualityPreRollFrames: preRollFrames,
                sampleRate: session.sampleRate,
                lowFrequencyRole: lowFrequencyRole,
                analysisFrequencyRange: analysisFrequencyRange(for: session),
                microphoneCalibration: microphoneCalibration,
                fixedReference: session.acousticReferenceEndpoint != nil
            )
            clockDriftCorrectionError = nil
        } catch {
            clockDriftCorrection = nil
            clockDriftCorrectionError = error.localizedDescription
        }
        let effectiveArrivalMilliseconds = clockDriftCorrection?.passed == true
            ? clockDriftCorrection!.correctedArrivalMilliseconds
            : result.arrivalMilliseconds
        let transportNormalizedArrivalMilliseconds: Double?
        if let pilot = pilotClockDriftEstimate,
           let program = analysis.synchronizedProgram,
           pilot.reliable,
           (abs(pilot.estimatedPartsPerMillion) <= 5 || clockDriftCorrection?.passed == true) {
            let expectedLeadingFrame = Double(
                preRollFrames + program.leadingPilotRange.lowerBound
            )
            let transportDelayMilliseconds = (
                pilot.leadingPilotPositionFrames - expectedLeadingFrame
            ) * 1_000 / session.sampleRate
            transportNormalizedArrivalMilliseconds = effectiveArrivalMilliseconds
                - transportDelayMilliseconds
        } else {
            transportNormalizedArrivalMilliseconds = nil
        }
        return .init(
            sessionID: session.id,
            reanalyzedAt: Date(),
            excitationSampleCount: excitation.samples.count,
            captureSampleCount: capture.samples.count,
            impulseSampleCount: storedImpulse.samples.count,
            captureSampleRate: capture.sampleRate,
            impulseSampleRate: storedImpulse.sampleRate,
            arrivalMilliseconds: result.arrivalMilliseconds,
            impulsePositive: result.impulsePositive,
            timingConfidence: result.timingConfidence,
            quality: result.quality,
            frequencyResponse: result.frequencyResponse,
            impulseRMSResidual: rms,
            impulseMaximumResidual: maximum,
            checksumValidatedAssetCount: 3,
            clockDriftEstimate: clockDriftEstimate,
            pilotClockDriftEstimate: pilotClockDriftEstimate,
            clockDriftCorrection: clockDriftCorrection,
            clockDriftCorrectionError: clockDriftCorrectionError,
            passed: passed,
            unnormalizedFrequencyResponse: result.unnormalizedFrequencyResponse,
            transportNormalizedArrivalMilliseconds: transportNormalizedArrivalMilliseconds
        )
    }

    private static func analysisFrequencyRange(
        for session: MeasurementProvenance
    ) -> ClosedRange<Double>? {
        guard let start = session.sweepStartFrequencyHz,
              let end = session.sweepEndFrequencyHz,
              start.isFinite,
              end.isFinite,
              end > start else { return nil }
        return start...end
    }

    private static func correctionReport(
        pilotEstimate: ESSPilotClockDriftEstimate?,
        synchronizedProgram: ESSClockSynchronizedProgram?,
        rawCapture: [Float],
        analysisSweep: [Float],
        analysisPreRollFrames: Int,
        qualityPreRollFrames: Int,
        sampleRate: Double,
        lowFrequencyRole: Bool,
        analysisFrequencyRange: ClosedRange<Double>?,
        microphoneCalibration: [CalibrationFrequencyPoint],
        fixedReference: Bool = false
    ) throws -> ESSClockDriftCorrectionReport? {
        guard let pilotEstimate, let synchronizedProgram,
              pilotEstimate.reliable,
              abs(pilotEstimate.estimatedPartsPerMillion) > 5 else { return nil }
        let correctedCapture = try ESSClockDriftCorrector.correctedCapture(
            rawCapture,
            anchorFrame: pilotEstimate.leadingPilotPositionFrames,
            partsPerMillion: pilotEstimate.estimatedPartsPerMillion,
            reliable: pilotEstimate.reliable
        )
        let correctedAnalysis = try SweepMeasurementAnalyzer.analyze(
            excitation: analysisSweep,
            capture: correctedCapture,
            preRollFrames: analysisPreRollFrames,
            sampleRate: sampleRate,
            lowFrequencyRole: lowFrequencyRole,
            analysisFrequencyRange: analysisFrequencyRange,
            microphoneCalibration: microphoneCalibration,
            qualityPreRollFrames: qualityPreRollFrames,
            qualitySignalStartFrames: analysisPreRollFrames
        )
        let residual = try fixedReference ? ESSClockSyncPilot.estimateFixedReference(
            program: synchronizedProgram, capture: correctedCapture, preRollFrames: qualityPreRollFrames
        ) : ESSClockSyncPilot.estimate(
            program: synchronizedProgram,
            capture: correctedCapture,
            preRollFrames: qualityPreRollFrames,
            approximateArrivalMilliseconds: correctedAnalysis.arrivalMilliseconds
        )
        let passed = residual.reliable
            && abs(residual.estimatedPartsPerMillion) <= 5
            && abs(residual.estimatedPartsPerMillion)
                < abs(pilotEstimate.estimatedPartsPerMillion)
            && correctedAnalysis.timingConfidence >= 0.20
        return .init(
            originalPartsPerMillion: pilotEstimate.estimatedPartsPerMillion,
            residualPartsPerMillion: residual.estimatedPartsPerMillion,
            residualReliable: residual.reliable,
            correctedArrivalMilliseconds: correctedAnalysis.arrivalMilliseconds,
            correctedTimingConfidence: correctedAnalysis.timingConfidence,
            correctedImpulsePositive: correctedAnalysis.impulsePositive,
            correctedFrequencyResponse: correctedAnalysis.frequencyResponse,
            passed: passed,
            unnormalizedFrequencyResponse: correctedAnalysis.unnormalizedFrequencyResponse
        )
    }

    private static func analysisInput(
        session: MeasurementProvenance,
        storedExcitation: [Float],
        preRollFrames: Int
    ) throws -> (
        sweep: [Float],
        preRollFrames: Int,
        synchronizedProgram: ESSClockSynchronizedProgram?
    ) {
        guard let sweepStart = session.analysisSweepStartFrame,
              let sweepCount = session.analysisSweepFrameCount,
              let pilotCount = session.clockSyncPilotFrameCount,
              let leadingStart = session.clockSyncLeadingPilotStartFrame,
              let trailingStart = session.clockSyncTrailingPilotStartFrame else {
            return (storedExcitation, preRollFrames, nil)
        }
        let sweepRange = sweepStart..<(sweepStart + sweepCount)
        let leadingRange = leadingStart..<(leadingStart + pilotCount)
        let trailingRange = trailingStart..<(trailingStart + pilotCount)
        guard sweepStart >= 0, sweepCount >= 4_096, pilotCount >= 256,
              leadingStart >= 0, trailingStart >= 0,
              sweepRange.upperBound <= storedExcitation.count,
              leadingRange.upperBound <= storedExcitation.count,
              trailingRange.upperBound <= storedExcitation.count,
              leadingRange.upperBound <= sweepRange.lowerBound,
              sweepRange.upperBound <= trailingRange.lowerBound else {
            throw error(L(
                "Clock-sync ESS provenance ranges 無效。",
                "Invalid clock-sync ESS provenance ranges."
            ))
        }
        let program = ESSClockSynchronizedProgram(
            samples: storedExcitation,
            sweepRange: sweepRange,
            leadingPilotRange: leadingRange,
            trailingPilotRange: trailingRange,
            pilot: Array(storedExcitation[leadingRange]),
            sampleRate: session.sampleRate
        )
        return (
            Array(storedExcitation[sweepRange]),
            preRollFrames + sweepStart,
            program
        )
    }

    private static func load(
        kind: CalibrationAssetKind,
        assets: [CalibrationAsset],
        directoryURL: URL
    ) throws -> RawMeasurementAsset {
        let matches = assets.filter { $0.kind == kind }
        guard matches.count == 1, let metadata = matches.first else {
            throw error(L(
                "\(kind.title) 必須恰好一份。",
                "Exactly one \(kind.title) asset is required."
            ))
        }
        let url = directoryURL.appendingPathComponent(metadata.storedFilename)
        let raw = try RawMeasurementAssetCodec.read(from: url)
        guard raw.kind == kind else {
            throw error(L(
                "\(metadata.displayName) kind 不符。",
                "\(metadata.displayName) asset kind mismatch."
            ))
        }
        guard let expectedChecksum = checksum(from: metadata.notes),
              expectedChecksum == raw.checksum else {
            throw error(L(
                "\(metadata.displayName) SHA-256 驗證失敗。",
                "\(metadata.displayName) SHA-256 verification failed."
            ))
        }
        return raw
    }

    private static func checksum(from notes: String) -> String? {
        guard let range = notes.range(of: "SHA-256 ") else { return nil }
        let suffix = notes[range.upperBound...]
        let checksum = suffix.prefix { $0.isHexDigit }.lowercased()
        return checksum.count == 64 ? checksum : nil
    }

    private static func approximatelyEqual(_ lhs: Double, _ rhs: Double) -> Bool {
        lhs.isFinite && rhs.isFinite && abs(lhs - rhs) <= 0.01
    }

    private static func error(_ message: String) -> NSError {
        NSError(
            domain: "AudioMatrixRouter.RawESSReanalysis",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
