import Accelerate
import Foundation

public struct DRCTargetCurvePoint: Codable, Equatable, Sendable {
    public var frequencyHz: Double
    public var gainDB: Double

    public init(frequencyHz: Double, gainDB: Double) {
        self.frequencyHz = frequencyHz
        self.gainDB = gainDB
    }
}

public struct DRCTargetCurve: Codable, Equatable, Sendable {
    public var points: [DRCTargetCurvePoint]

    public init(points: [DRCTargetCurvePoint]) {
        self.points = points
    }

    public static let flat = DRCTargetCurve(points: [
        .init(frequencyHz: 10, gainDB: 0),
        .init(frequencyHz: 24_000, gainDB: 0)
    ])

    public static let gentleHouse = DRCTargetCurve(points: [
        .init(frequencyHz: 20, gainDB: 3),
        .init(frequencyHz: 80, gainDB: 2),
        .init(frequencyHz: 1_000, gainDB: 0),
        .init(frequencyHz: 10_000, gainDB: -1),
        .init(frequencyHz: 20_000, gainDB: -2)
    ])

    public func gainDB(at frequencyHz: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if frequencyHz <= first.frequencyHz { return first.gainDB }
        if frequencyHz >= last.frequencyHz { return last.gainDB }
        guard let upper = points.firstIndex(where: { $0.frequencyHz >= frequencyHz }),
              upper > 0 else { return 0 }
        let lowerPoint = points[upper - 1]
        let upperPoint = points[upper]
        let denominator = log(upperPoint.frequencyHz / lowerPoint.frequencyHz)
        guard denominator > 0 else { return lowerPoint.gainDB }
        let ratio = log(frequencyHz / lowerPoint.frequencyHz) / denominator
        return lowerPoint.gainDB + (upperPoint.gainDB - lowerPoint.gainDB) * ratio
    }
}

public struct MinimumPhaseDRCConfiguration: Codable, Equatable, Sendable {
    public var sampleRate: Double
    public var tapCount: Int
    public var lowerCorrectionFrequencyHz: Double
    public var upperCorrectionFrequencyHz: Double
    public var maximumBoostDB: Double
    public var maximumCutDB: Double
    public var deepNullDepthDB: Double
    public var transitionWidthOctaves: Double
    public var headroomSafetyDB: Double
    public var targetCurve: DRCTargetCurve
    /// Nil preserves legacy designs and their fingerprints. This penalizes
    /// correction magnitude, not measured phase, in the dB-domain objective.
    public var regularization: DRCMagnitudeRegularization? = nil
    public var tonalTargetOwnership: DRCTonalTargetOwnership? = nil

    public init(
        sampleRate: Double,
        tapCount: Int = 4_096,
        lowerCorrectionFrequencyHz: Double = 20,
        upperCorrectionFrequencyHz: Double = 20_000,
        maximumBoostDB: Double = 4,
        maximumCutDB: Double = 10,
        deepNullDepthDB: Double = 8,
        transitionWidthOctaves: Double = 1.0 / 6.0,
        headroomSafetyDB: Double = 1,
        targetCurve: DRCTargetCurve = .gentleHouse
    ) {
        self.sampleRate = sampleRate
        self.tapCount = tapCount
        self.lowerCorrectionFrequencyHz = lowerCorrectionFrequencyHz
        self.upperCorrectionFrequencyHz = upperCorrectionFrequencyHz
        self.maximumBoostDB = maximumBoostDB
        self.maximumCutDB = maximumCutDB
        self.deepNullDepthDB = deepNullDepthDB
        self.transitionWidthOctaves = transitionWidthOctaves
        self.headroomSafetyDB = headroomSafetyDB
        self.targetCurve = targetCurve
    }
}

public struct DRCMagnitudeRegularization: Codable, Equatable, Sendable {
    public var lowFrequencyStrength: Double
    public var highFrequencyStrength: Double
    public var transitionStartHz: Double
    public var transitionEndHz: Double
    /// Optional log-frequency control points for a segmented correction-strength
    /// curve. Nil preserves the original two-zone behavior and old assets.
    public var strengthPoints: [DRCMagnitudeStrengthPoint]? = nil

    public init(lowFrequencyStrength: Double = 1, highFrequencyStrength: Double = 0.25,
                transitionStartHz: Double = 200, transitionEndHz: Double = 2_000) {
        self.lowFrequencyStrength = lowFrequencyStrength
        self.highFrequencyStrength = highFrequencyStrength
        self.transitionStartHz = transitionStartHz
        self.transitionEndHz = transitionEndHz
    }

