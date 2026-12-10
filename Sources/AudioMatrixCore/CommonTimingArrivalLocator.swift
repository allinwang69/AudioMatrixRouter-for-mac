import Accelerate
import Foundation

/// Used only by fixed-reference Timing, not by DRC magnitude admission.
/// A low-frequency envelope peak is a band-limited alignment anchor, NOT a
/// broadband direct-sound flight time or an absolute wiring polarity test.
public struct CommonTimingArrivalEvidence: Codable, Equatable, Sendable {
    public var version: Int
    public var method: String
    public var bandStartHz: Double
    public var bandEndHz: Double
    public var peakToNoiseDB: Double
    public var thresholdToNoiseRatio: Double

    public init(version: Int, method: String, bandStartHz: Double, bandEndHz: Double,
                peakToNoiseDB: Double, thresholdToNoiseRatio: Double) {
        self.version = version; self.method = method
        self.bandStartHz = bandStartHz; self.bandEndHz = bandEndHz
        self.peakToNoiseDB = peakToNoiseDB; self.thresholdToNoiseRatio = thresholdToNoiseRatio
    }
}

public struct CommonTimingArrivalLocation: Sendable {
    public var arrivalMilliseconds: Double
    public var confidence: Double
    public var evidence: CommonTimingArrivalEvidence
    public var timingImpulse: [Float]
}

public enum CommonTimingArrivalLocator {
    public static let version = 1

