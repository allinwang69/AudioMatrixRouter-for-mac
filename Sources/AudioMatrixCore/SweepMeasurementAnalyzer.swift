import Accelerate
import Foundation

public struct SweepMeasurementConfiguration: Sendable {
    public var sampleRate: Double
    public var durationSeconds: Double
    public var startFrequencyHz: Double
    public var endFrequencyHz: Double
    public var levelDBFS: Double
    public var preRollSeconds: Double
    public var tailSeconds: Double

    public init(
        sampleRate: Double,
        durationSeconds: Double = 2,
        startFrequencyHz: Double = 20,
        endFrequencyHz: Double = 20_000,
        levelDBFS: Double = -30,
        preRollSeconds: Double = 0.5,
        tailSeconds: Double = 1
    ) {
        self.sampleRate = sampleRate
        self.durationSeconds = durationSeconds
        self.startFrequencyHz = startFrequencyHz
        self.endFrequencyHz = endFrequencyHz
        self.levelDBFS = levelDBFS
        self.preRollSeconds = preRollSeconds
        self.tailSeconds = tailSeconds
    }

    public var preRollFrames: Int { Int((preRollSeconds * sampleRate).rounded()) }
    public var tailFrames: Int { Int((tailSeconds * sampleRate).rounded()) }

    public func excitation() -> [Float] {
        let rate = min(384_000, max(8_000, sampleRate))
        let duration = min(4, max(0.5, durationSeconds))
        let lower = min(rate * 0.40, max(10, startFrequencyHz))
        let upper = min(rate * 0.45, max(lower * 1.01, endFrequencyHz))
        let count = max(1, Int((duration * rate).rounded()))
        let logRatio = log(upper / lower)
        let phaseScale = 2 * Double.pi * lower * duration / logRatio
        // The stored level includes any SUB attenuation. A lower noise floor
        // must never turn a deliberately quiet excitation back up.
        let amplitude = pow(10, min(-12, levelDBFS) / 20)
        let fadeFrames = max(1, min(count / 4, Int(0.025 * rate)))
        return (0..<count).map { frame in
            let time = Double(frame) / rate
            let phase = phaseScale * (exp(time * logRatio / duration) - 1)
            let fadeIn = min(1, Double(frame) / Double(fadeFrames))
            let fadeOut = min(1, Double(count - 1 - frame) / Double(fadeFrames))
            let envelope = sin(Double.pi * 0.5 * min(fadeIn, fadeOut))
            return Float(amplitude * envelope * envelope * sin(phase))
        }
    }
}

public struct SweepAnalysisResult: Sendable {
    public var arrivalMilliseconds: Double
    public var impulsePositive: Bool
    public var timingConfidence: Double
    public var frequencyResponse: [CalibrationFrequencyPoint]
    public var unnormalizedFrequencyResponse: [CalibrationFrequencyPoint]
    public var rawImpulseResponse: [Float]
    public var rawImpulseSampleRate: Double
    /// Unsmooth complex transfer on a shared bin grid. Never mix a smoothed
    /// magnitude with a single-bin phase when predicting acoustic summation.
    public var coherentFrequencyResponse: [CalibrationFrequencyPoint] = []
    public var quality: SweepMeasurementQuality

    public func phaseDegrees(at frequencyHz: Double) -> Double? {
        frequencyResponse.min(by: {
            abs(log($0.frequencyHz / frequencyHz)) < abs(log($1.frequencyHz / frequencyHz))
        })?.phaseDegrees
    }
}

public struct SweepMeasurementQuality: Equatable, Sendable {
    public var capturePeakDBFS: Double
    public var clippedSampleCount: Int
    public var backgroundNoiseDBFS: Double
    public var sweepRegionRMSDBFS: Double
    public var signalToNoiseDB: Double

    public var passed: Bool {
        clippedSampleCount == 0 && signalToNoiseDB >= 20 && capturePeakDBFS <= -0.1
    }
}