    public var isValid: Bool {
        let pointsValid = strengthPoints.map { points in
            points.count >= 2
                && points.allSatisfy { $0.frequencyHz.isFinite && $0.frequencyHz > 0
                    && $0.strength.isFinite && (0...1).contains($0.strength) }
                && zip(points, points.dropFirst()).allSatisfy { $0.frequencyHz < $1.frequencyHz }
        } ?? true
        return lowFrequencyStrength.isFinite && highFrequencyStrength.isFinite
            && (0...1).contains(lowFrequencyStrength)
            && (0...1).contains(highFrequencyStrength)
            && transitionStartHz.isFinite && transitionEndHz.isFinite
            && transitionStartHz > 0 && transitionEndHz > transitionStartHz
            && pointsValid
    }

    /// Minimizes (c - error)^2 + lambda*c^2, with strength = 1/(1+lambda).
    /// Zero strength is the limiting case: no correction.
    public func strength(at frequencyHz: Double) -> Double {
        if let points = strengthPoints, let first = points.first, let last = points.last {
            if frequencyHz <= first.frequencyHz { return first.strength }
            if frequencyHz >= last.frequencyHz { return last.strength }
            if let upper = points.firstIndex(where: { $0.frequencyHz >= frequencyHz }), upper > 0 {
                let lower = points[upper - 1]
                let higher = points[upper]
                let t = log(frequencyHz / lower.frequencyHz)
                    / log(higher.frequencyHz / lower.frequencyHz)
                return lower.strength + t * (higher.strength - lower.strength)
            }
        }
        let t = min(1, max(0, log2(frequencyHz / transitionStartHz)
                          / log2(transitionEndHz / transitionStartHz)))
        return lowFrequencyStrength + t * (highFrequencyStrength - lowFrequencyStrength)
    }
}

public struct DRCMagnitudeStrengthPoint: Codable, Equatable, Sendable {
    public var frequencyHz: Double
    public var strength: Double

    public init(frequencyHz: Double, strength: Double) {
        self.frequencyHz = frequencyHz
        self.strength = strength
    }
}

public struct MinimumPhaseDRCResult: Equatable, Sendable {
    public var coefficients: [Float]
    public var sampleRate: Double
    public var targetResponse: [CalibrationFrequencyPoint]
    public var requestedCorrectionResponse: [CalibrationFrequencyPoint]
    public var predictedResponse: [CalibrationFrequencyPoint]
    public var maximumDesignedBoostDB: Double
    public var maximumRealizedBoostDB: Double
    public var maximumDesignedCutDB: Double
    public var requiredInputTrimDB: Double
    public var deepNullSuppressedPointCount: Int
    public var maximumPredictionErrorDB: Double
    public var rmsPredictionErrorDB: Double
    public var maximumPredictionErrorFrequencyHz: Double = .nan
    public var nullClassification: DRCNullClassificationReport
    /// Deterministic binding to the exact ordered response and settings used
    /// by the offline solve. Asset admission recomputes both before writing.
    public var sourceResponseChecksum: String
    public var configurationChecksum: String
}

