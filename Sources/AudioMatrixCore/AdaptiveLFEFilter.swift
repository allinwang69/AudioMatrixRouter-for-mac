import Accelerate
import Foundation

/// Construct a replacement from a gated raw response and a *relative* change
/// measured on the current playback bank. The common level is fitted later.
public enum AdaptiveLFEFilter {
    public static func design(before: [CalibrationFrequencyPoint], bands: [LFEInBandCalibration.Band],
                              existing: [Float], sampleRate: Double, taps: Int,
                              cutLimitDB: Double, inheritedTrimDB: Double = 0, availableBoostDB: Double = 0) throws -> (MinimumPhaseDRCConfiguration, MinimumPhaseDRCResult) {
        guard (8_000...384_000).contains(sampleRate), (3...12).contains(cutLimitDB),
              (-24...0).contains(inheritedTrimDB), (0...12).contains(availableBoostDB),
              LFEInBandCalibration.validAlignmentBands(bands.map(\.frequencyHz)),
              before.count >= 16, before.allSatisfy({ $0.frequencyHz.isFinite && $0.frequencyHz > 0
                  && $0.frequencyHz < sampleRate / 2 && $0.magnitudeDB.isFinite }),
              existing.allSatisfy(\.isFinite),
              zip(bands, bands.dropFirst()).allSatisfy({ $0.frequencyHz < $1.frequencyHz }),
              bands.allSatisfy({ $0.usable && $0.deltaDB.isFinite }),
              let first = bands.first, let last = bands.last,
              let bottom = before.first?.frequencyHz, let top = before.last?.frequencyHz,
              bottom < first.frequencyHz, top > last.frequencyHz, !existing.isEmpty,
              existing.count <= FIRDesignTapLimits.maximumTapCount else {
            throw LFEInBandCalibration.Failure(L("帶內配對或原始 ESS 的有效頻帶不足。", "Insufficient valid frequency bands in the in-band match or raw ESS capture."))
        }
        var n = 2048
        while n < existing.count * 2 { n *= 2 }
        let fft = try vDSP.DiscreteFourierTransform<Double>(count: n, direction: .forward,
                                                            transformType: .complexComplex, ofType: Double.self)
        var real = [Double](repeating: 0, count: n)
        for i in existing.indices { real[i] = Double(existing[i]) }
        let spectrum = fft.transform(real: real, imaginary: [Double](repeating: 0, count: n))
        func gain(_ i: Int) -> Double { 20 * log10(max(1e-10, hypot(spectrum.real[i], spectrum.imaginary[i]))) }
        func existingGain(at hz: Double) -> Double {
            let bin = min(Double(n / 2 - 1), max(0, hz * Double(n) / sampleRate))
            let i = Int(bin)
            return gain(i) + (bin - Double(i)) * (gain(i + 1) - gain(i))
        }
        // Fit shape around the median. Spend only the existing lane's trim
        // after a 1 dB margin and the independent design budget. Shift the
        // shape down if any comparison point still exceeds that allowance.
        let permitted = min(availableBoostDB, max(0, -inheritedTrimDB - 1))
        let deltas = bands.map(\.deltaDB).sorted()
        let middle = deltas.count / 2
        let median = (deltas[middle] + deltas[(deltas.count - 1) / 2]) / 2
        let shift = max(0, bands.map { existingGain(at: $0.frequencyHz) + median - $0.deltaDB - permitted }.max() ?? 0)
        let adjustments = DRCTargetCurve(points: [.init(frequencyHz: first.frequencyHz / 1.4, gainDB: 0)]
            + bands.map { .init(frequencyHz: $0.frequencyHz, gainDB: max(-cutLimitDB, median - $0.deltaDB - shift)) }
            + [.init(frequencyHz: last.frequencyHz * 1.4, gainDB: 0)])
        let target = before.map { point in
            DRCTargetCurvePoint(frequencyHz: point.frequencyHz,
                gainDB: point.magnitudeDB + existingGain(at: point.frequencyHz) + adjustments.gainDB(at: point.frequencyHz))
        }
        var config = MinimumPhaseDRCConfiguration(sampleRate: sampleRate, tapCount: taps,
            lowerCorrectionFrequencyHz: max(10, bottom / 1.2), upperCorrectionFrequencyHz: min(sampleRate * 0.45, top * 1.2),
            maximumBoostDB: min(12, permitted), maximumCutDB: 30, targetCurve: .init(points: target))
        config.tonalTargetOwnership = .roomCorrectionOnly
        let result = try MinimumPhaseDRCSolver.design(measuredResponse: before, configuration: config)
        return (config, result)
    }
}