public enum SweepMeasurementAnalyzer {
    public static func analyze(
        excitation: [Float],
        capture: [Float],
        preRollFrames: Int,
        sampleRate: Double,
        lowFrequencyRole: Bool,
        analysisFrequencyRange: ClosedRange<Double>? = nil,
        microphoneCalibration: [CalibrationFrequencyPoint] = [],
        qualityPreRollFrames: Int? = nil,
        qualitySignalStartFrames: Int? = nil
    ) throws -> SweepAnalysisResult {
        guard !excitation.isEmpty, !capture.isEmpty, sampleRate >= 8_000 else {
            throw analysisError(L("掃頻或錄音資料為空。", "Sweep excitation or capture data is empty."))
        }
        let quality = measurementQuality(
            capture: capture,
            preRollFrames: qualityPreRollFrames ?? preRollFrames,
            signalStartFrames: qualitySignalStartFrames,
            excitationFrames: excitation.count
        )
        let decimationFactor = max(1, Int(ceil(sampleRate / 96_000)))
        let analyzedExcitation = averageDecimate(excitation, factor: decimationFactor)
        let analyzedCapture = averageDecimate(capture, factor: decimationFactor)
        let analyzedPreRollFrames = preRollFrames / decimationFactor
        let analyzedSampleRate = sampleRate / Double(decimationFactor)
        let required = max(
            analyzedCapture.count,
            analyzedPreRollFrames + analyzedExcitation.count
        )
        let fftCount = nextPowerOfTwo(required)
        guard fftCount <= 4_194_304 else {
            throw analysisError(L("掃頻資料過長。", "Sweep data is too long."))
        }

        var reference = Array(repeating: Float.zero, count: fftCount)
        let referenceCount = min(
            analyzedExcitation.count,
            max(0, fftCount - analyzedPreRollFrames)
        )
        if referenceCount > 0 {
            reference.replaceSubrange(
                analyzedPreRollFrames..<(analyzedPreRollFrames + referenceCount),
                with: analyzedExcitation.prefix(referenceCount)
            )
        }
        var recorded = Array(analyzedCapture.prefix(fftCount))
        if recorded.count < fftCount {
            recorded.append(contentsOf: repeatElement(0, count: fftCount - recorded.count))
        }
        let mean = recorded.reduce(0, +) / Float(recorded.count)
        for index in recorded.indices { recorded[index] -= mean }

        let zeros = Array(repeating: Float.zero, count: fftCount)
        let forward: vDSP.DiscreteFourierTransform<Float>
        let inverse: vDSP.DiscreteFourierTransform<Float>
        do {
            forward = try vDSP.DiscreteFourierTransform(
                count: fftCount,
                direction: .forward,
                transformType: .complexComplex,
                ofType: Float.self
            )
            inverse = try vDSP.DiscreteFourierTransform(
                count: fftCount,
                direction: .inverse,
                transformType: .complexComplex,
                ofType: Float.self
            )
        } catch {
            throw analysisError(L(
                "Accelerate 無法建立 FFT：\(error.localizedDescription)",
                "Accelerate failed to create FFT: \(error.localizedDescription)"
            ))
        }
        let referenceSpectrum = forward.transform(real: reference, imaginary: zeros)
        let recordedSpectrum = forward.transform(real: recorded, imaginary: zeros)
        let maximumReferencePower = zip(referenceSpectrum.real, referenceSpectrum.imaginary)
            .map { $0 * $0 + $1 * $1 }
            .max() ?? 1
        let regularization = max(1.0e-20, maximumReferencePower * 1.0e-10)
        var transferReal = Array(repeating: Float.zero, count: fftCount)
        var transferImaginary = Array(repeating: Float.zero, count: fftCount)
        for index in 0..<fftCount {
            let xr = referenceSpectrum.real[index]
            let xi = referenceSpectrum.imaginary[index]
            let yr = recordedSpectrum.real[index]
            let yi = recordedSpectrum.imaginary[index]
            let denominator = xr * xr + xi * xi + regularization
            transferReal[index] = (yr * xr + yi * xi) / denominator
            transferImaginary[index] = (yi * xr - yr * xi) / denominator
        }

        let impulseTransform = inverse.transform(real: transferReal, imaginary: transferImaginary)
        let inverseScale = 1 / Float(fftCount)
        let impulse = impulseTransform.real.map { $0 * inverseScale }
        let searchCount = min(impulse.count / 2, Int(analyzedSampleRate * 0.5))
        guard searchCount > 3 else {
            throw analysisError(L("Impulse response 太短。", "Impulse response is too short."))
        }
        let absoluteImpulse = impulse.prefix(searchCount).map(abs)
        guard let maximum = absoluteImpulse.max(), maximum > 1.0e-8 else {
            throw analysisError(L(
                "未偵測到可用的 impulse response；請提高 sweep level 或檢查 routing。",
                "No usable impulse response detected; increase sweep level or check routing."
            ))
        }
        let threshold = maximum * 0.15
        let onset = absoluteImpulse.firstIndex(where: { $0 >= threshold }) ?? 0
        let localEnd = min(searchCount, onset + max(8, Int(analyzedSampleRate * 0.004)))
        let peakIndex = (onset..<localEnd).max(by: {
            abs(impulse[$0]) < abs(impulse[$1])
        }) ?? onset
        let fractionalPeak = parabolicPeak(absoluteImpulse, index: peakIndex)
        let arrivalMilliseconds = fractionalPeak * 1_000 / analyzedSampleRate

        let exclusion = max(1, Int(analyzedSampleRate * 0.005))
        var residualEnergy = 0.0
        var residualCount = 0
        for index in 0..<searchCount where abs(index - peakIndex) > exclusion {
            residualEnergy += Double(impulse[index] * impulse[index])
            residualCount += 1
        }
        let residualRMS = sqrt(residualEnergy / Double(max(1, residualCount)))
        let peakToResidualDB = 20 * log10(Double(maximum) / max(1.0e-12, residualRMS))
        let confidence = min(1, max(0, (peakToResidualDB - 6) / 30))

        let defaultRange = lowFrequencyRole ? 20.0...500.0 : 20.0...20_000.0
        let requestedRange = analysisFrequencyRange ?? defaultRange
        let lowerFrequency = min(
            analyzedSampleRate * 0.40,
            max(20, requestedRange.lowerBound)
        )
        let upperFrequency = min(
            analyzedSampleRate * 0.45,
            max(lowerFrequency * 1.01, requestedRange.upperBound)
        )
        var frequency = lowerFrequency
        var rawPoints: [CalibrationFrequencyPoint] = []
        var coherent: [CalibrationFrequencyPoint] = []
        while frequency <= upperFrequency {
            let bin = min(
                fftCount / 2 - 1,
                max(1, Int((frequency * Double(fftCount) / analyzedSampleRate).rounded()))
            )
            let lowerBin = max(
                1,
                Int((frequency * pow(2, -1.0 / 24.0) * Double(fftCount) / analyzedSampleRate).rounded())
            )
            let upperBin = min(
                fftCount / 2 - 1,
                Int((frequency * pow(2, 1.0 / 24.0) * Double(fftCount) / analyzedSampleRate).rounded())
            )
            var power = 0.0
            if lowerBin <= upperBin {
                for smoothingBin in lowerBin...upperBin {
                    let real = Double(transferReal[smoothingBin])
                    let imaginary = Double(transferImaginary[smoothingBin])
                    power += real * real + imaginary * imaginary
                }
                power /= Double(upperBin - lowerBin + 1)
            }
            let real = Double(transferReal[bin])
            let imaginary = Double(transferImaginary[bin])
            let magnitude = 10 * log10(max(1.0e-30, power))
                - microphoneCorrection(frequency, points: microphoneCalibration)
            let phase = wrappedDegrees(atan2(imaginary, real) * 180 / Double.pi)
            rawPoints.append(.init(frequencyHz: frequency, magnitudeDB: magnitude, phaseDegrees: phase))
            let binHz = Double(bin) * analyzedSampleRate / Double(fftCount)
            coherent.append(.init(frequencyHz: binHz,
                magnitudeDB: 10 * log10(max(1e-30, real*real + imaginary*imaginary))
                    - microphoneCorrection(binHz, points: microphoneCalibration), phaseDegrees: phase))
            frequency *= pow(2, 1.0 / 12.0)
        }
        let referenceBand = lowFrequencyRole ? 40.0...100.0 : 500.0...2_000.0
        let bandMagnitudes = rawPoints
            .filter { referenceBand.contains($0.frequencyHz) }
            .map(\.magnitudeDB)
            .sorted()
        let allMagnitudes = rawPoints.map(\.magnitudeDB).sorted()
        let normalization = median(bandMagnitudes.isEmpty ? allMagnitudes : bandMagnitudes)
        let normalized = rawPoints.map {
            CalibrationFrequencyPoint(
                frequencyHz: $0.frequencyHz,
                magnitudeDB: min(60, max(-80, $0.magnitudeDB - normalization)),
                phaseDegrees: $0.phaseDegrees
            )
        }
        return SweepAnalysisResult(
            arrivalMilliseconds: arrivalMilliseconds,
            impulsePositive: impulse[peakIndex] >= 0,
            timingConfidence: confidence,
            frequencyResponse: normalized,
            unnormalizedFrequencyResponse: rawPoints,
            rawImpulseResponse: impulse,
            rawImpulseSampleRate: analyzedSampleRate,
            coherentFrequencyResponse: coherent,
            quality: quality
        )
    }