public enum MinimumPhaseDRCSolver {
    public static func design(
        measuredResponse: [CalibrationFrequencyPoint],
        configuration: MinimumPhaseDRCConfiguration,
        spatialStandardDeviationsDB: [Double]? = nil
    ) throws -> MinimumPhaseDRCResult {
        try validate(
            configuration: configuration,
            measuredResponse: measuredResponse,
            spatialStandardDeviationsDB: spatialStandardDeviationsDB
        )
        if let policy = configuration.regularization, !policy.isValid {
            throw solverError(L("修正強度必須介於 0–1，且頻率轉折必須為正值、嚴格遞增。", "Correction strength must be between 0 and 1, and transition frequencies must be positive and strictly increasing."))
        }
        let measured = measuredResponse.sorted { $0.frequencyHz < $1.frequencyHz }
        let nyquist = configuration.sampleRate / 2
        let upperCorrection = min(configuration.upperCorrectionFrequencyHz, nyquist * 0.96)
        let requested = correctionPoints(
            measured: measured,
            configuration: configuration,
            upperCorrection: upperCorrection,
            spatialStandardDeviationsDB: spatialStandardDeviationsDB
        )
        let fftCount = nextPowerOfTwo(max(configuration.tapCount * 2, 2_048))
        var logMagnitude = Array(repeating: 0.0, count: fftCount)
        let half = fftCount / 2
        for bin in 0...half {
            let frequency = Double(bin) * configuration.sampleRate / Double(fftCount)
            let correctionDB = interpolatedCorrection(
                frequencyHz: frequency,
                points: requested.points,
                lowerCorrection: configuration.lowerCorrectionFrequencyHz,
                upperCorrection: upperCorrection
            )
            let value = correctionDB * log(10) / 20
            logMagnitude[bin] = value
            if bin > 0, bin < half { logMagnitude[fftCount - bin] = value }
        }

        let zeros = Array(repeating: 0.0, count: fftCount)
        let forward: vDSP.DiscreteFourierTransform<Double>
        let inverse: vDSP.DiscreteFourierTransform<Double>
        do {
            forward = try vDSP.DiscreteFourierTransform(
                count: fftCount,
                direction: .forward,
                transformType: .complexComplex,
                ofType: Double.self
            )
            inverse = try vDSP.DiscreteFourierTransform(
                count: fftCount,
                direction: .inverse,
                transformType: .complexComplex,
                ofType: Double.self
            )
        } catch {
            throw solverError(L("Accelerate 無法建立 minimum-phase FFT：\(error.localizedDescription)", "Accelerate failed to create the minimum-phase FFT: \(error.localizedDescription)"))
        }
        let cepstrumTransform = inverse.transform(real: logMagnitude, imaginary: zeros)
        let inverseScale = 1 / Double(fftCount)
        var minimumCepstrum = Array(repeating: 0.0, count: fftCount)
        minimumCepstrum[0] = cepstrumTransform.real[0] * inverseScale
        if half > 1 {
            for index in 1..<half {
                minimumCepstrum[index] = 2 * cepstrumTransform.real[index] * inverseScale
            }
        }
        minimumCepstrum[half] = cepstrumTransform.real[half] * inverseScale
        let complexLogSpectrum = forward.transform(real: minimumCepstrum, imaginary: zeros)
        var spectrumReal = Array(repeating: 0.0, count: fftCount)
        var spectrumImaginary = Array(repeating: 0.0, count: fftCount)
        for index in 0..<fftCount {
            let magnitude = exp(complexLogSpectrum.real[index])
            spectrumReal[index] = magnitude * cos(complexLogSpectrum.imaginary[index])
            spectrumImaginary[index] = magnitude * sin(complexLogSpectrum.imaginary[index])
        }
        let impulseTransform = inverse.transform(real: spectrumReal, imaginary: spectrumImaginary)
        var coefficients = (0..<configuration.tapCount).map {
            impulseTransform.real[$0] * inverseScale
        }
        applyTailTaper(&coefficients)
        guard coefficients.allSatisfy(\.isFinite) else {
            throw solverError(L("Minimum-phase solver 產生 NaN／Infinity coefficient。", "Minimum-phase solver produced NaN or Infinity coefficients."))
        }
        let floatCoefficients = coefficients.map(Float.init)
        let prediction = try predictedResponse(
            measured: measured,
            requested: requested.points,
            coefficients: coefficients,
            sampleRate: configuration.sampleRate
        )
        let maximumBoost = requested.points.map { $0.magnitudeDB }.max() ?? 0
        let maximumCut = -(requested.points.map { $0.magnitudeDB }.min() ?? 0)
        let requiredTrim = requiredInputTrimDB(
            maximumDesignedBoostDB: maximumBoost,
            maximumRealizedBoostDB: prediction.maximumRealizedBoost,
            headroomSafetyDB: configuration.headroomSafetyDB
        )
        return .init(
            coefficients: floatCoefficients,
            sampleRate: configuration.sampleRate,
            targetResponse: measured.map {
                .init(
                    frequencyHz: $0.frequencyHz,
                    magnitudeDB: configuration.targetCurve.gainDB(at: $0.frequencyHz),
                    phaseDegrees: 0
                )
            },
            requestedCorrectionResponse: requested.points,
            predictedResponse: prediction.response,
            maximumDesignedBoostDB: maximumBoost,
            maximumRealizedBoostDB: prediction.maximumRealizedBoost,
            maximumDesignedCutDB: max(0, maximumCut),
            requiredInputTrimDB: requiredTrim,
            deepNullSuppressedPointCount: requested.suppressedCount,
            maximumPredictionErrorDB: prediction.maximumError,
            rmsPredictionErrorDB: prediction.rmsError,
            maximumPredictionErrorFrequencyHz: prediction.maximumErrorFrequencyHz,
            nullClassification: requested.nullClassification,
            sourceResponseChecksum: fingerprint(measuredResponse: measured),
            configurationChecksum: fingerprint(configuration: configuration)
        )
    }

