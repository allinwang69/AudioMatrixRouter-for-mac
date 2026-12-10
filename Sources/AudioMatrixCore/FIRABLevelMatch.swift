import Accelerate
import Foundation

/// The user-facing FIR comparison has a deliberately simple meaning:
/// A is the corrected path and B is a latency-matched path without correction.
///
/// The dry reference is not a realtime loudness normalizer.  It is a bounded,
/// deterministic design-time gain derived from the FIR's median magnitude in
/// the channel's useful measurement band plus the common FIR headroom trim.
/// This keeps an A/B switch from producing a loudness jump while avoiding
/// content-dependent gain pumping during playback.
public struct FIRABLevelMatchReport: Equatable, Sendable {
    public var bandStartFrequencyHz: Double
    public var bandEndFrequencyHz: Double
    public var untrimmedMedianMagnitudeDB: Double
    public var headroomTrimDB: Double
    public var dryReferenceGainDB: Double

    public var dryReferenceGain: Float {
        Float(pow(10, dryReferenceGainDB / 20))
    }

    public init(
        bandStartFrequencyHz: Double,
        bandEndFrequencyHz: Double,
        untrimmedMedianMagnitudeDB: Double,
        headroomTrimDB: Double,
        dryReferenceGainDB: Double
    ) {
        self.bandStartFrequencyHz = bandStartFrequencyHz
        self.bandEndFrequencyHz = bandEndFrequencyHz
        self.untrimmedMedianMagnitudeDB = untrimmedMedianMagnitudeDB
        self.headroomTrimDB = headroomTrimDB
        self.dryReferenceGainDB = dryReferenceGainDB
    }
}

public enum FIRABLevelMatchPlanner {
    /// Returns the level reference for the no-FIR side of an A/B comparison.
    /// A delta lane is already unity and therefore returns 0 dB.
    public static func makeReport(
        coefficients: [Float],
        sampleRate: Double,
        role: CalibrationChannelRole,
        headroomTrimDB: Double
    ) -> FIRABLevelMatchReport? {
        guard !coefficients.isEmpty,
              sampleRate.isFinite,
              sampleRate >= 8_000,
              sampleRate <= 384_000,
              headroomTrimDB.isFinite,
              headroomTrimDB <= 0,
              headroomTrimDB >= -24 else {
            return nil
        }

        let band = role.measurementSweepBand(sampleRate: sampleRate)
        guard let medianDB = medianMagnitudeDB(
            coefficients: coefficients,
            sampleRate: sampleRate,
            lowerFrequencyHz: band.startFrequencyHz,
            upperFrequencyHz: band.endFrequencyHz
        ) else {
            return nil
        }

        // Dry reference is attenuation-only.  A pathological or malformed
        // asset must never make the comparison path boost the signal.
        let referenceDB = min(0, max(-24, medianDB + headroomTrimDB))
        return .init(
            bandStartFrequencyHz: band.startFrequencyHz,
            bandEndFrequencyHz: band.endFrequencyHz,
            untrimmedMedianMagnitudeDB: medianDB,
            headroomTrimDB: headroomTrimDB,
            dryReferenceGainDB: referenceDB
        )
    }

    private static func medianMagnitudeDB(
        coefficients: [Float],
        sampleRate: Double,
        lowerFrequencyHz: Double,
        upperFrequencyHz: Double
    ) -> Double? {
        guard lowerFrequencyHz.isFinite,
              upperFrequencyHz.isFinite,
              lowerFrequencyHz > 0,
              upperFrequencyHz > lowerFrequencyHz,
              coefficients.count <= 1_048_576,
              coefficients.allSatisfy(\.isFinite) else {
            return nil
        }
        let minimumCount = max(2_048, coefficients.count * 2)
        guard let transformCount = nextPowerOfTwo(minimumCount) else { return nil }
        var real = Array(repeating: 0.0, count: transformCount)
        let imaginary = Array(repeating: 0.0, count: transformCount)
        for index in coefficients.indices { real[index] = Double(coefficients[index]) }
        let transform: vDSP.DiscreteFourierTransform<Double>
        do {
            transform = try vDSP.DiscreteFourierTransform(
                count: transformCount,
                direction: .forward,
                transformType: .complexComplex,
                ofType: Double.self
            )
        } catch {
            return nil
        }
        let spectrum = transform.transform(real: real, imaginary: imaginary)
        let nyquistBin = transformCount / 2
        var magnitudes: [Double] = []
        magnitudes.reserveCapacity(nyquistBin / 2)
        for bin in 0...nyquistBin {
            let frequency = Double(bin) * sampleRate / Double(transformCount)
            guard frequency >= lowerFrequencyHz, frequency <= upperFrequencyHz else { continue }
            let magnitude = hypot(spectrum.real[bin], spectrum.imaginary[bin])
            guard magnitude.isFinite else { return nil }
            magnitudes.append(20 * log10(max(1.0e-12, magnitude)))
        }
        guard !magnitudes.isEmpty else { return nil }
        magnitudes.sort()
        let middle = magnitudes.count / 2
        if magnitudes.count.isMultiple(of: 2) {
            return (magnitudes[middle - 1] + magnitudes[middle]) * 0.5
        }
        return magnitudes[middle]
    }

    private static func nextPowerOfTwo(_ value: Int) -> Int? {
        guard value > 0 else { return nil }
        var result = 1
        while result < value {
            guard result <= Int.max / 2 else { return nil }
            result <<= 1
        }
        return result
    }
}