    public static func locate(impulse: [Float], sampleRate: Double,
                              measuredBand: ClosedRange<Double>, lowFrequency: Bool,
                              referenceLatencyMilliseconds: Double) throws -> CommonTimingArrivalLocation {
        guard impulse.count >= 32, impulse.allSatisfy(\.isFinite),
              sampleRate.isFinite, (8_000...384_000).contains(sampleRate),
              referenceLatencyMilliseconds.isFinite,
              measuredBand.lowerBound.isFinite, measuredBand.upperBound.isFinite else {
            throw CommonTimingAnalysisFailure(L("Timing 定位輸入無效。", "Invalid timing locator input."), retryable: false)
        }
        let lower = max(measuredBand.lowerBound, lowFrequency ? 20 : 300)
        let upper = min(measuredBand.upperBound, min(sampleRate * 0.45, lowFrequency ? 500 : 16_000))
        guard upper > lower * 1.5 else {
            throw CommonTimingAnalysisFailure(L("Timing 掃頻可用頻帶太窄，不猜測到達點。", "Usable timing sweep bandwidth is too narrow; will not guess arrival time."))
        }
        let count = impulse.count
        let zeros = Array(repeating: Float.zero, count: count)
        let forward = try vDSP.DiscreteFourierTransform<Float>(count: count,
            direction: .forward, transformType: .complexComplex, ofType: Float.self)
        let inverse = try vDSP.DiscreteFourierTransform<Float>(count: count,
            direction: .inverse, transformType: .complexComplex, ofType: Float.self)
        var spectrum = forward.transform(real: impulse, imaginary: zeros)
        for index in 0..<count {
            let frequency = Double(min(index, count - index)) * sampleRate / Double(count)
            let rising = min(1, max(0, (frequency - lower) / (lower * 0.3)))
            let falling = min(1, max(0, (upper - frequency) / (upper * 0.15)))
            let taper = Float(0.5 - 0.5 * cos(.pi * min(rising, falling)))
            // Analytic signal for LF: envelope removes opposite-polarity and
            // neighbouring-cycle ambiguity without changing the phase evidence.
            let weight = lowFrequency ? (index > 0 && index < count / 2 ? 2 * taper : 0) : taper
            spectrum.real[index] *= weight
            spectrum.imaginary[index] *= weight
        }
        let filtered = inverse.transform(real: spectrum.real, imaginary: spectrum.imaginary)
        let scale = 1 / Float(count)
        let timingImpulse = filtered.real.map { $0 * scale }
        let strength: [Double] = lowFrequency
            ? zip(filtered.real, filtered.imaginary).map { hypot(Double($0), Double($1)) * Double(scale) }
            : timingImpulse.map { abs(Double($0)) }
        let searchEnd = min(count / 2, Int(sampleRate * 0.5))
        let start = max(0, Int((referenceLatencyMilliseconds - 100) * sampleRate / 1_000))
        let end = min(searchEnd, Int((referenceLatencyMilliseconds + 100) * sampleRate / 1_000) + 1)
        guard end - start >= 8,
              let strongest = (start..<end).max(by: { strength[$0] < strength[$1] }),
              strength[strongest] > 1e-10 else {
            throw CommonTimingAnalysisFailure(L("共同參考 ±100 ms 內沒有可辨識的 Timing 峰。", "No identifiable timing peak within ±100 ms of the common reference."))
        }
        let globalStrength = strength.prefix(searchEnd).max() ?? 0
        guard globalStrength <= strength[strongest] * 2 else {
            throw CommonTimingAnalysisFailure(L("主要 Timing 峰在共同參考 ±100 ms 範圍外；不以邊界旁瓣冒充到達點。", "Primary timing peak lies outside ±100 ms of the common reference; will not use a boundary sidelobe as arrival."))
        }
        // Robust background estimator: sparse early noise spikes and late room
        // reflections must not be mistaken for a direct-sound onset. LF ringing
        // occupies a wider lobe than the old fixed 5 ms exclusion.
        let exclusion = Int(sampleRate * (lowFrequency ? max(0.03, 3 / (upper - lower)) : 0.01))
        let background = (0..<searchEnd).filter { abs($0 - strongest) > exclusion }
            .map { strength[$0] }.sorted()
        guard background.count >= 32 else {
            throw CommonTimingAnalysisFailure(L("Timing 背景區間不足，無法評估信心。", "Insufficient timing background window to evaluate confidence."))
        }
        let median = background[background.count / 2]
        let sigma = max(1e-12, median / (lowFrequency ? sqrt(2 * log(2)) : 0.67448975))
        let threshold = max(strength[strongest] * 0.15, sigma * 6)
        let selected: Int
        if lowFrequency {
            selected = strongest
        } else {
            guard let onset = (start..<end).first(where: { strength[$0] >= threshold }) else {
                throw CommonTimingAnalysisFailure(L("Timing 峰未超過背景噪音 6 倍；不採納此錄音。", "Timing peak did not exceed 6x the background noise floor; capture rejected."))
            }
            let localEnd = min(end, onset + max(8, Int(sampleRate * 0.004)))
            selected = (onset..<localEnd).max(by: { strength[$0] < strength[$1] }) ?? onset
        }
        let peakToNoiseDB = 20 * log10(strength[selected] / sigma)
        let confidence = min(1, max(0, (peakToNoiseDB - 6) / 30))
        let fractional = parabolicPeak(strength, index: selected)
        let arrival = fractional * 1_000 / sampleRate
        guard confidence.isFinite, arrival.isFinite, confidence >= 0.3,
              abs(arrival - referenceLatencyMilliseconds) <= 100 else {
            throw CommonTimingAnalysisFailure(String(
                format: L(
                    "%@ 定位信心 %.1f%%／至少30%%，峰值／噪音 %.2f dB；不採納此錄音。",
                    "%@ location confidence %.1f%% / min 30%%, peak-to-noise %.2f dB; capture rejected."
                ),
                lowFrequency ? L("低頻包絡", "Low-frequency envelope") : L("全頻可信起點", "Full-range onset"),
                confidence * 100, peakToNoiseDB
            ),
                metrics: ["confidence": confidence, "peakToNoiseDB": peakToNoiseDB,
                          "relativeArrivalMS": arrival - referenceLatencyMilliseconds])
        }
        return .init(arrivalMilliseconds: arrival, confidence: confidence,
            evidence: .init(version: version,
                method: lowFrequency ? "band-limited-envelope" : "band-limited-noise-aware-onset",
                bandStartHz: lower, bandEndHz: upper, peakToNoiseDB: peakToNoiseDB,
                thresholdToNoiseRatio: threshold / sigma), timingImpulse: timingImpulse)
    }

    private static func parabolicPeak(_ values: [Double], index: Int) -> Double {
        guard index > 0, index + 1 < values.count else { return Double(index) }
        let left = values[index - 1], middle = values[index], right = values[index + 1]
        let denominator = left - 2 * middle + right
        guard abs(denominator) > 1e-20 else { return Double(index) }
        return Double(index) + min(0.5, max(-0.5, 0.5 * (left - right) / denominator))
    }
}