    static func fingerprint(measuredResponse: [CalibrationFrequencyPoint]) -> String {
        var data = Data("AMR-DRC-RESPONSE-1".utf8)
        append(UInt64(measuredResponse.count), to: &data)
        for point in measuredResponse {
            append(point.frequencyHz.bitPattern, to: &data)
            append(point.magnitudeDB.bitPattern, to: &data)
            append(point.phaseDegrees.bitPattern, to: &data)
        }
        return FIRCoefficientAssetCodec.sha256Hex(data)
    }

    public static func requiredInputTrimDB(
        maximumDesignedBoostDB: Double,
        maximumRealizedBoostDB: Double,
        headroomSafetyDB: Double
    ) -> Double {
        let coveredBoost = max(maximumDesignedBoostDB, maximumRealizedBoostDB)
        return coveredBoost > 0.05 ? -(coveredBoost + headroomSafetyDB) : 0
    }

    static func fingerprint(configuration: MinimumPhaseDRCConfiguration) -> String {
        var data = Data("AMR-DRC-CONFIG-1".utf8)
        append(configuration.sampleRate.bitPattern, to: &data)
        append(UInt64(configuration.tapCount), to: &data)
        append(configuration.lowerCorrectionFrequencyHz.bitPattern, to: &data)
        append(configuration.upperCorrectionFrequencyHz.bitPattern, to: &data)
        append(configuration.maximumBoostDB.bitPattern, to: &data)
        append(configuration.maximumCutDB.bitPattern, to: &data)
        append(configuration.deepNullDepthDB.bitPattern, to: &data)
        append(configuration.transitionWidthOctaves.bitPattern, to: &data)
        append(configuration.headroomSafetyDB.bitPattern, to: &data)
        append(UInt64(configuration.targetCurve.points.count), to: &data)
        for point in configuration.targetCurve.points {
            append(point.frequencyHz.bitPattern, to: &data)
            append(point.gainDB.bitPattern, to: &data)
        }
        if let policy = configuration.regularization {
            data.append(contentsOf: "REGULARIZATION-1".utf8)
            append(policy.lowFrequencyStrength.bitPattern, to: &data)
            append(policy.highFrequencyStrength.bitPattern, to: &data)
            append(policy.transitionStartHz.bitPattern, to: &data)
            append(policy.transitionEndHz.bitPattern, to: &data)
            if let points = policy.strengthPoints {
                data.append(contentsOf: "STRENGTH-POINTS-1".utf8)
                append(UInt64(points.count), to: &data)
                for point in points {
                    append(point.frequencyHz.bitPattern, to: &data)
                    append(point.strength.bitPattern, to: &data)
                }
            }
        }
        if let ownership = configuration.tonalTargetOwnership {
            data.append(contentsOf: "TONAL-OWNER-1:\(ownership.rawValue)".utf8)
        }
        return FIRCoefficientAssetCodec.sha256Hex(data)
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private static func validate(
        configuration: MinimumPhaseDRCConfiguration,
        measuredResponse: [CalibrationFrequencyPoint],
        spatialStandardDeviationsDB: [Double]?
    ) throws {
        guard configuration.sampleRate.isFinite,
              (8_000...384_000).contains(configuration.sampleRate),
              (256...FIRDesignTapLimits.maximumTapCount).contains(configuration.tapCount),
              configuration.lowerCorrectionFrequencyHz.isFinite,
              configuration.upperCorrectionFrequencyHz.isFinite,
              configuration.lowerCorrectionFrequencyHz >= 10,
              configuration.upperCorrectionFrequencyHz
                > configuration.lowerCorrectionFrequencyHz,
              configuration.maximumBoostDB.isFinite,
              (0...12).contains(configuration.maximumBoostDB),
              configuration.maximumCutDB.isFinite,
              (0...30).contains(configuration.maximumCutDB),
              configuration.deepNullDepthDB.isFinite,
              (3...30).contains(configuration.deepNullDepthDB),
              configuration.transitionWidthOctaves.isFinite,
              (0.05...1).contains(configuration.transitionWidthOctaves),
              configuration.headroomSafetyDB.isFinite,
              (0...6).contains(configuration.headroomSafetyDB) else {
            throw solverError(L("Minimum-phase DRC configuration 無效。", "Minimum-phase DRC configuration is invalid."))
        }
        guard measuredResponse.count >= 16,
              measuredResponse.allSatisfy({
                  $0.frequencyHz.isFinite && $0.frequencyHz > 0
                      && $0.frequencyHz < configuration.sampleRate / 2
                      && $0.magnitudeDB.isFinite
              }),
              zip(measuredResponse, measuredResponse.dropFirst()).allSatisfy({
                  $0.frequencyHz < $1.frequencyHz
              }) else {
            throw solverError(L("Measured response 必須是至少 16 點、有限且嚴格遞增的頻率資料。", "Measured response must contain at least 16 finite frequency points in strictly increasing order."))
        }
        guard configuration.targetCurve.points.count >= 2,
              configuration.targetCurve.points.allSatisfy({
                  $0.frequencyHz.isFinite && $0.frequencyHz > 0 && $0.gainDB.isFinite
              }),
              zip(configuration.targetCurve.points,
                  configuration.targetCurve.points.dropFirst()).allSatisfy({
                  $0.frequencyHz < $1.frequencyHz
              }) else {
            throw solverError(L("Target curve 必須是至少 2 點、有限且嚴格遞增的資料。", "Target curve must contain at least 2 finite points in strictly increasing order."))
        }
        if let spatialStandardDeviationsDB {
            guard spatialStandardDeviationsDB.count == measuredResponse.count,
                  spatialStandardDeviationsDB.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
                throw solverError(L("空間標準差必須與 measured response 對齊，且為有限非負值。", "Spatial standard deviations must align with the measured response and be finite, non-negative values."))
            }
        }
    }

