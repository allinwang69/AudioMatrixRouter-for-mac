import Foundation

/// One preferred-frequency row from ISO 226:2023 Table 1.
///
/// The numeric parameters are kept as implementation data so the application
/// can calculate the contour instead of shipping the source PDF.  The
/// standard's scope and limitations are surfaced by the UI; this is not a
/// room, loudspeaker, or personal-hearing model.
public struct ISO2262023Parameter: Equatable, Sendable {
    public let frequencyHz: Double
    public let alpha: Double
    public let loudnessTransferDB: Double
    public let hearingThresholdDB: Double

    public init(
        frequencyHz: Double,
        alpha: Double,
        loudnessTransferDB: Double,
        hearingThresholdDB: Double
    ) {
        self.frequencyHz = frequencyHz
        self.alpha = alpha
        self.loudnessTransferDB = loudnessTransferDB
        self.hearingThresholdDB = hearingThresholdDB
    }
}

public struct ISO2262023ContourPoint: Equatable, Sendable {
    public let frequencyHz: Double
    public let soundPressureLevelDB: Double

    public init(frequencyHz: Double, soundPressureLevelDB: Double) {
        self.frequencyHz = frequencyHz
        self.soundPressureLevelDB = soundPressureLevelDB
    }
}

/// Formula and preferred-frequency data for ISO 226:2023.
///
/// ISO 226 specifies normal equal-loudness contours for pure continuous tones
/// under free-field, frontal, binaural listening conditions.  The app uses
/// the result as a bounded design-time target only.
public enum ISO2262023 {
    public static let identifier = "ISO 226:2023"
    public static let minimumFrequencyHz = 20.0
    public static let maximumFrequencyHz = 12_500.0
    public static let supportedPhonRange: ClosedRange<Double> = 20...100

    /// Formula 1 constants: alpha at 1 kHz, threshold at 1 kHz, and
    /// (20 µPa / 1 Pa)^2.
    public static let referenceAlpha = 0.3
    public static let referenceThresholdDB = 2.4
    public static let referencePressureRatioSquared = 4e-10