    public static func wrappedDegrees(_ value: Double) -> Double {
        var result = value.truncatingRemainder(dividingBy: 360)
        if result > 180 { result -= 360 }
        if result <= -180 { result += 360 }
        return result
    }

    private static func nextPowerOfTwo(_ value: Int) -> Int {
        var result = 1
        while result < value { result <<= 1 }
        return result
    }

    private static func measurementQuality(
        capture: [Float],
        preRollFrames: Int,
        signalStartFrames: Int?,
        excitationFrames: Int
    ) -> SweepMeasurementQuality {
        let peak = capture.map { abs(Double($0)) }.max() ?? 0
        let clipped = capture.reduce(into: 0) { count, sample in
            if abs(sample) >= 0.98 { count += 1 }
        }
        let backgroundEnd = min(capture.count, max(0, preRollFrames))
        let signalStart = min(capture.count, max(backgroundEnd, signalStartFrames ?? backgroundEnd))
        let signalEnd = min(capture.count, signalStart + max(0, excitationFrames))
        let background = rms(capture[..<backgroundEnd])
        let signal = rms(capture[signalStart..<signalEnd])
        return .init(
            capturePeakDBFS: amplitudeDB(peak),
            clippedSampleCount: clipped,
            backgroundNoiseDBFS: amplitudeDB(background),
            sweepRegionRMSDBFS: amplitudeDB(signal),
            signalToNoiseDB: 20 * log10(max(1.0e-12, signal) / max(1.0e-12, background))
        )
    }