    private static func correctionPoints(
        measured: [CalibrationFrequencyPoint],
        configuration: MinimumPhaseDRCConfiguration,
        upperCorrection: Double,
        spatialStandardDeviationsDB: [Double]?
    ) -> (
        points: [CalibrationFrequencyPoint],
        suppressedCount: Int,
        nullClassification: DRCNullClassificationReport
    ) {
        let nullClassification = DRCNullClassifier.classify(
            response: measured,
            targetCurve: configuration.targetCurve,
            spatialStandardDeviationsDB: spatialStandardDeviationsDB,
            configuration: .init(
                minimumNullDepthDB: 3,
                deepNullDepthDB: configuration.deepNullDepthDB,
                spatialVarianceLimitDB: 3,
                localWindowOctaves: 0.5
            )
        )
        var suppressedCount = 0
        let points = measured.enumerated().map { index, point -> CalibrationFrequencyPoint in
            let target = configuration.targetCurve.gainDB(at: point.frequencyHz)
            var correction = min(
                configuration.maximumBoostDB,
                max(-configuration.maximumCutDB, (target - point.magnitudeDB)
                    * (configuration.regularization?.strength(at: point.frequencyHz) ?? 1))
            )
            if point.frequencyHz < configuration.lowerCorrectionFrequencyHz
                || point.frequencyHz > upperCorrection {
                correction = 0
            } else if correction > 0 {
                if nullClassification.points.indices.contains(index),
                   nullClassification.points[index].suppressesBoost {
                    correction = 0
                    suppressedCount += 1
                }
            }
            if correction != 0 {
                let lowerWeight = min(1, max(0,
                    log2(point.frequencyHz / configuration.lowerCorrectionFrequencyHz)
                        / configuration.transitionWidthOctaves
                ))
                let upperWeight = min(1, max(0,
                    log2(upperCorrection / point.frequencyHz)
                        / configuration.transitionWidthOctaves
                ))
                correction *= min(lowerWeight, upperWeight)
            }
            return .init(
                frequencyHz: point.frequencyHz,
                magnitudeDB: correction,
                phaseDegrees: 0
            )
        }
        return (points, suppressedCount, nullClassification)
    }

    private static func interpolatedCorrection(
        frequencyHz: Double,
        points: [CalibrationFrequencyPoint],
        lowerCorrection: Double,
        upperCorrection: Double
    ) -> Double {
        guard frequencyHz > 0,
              frequencyHz >= points[0].frequencyHz,
              frequencyHz <= points[points.count - 1].frequencyHz,
              frequencyHz >= lowerCorrection,
              frequencyHz <= upperCorrection else { return 0 }
        let correction: Double
        if let upper = points.firstIndex(where: { $0.frequencyHz >= frequencyHz }) {
            if upper == 0 {
                correction = points[0].magnitudeDB
            } else {
                let lowerPoint = points[upper - 1]
                let upperPoint = points[upper]
                let ratio = log(frequencyHz / lowerPoint.frequencyHz)
                    / log(upperPoint.frequencyHz / lowerPoint.frequencyHz)
                correction = lowerPoint.magnitudeDB
                    + (upperPoint.magnitudeDB - lowerPoint.magnitudeDB) * ratio
            }
        } else {
            correction = points.last?.magnitudeDB ?? 0
        }
        return correction
    }