    public static let preferredFrequenciesHz: [Double] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250,
        315, 400, 500, 630, 800, 1_000, 1_250, 1_600, 2_000, 2_500,
        3_150, 4_000, 5_000, 6_300, 8_000, 10_000, 12_500
    ]

    /// Parameters transcribed from Table 1 of the supplied ISO 226:2023
    /// reference.  Decimal values are stored in dB and use invariant dots.
    public static let parameters: [ISO2262023Parameter] = [
        .init(frequencyHz: 20, alpha: 0.635, loudnessTransferDB: -31.5, hearingThresholdDB: 78.1),
        .init(frequencyHz: 25, alpha: 0.602, loudnessTransferDB: -27.2, hearingThresholdDB: 68.7),
        .init(frequencyHz: 31.5, alpha: 0.569, loudnessTransferDB: -23.1, hearingThresholdDB: 59.5),
        .init(frequencyHz: 40, alpha: 0.537, loudnessTransferDB: -19.3, hearingThresholdDB: 51.1),
        .init(frequencyHz: 50, alpha: 0.509, loudnessTransferDB: -16.1, hearingThresholdDB: 44.0),
        .init(frequencyHz: 63, alpha: 0.482, loudnessTransferDB: -13.1, hearingThresholdDB: 37.5),
        .init(frequencyHz: 80, alpha: 0.456, loudnessTransferDB: -10.4, hearingThresholdDB: 31.5),
        .init(frequencyHz: 100, alpha: 0.433, loudnessTransferDB: -8.2, hearingThresholdDB: 26.5),
        .init(frequencyHz: 125, alpha: 0.412, loudnessTransferDB: -6.3, hearingThresholdDB: 22.1),
        .init(frequencyHz: 160, alpha: 0.391, loudnessTransferDB: -4.6, hearingThresholdDB: 17.9),
        .init(frequencyHz: 200, alpha: 0.373, loudnessTransferDB: -3.2, hearingThresholdDB: 14.4),
        .init(frequencyHz: 250, alpha: 0.357, loudnessTransferDB: -2.1, hearingThresholdDB: 11.4),
        .init(frequencyHz: 315, alpha: 0.343, loudnessTransferDB: -1.2, hearingThresholdDB: 8.6),
        .init(frequencyHz: 400, alpha: 0.330, loudnessTransferDB: -0.5, hearingThresholdDB: 6.2),
        .init(frequencyHz: 500, alpha: 0.320, loudnessTransferDB: 0.0, hearingThresholdDB: 4.4),
        .init(frequencyHz: 630, alpha: 0.311, loudnessTransferDB: 0.4, hearingThresholdDB: 3.0),
        .init(frequencyHz: 800, alpha: 0.303, loudnessTransferDB: 0.5, hearingThresholdDB: 2.2),
        .init(frequencyHz: 1_000, alpha: 0.300, loudnessTransferDB: 0.0, hearingThresholdDB: 2.4),
        .init(frequencyHz: 1_250, alpha: 0.295, loudnessTransferDB: -2.7, hearingThresholdDB: 3.5),
        .init(frequencyHz: 1_600, alpha: 0.292, loudnessTransferDB: -4.2, hearingThresholdDB: 1.7),
        .init(frequencyHz: 2_000, alpha: 0.290, loudnessTransferDB: -1.2, hearingThresholdDB: -1.3),
        .init(frequencyHz: 2_500, alpha: 0.290, loudnessTransferDB: 1.4, hearingThresholdDB: -4.2),
        .init(frequencyHz: 3_150, alpha: 0.289, loudnessTransferDB: 2.3, hearingThresholdDB: -6.0),
        .init(frequencyHz: 4_000, alpha: 0.289, loudnessTransferDB: 1.0, hearingThresholdDB: -5.4),
        .init(frequencyHz: 5_000, alpha: 0.289, loudnessTransferDB: -2.3, hearingThresholdDB: -1.5),
        .init(frequencyHz: 6_300, alpha: 0.293, loudnessTransferDB: -7.2, hearingThresholdDB: 6.0),
        .init(frequencyHz: 8_000, alpha: 0.303, loudnessTransferDB: -11.2, hearingThresholdDB: 12.6),
        .init(frequencyHz: 10_000, alpha: 0.323, loudnessTransferDB: -10.9, hearingThresholdDB: 13.9),
        .init(frequencyHz: 12_500, alpha: 0.354, loudnessTransferDB: -3.5, hearingThresholdDB: 12.3)
    ]

    public static func parameter(at frequencyHz: Double) -> ISO2262023Parameter? {
        guard frequencyHz.isFinite else { return nil }
        return parameters.first {
            abs($0.frequencyHz - frequencyHz) < 0.000_001
        }
    }

    /// Returns Formula 1's sound-pressure level for a preferred frequency.
    /// The formula is evaluated for the app's supported 20–100 phon range;
    /// ISO marks portions outside its experimental limits as informative.
    public static func soundPressureLevel(
        frequencyHz: Double,
        loudnessPhon: Double
    ) -> Double? {
        guard supportedPhonRange.contains(loudnessPhon),
              let row = parameter(at: frequencyHz) else {
            return nil
        }
        return formulaOne(row: row, loudnessPhon: loudnessPhon)
    }

    public static func contour(
        loudnessPhon: Double
    ) -> [ISO2262023ContourPoint] {
        guard supportedPhonRange.contains(loudnessPhon) else { return [] }
        return parameters.compactMap { row in
            guard let level = formulaOne(row: row, loudnessPhon: loudnessPhon) else {
                return nil
            }
            return .init(
                frequencyHz: row.frequencyHz,
                soundPressureLevelDB: level
            )
        }
    }

    /// A relative equal-loudness shape difference, normalized at 1 kHz.
    /// Positive values mean the target listening level needs more gain at that
    /// frequency relative to the reference shape.
    public static func relativeContourDifference(
        frequencyHz: Double,
        referencePhon: Double,
        targetPhon: Double
    ) -> Double? {
        guard frequencyHz.isFinite,
              (minimumFrequencyHz...maximumFrequencyHz).contains(frequencyHz),
              supportedPhonRange.contains(referencePhon),
              supportedPhonRange.contains(targetPhon) else {
            return nil
        }
        let reference = contour(loudnessPhon: referencePhon)
        let target = contour(loudnessPhon: targetPhon)
        guard reference.count == parameters.count,
              target.count == parameters.count else { return nil }
        let referenceShape = interpolate(reference, at: frequencyHz) - referencePhon
        let targetShape = interpolate(target, at: frequencyHz) - targetPhon
        let difference = targetShape - referenceShape
        return difference.isFinite ? difference : nil
    }

    /// ISO 226:2023 gives a 20–90 phon limit for 20–4 kHz and 20–80 phon for
    /// 5–12.5 kHz.  The formula can calculate 90–100 phon in a limited,
    /// informative region, but that is not equivalent to normative evidence.
    public static func informativeUpperPhon(for frequencyHz: Double) -> Double? {
        guard (minimumFrequencyHz...maximumFrequencyHz).contains(frequencyHz) else {
            return nil
        }
        return frequencyHz >= 5_000 ? 80 : 90
    }

    public static func isWithinNominalRange(
        frequencyHz: Double,
        loudnessPhon: Double
    ) -> Bool {
        guard let upper = informativeUpperPhon(for: frequencyHz) else { return false }
        return (20...upper).contains(loudnessPhon)
    }

    private static func formulaOne(
        row: ISO2262023Parameter,
        loudnessPhon: Double
    ) -> Double? {
        let loudnessTerm = pow(
            10,
            referenceAlpha * loudnessPhon / 10
        )
        let referenceThresholdTerm = pow(
            10,
            referenceAlpha * referenceThresholdDB / 10
        )
        let hearingTerm = pow(
            10,
            row.alpha * (row.hearingThresholdDB + row.loudnessTransferDB) / 10
        )
        let pressureTerm = pow(
            referencePressureRatioSquared,
            referenceAlpha - row.alpha
        )
        let inside = pressureTerm * (loudnessTerm - referenceThresholdTerm)
            + hearingTerm
        guard inside.isFinite, inside > 0, row.alpha > 0 else { return nil }
        let level = 10 / row.alpha * log10(inside)
            - row.loudnessTransferDB
        return level.isFinite ? level : nil
    }

    private static func interpolate(
        _ points: [ISO2262023ContourPoint],
        at frequencyHz: Double
    ) -> Double {
        guard let first = points.first, let last = points.last else { return .nan }
        if frequencyHz <= first.frequencyHz {
            return first.soundPressureLevelDB
        }
        if frequencyHz >= last.frequencyHz {
            return last.soundPressureLevelDB
        }
        guard let upperIndex = points.firstIndex(where: {
            $0.frequencyHz >= frequencyHz
        }), upperIndex > 0 else {
            return .nan
        }
        let lower = points[upperIndex - 1]
        let upper = points[upperIndex]
        let ratio = log(frequencyHz / lower.frequencyHz)
            / log(upper.frequencyHz / lower.frequencyHz)
        return lower.soundPressureLevelDB
            + ratio * (upper.soundPressureLevelDB - lower.soundPressureLevelDB)
    }
}