    private static func rms(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return sqrt(sum / Double(samples.count))
    }

    private static func amplitudeDB(_ amplitude: Double) -> Double {
        20 * log10(max(1.0e-12, amplitude))
    }

    private static func averageDecimate(_ values: [Float], factor: Int) -> [Float] {
        guard factor > 1 else { return values }
        let count = values.count / factor
        return (0..<count).map { output in
            let start = output * factor
            var sum: Float = 0
            for index in start..<(start + factor) { sum += values[index] }
            return sum / Float(factor)
        }
    }

    private static func parabolicPeak(_ values: [Float], index: Int) -> Double {
        guard index > 0, index + 1 < values.count else { return Double(index) }
        let left = Double(values[index - 1])
        let center = Double(values[index])
        let right = Double(values[index + 1])
        let denominator = left - 2 * center + right
        guard abs(denominator) > 1.0e-15 else { return Double(index) }
        return Double(index) + 0.5 * (left - right) / denominator
    }

    private static func microphoneCorrection(
        _ frequency: Double,
        points: [CalibrationFrequencyPoint]
    ) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if frequency <= first.frequencyHz { return first.magnitudeDB }
        if frequency >= last.frequencyHz { return last.magnitudeDB }
        guard let upper = points.firstIndex(where: { $0.frequencyHz >= frequency }), upper > 0 else {
            return 0
        }
        let lowerPoint = points[upper - 1]
        let upperPoint = points[upper]
        let ratio = (log(frequency) - log(lowerPoint.frequencyHz))
            / (log(upperPoint.frequencyHz) - log(lowerPoint.frequencyHz))
        return lowerPoint.magnitudeDB + (upperPoint.magnitudeDB - lowerPoint.magnitudeDB) * ratio
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let middle = values.count / 2
        return values.count.isMultiple(of: 2)
            ? (values[middle - 1] + values[middle]) / 2
            : values[middle]
    }

    private static func analysisError(_ message: String) -> NSError {
        NSError(
            domain: "AudioMatrixRouter.SweepAnalysis",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