    private static func predictedResponse(
        measured: [CalibrationFrequencyPoint],
        requested: [CalibrationFrequencyPoint],
        coefficients: [Double],
        sampleRate: Double
    ) throws -> (
        response: [CalibrationFrequencyPoint],
        maximumError: Double,
        rmsError: Double,
        maximumRealizedBoost: Double,
        maximumErrorFrequencyHz: Double
    ) {
        let fftCount = nextPowerOfTwo(max(coefficients.count * 2, 2_048))
        var padded = coefficients
        padded.append(contentsOf: repeatElement(0, count: fftCount - padded.count))
        let zeros = Array(repeating: 0.0, count: fftCount)
        let forward: vDSP.DiscreteFourierTransform<Double>
        do {
            forward = try vDSP.DiscreteFourierTransform(
                count: fftCount,
                direction: .forward,
                transformType: .complexComplex,
                ofType: Double.self
            )
        } catch {
            throw solverError(L("Accelerate 無法建立 prediction FFT：\(error.localizedDescription)", "Accelerate failed to create the prediction FFT: \(error.localizedDescription)"))
        }
        let spectrum = forward.transform(real: padded, imaginary: zeros)
        let maximumRealizedBoost = (0...(fftCount / 2)).reduce(-Double.infinity) {
            let magnitude = hypot(spectrum.real[$1], spectrum.imaginary[$1])
            return max($0, 20 * log10(max(1.0e-15, magnitude)))
        }
        var errors: [Double] = []
        var response: [CalibrationFrequencyPoint] = []
        for (measurement, request) in zip(measured, requested) {
            // Admission must evaluate the realized FIR at the exact measured
            // frequency. Nearest-bin prediction is materially inaccurate at
            // low frequencies (11.72 Hz bins for 4096 taps at 96 kHz).
            let realized = complexResponse(
                coefficients: coefficients,
                frequencyHz: measurement.frequencyHz,
                sampleRate: sampleRate
            )
            let magnitude = hypot(realized.real, realized.imaginary)
            let actualCorrection = 20 * log10(max(1.0e-15, magnitude))
            errors.append(actualCorrection - request.magnitudeDB)
            response.append(.init(
                frequencyHz: measurement.frequencyHz,
                magnitudeDB: measurement.magnitudeDB + actualCorrection,
                phaseDegrees: atan2(realized.imaginary, realized.real) * 180 / Double.pi
            ))
        }
        let maximumIndex = errors.indices.max(by: { abs(errors[$0]) < abs(errors[$1]) })
        let maximum = maximumIndex.map { abs(errors[$0]) } ?? 0
        let maximumFrequency = maximumIndex.map { measured[$0].frequencyHz } ?? .nan
        let rms = sqrt(errors.reduce(0) { $0 + $1 * $1 } / Double(max(1, errors.count)))
        return (response, maximum, rms, max(0, maximumRealizedBoost), maximumFrequency)
    }

    private static func complexResponse(
        coefficients: [Double],
        frequencyHz: Double,
        sampleRate: Double
    ) -> (real: Double, imaginary: Double) {
        let omega = 2 * Double.pi * frequencyHz / sampleRate
        var real = 0.0
        var imaginary = 0.0
        for (index, coefficient) in coefficients.enumerated() {
            let phase = omega * Double(index)
            real += coefficient * cos(phase)
            imaginary -= coefficient * sin(phase)
        }
        return (real, imaginary)
    }

    private static func applyTailTaper(_ coefficients: inout [Double]) {
        let taperCount = min(coefficients.count / 4, max(32, coefficients.count / 10))
        guard taperCount > 1 else { return }
        let start = coefficients.count - taperCount
        for index in start..<coefficients.count {
            let ratio = Double(index - start) / Double(taperCount - 1)
            coefficients[index] *= 0.5 + 0.5 * cos(Double.pi * ratio)
        }
    }

    private static func nextPowerOfTwo(_ value: Int) -> Int {
        var result = 1
        while result < value { result <<= 1 }
        return result
    }

    private static func solverError(_ message: String) -> NSError {
        NSError(
            domain: "AudioMatrixRouter.MinimumPhaseDRCSolver",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
