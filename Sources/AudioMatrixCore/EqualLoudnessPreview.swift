import Foundation

public struct EqualLoudnessPreviewPoint: Equatable, Sendable {
    public let frequencyHz: Double
    public let compensationDecibels: Double

    public init(frequencyHz: Double, compensationDecibels: Double) {
        self.frequencyHz = frequencyHz
        self.compensationDecibels = compensationDecibels
    }
}

public enum EqualLoudnessCurveModel: String, Codable, Equatable, Sendable {
    case iso226_2023
    case boundedApproximation
}

/// Design-time loudness compensation settings. It is deliberately explicit:
/// lowering Router Master never silently changes realtime gain. The setting is
/// consumed only when the user asks the offline FIR optimizer to include it in
/// the target curve.
public struct EqualLoudnessCompensationConfiguration: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var referencePhon: Double
    public var targetPhon: Double
    public var maximumBassBoostDB: Double
    public var maximumTrebleBoostDB: Double
    public var curveModel: EqualLoudnessCurveModel

    public init(
        enabled: Bool = true,
        referencePhon: Double = 80,
        targetPhon: Double = 65,
        maximumBassBoostDB: Double = 10,
        maximumTrebleBoostDB: Double = 3,
        curveModel: EqualLoudnessCurveModel = .iso226_2023
    ) {
        self.enabled = enabled
        self.referencePhon = referencePhon
        self.targetPhon = targetPhon
        self.maximumBassBoostDB = maximumBassBoostDB
        self.maximumTrebleBoostDB = maximumTrebleBoostDB
        self.curveModel = curveModel
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case referencePhon
        case targetPhon
        case maximumBassBoostDB
        case maximumTrebleBoostDB
        case curveModel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        referencePhon = try container.decodeIfPresent(Double.self, forKey: .referencePhon) ?? 80
        targetPhon = try container.decodeIfPresent(Double.self, forKey: .targetPhon) ?? 65
        maximumBassBoostDB = try container.decodeIfPresent(Double.self, forKey: .maximumBassBoostDB) ?? 10
        maximumTrebleBoostDB = try container.decodeIfPresent(Double.self, forKey: .maximumTrebleBoostDB) ?? 3
        curveModel = try container.decodeIfPresent(EqualLoudnessCurveModel.self, forKey: .curveModel)
            ?? .iso226_2023
    }

    public var isValid: Bool {
        referencePhon.isFinite && (20...100).contains(referencePhon)
            && targetPhon.isFinite && (20...100).contains(targetPhon)
            && maximumBassBoostDB.isFinite && (0...12).contains(maximumBassBoostDB)
            && maximumTrebleBoostDB.isFinite && (0...6).contains(maximumTrebleBoostDB)
    }
}

/// A bounded ISO 226:2023 profile generator shared by offline FIR design and
/// the realtime loudness stage. The realtime DSP path is implemented separately
/// in the Accelerate-backed C layer; this model only creates the bounded target
/// curve. The legacy approximation remains available for old experiments and
/// comparisons.
public enum EqualLoudnessPreviewModel {
    public static let frequenciesHz: [Double] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250,
        315, 400, 500, 630, 800, 1_000, 1_250, 1_600, 2_000, 2_500,
        3_150, 4_000, 5_000, 6_300, 8_000, 10_000, 12_500, 16_000, 20_000
    ]

    public static func profile(
        referencePhon: Double,
        targetPhon: Double,
        maximumBassBoostDecibels: Double,
        maximumTrebleBoostDecibels: Double
    ) -> [EqualLoudnessPreviewPoint] {
        profile(configuration: .init(
            referencePhon: referencePhon,
            targetPhon: targetPhon,
            maximumBassBoostDB: maximumBassBoostDecibels,
            maximumTrebleBoostDB: maximumTrebleBoostDecibels
        ))
    }

    public static func profile(
        configuration: EqualLoudnessCompensationConfiguration
    ) -> [EqualLoudnessPreviewPoint] {
        guard configuration.enabled, configuration.isValid else {
            return frequenciesHz.map {
                .init(frequencyHz: $0, compensationDecibels: 0)
            }
        }
        if configuration.curveModel == .boundedApproximation {
            return boundedApproximationProfile(configuration: configuration)
        }

        let safeReference = min(100, max(20, configuration.referencePhon))
        let safeTarget = min(safeReference, max(20, configuration.targetPhon))
        let referenceContour = ISO2262023.contour(loudnessPhon: safeReference)
        let targetContour = ISO2262023.contour(loudnessPhon: safeTarget)
        guard referenceContour.count == ISO2262023.parameters.count,
              targetContour.count == ISO2262023.parameters.count else {
            return frequenciesHz.map {
                .init(frequencyHz: $0, compensationDecibels: 0)
            }
        }
        let standardPoints = zip(referenceContour, targetContour).map { reference, target in
            EqualLoudnessPreviewPoint(
                frequencyHz: reference.frequencyHz,
                compensationDecibels: (target.soundPressureLevelDB - safeTarget)
                    - (reference.soundPressureLevelDB - safeReference)
            )
        }
        let bassMaximum = min(12, max(0, configuration.maximumBassBoostDB))
        let trebleMaximum = min(6, max(0, configuration.maximumTrebleBoostDB))
        return frequenciesHz.map { frequency in
            // ISO 226 ends at 12.5 kHz.  The chart keeps the historical
            // 16/20 kHz points by holding the last standard shape value, and
            // the UI labels this as an extension rather than ISO data.
            let standardFrequency = min(
                ISO2262023.maximumFrequencyHz,
                max(ISO2262023.minimumFrequencyHz, frequency)
            )
            let raw = interpolate(standardPoints, at: standardFrequency)
            let value = applyCeilings(
                raw,
                frequencyHz: frequency,
                maximumBassBoostDB: bassMaximum,
                maximumTrebleBoostDB: trebleMaximum
            )
            return EqualLoudnessPreviewPoint(
                frequencyHz: frequency,
                compensationDecibels: value
            )
        }
    }

    /// Adds the relative compensation to an existing DRC target curve. The
    /// 1 kHz anchor remains the base curve's value, so this is a target change,
    /// not a broadband gain change.
    public static func targetCurve(
        base: DRCTargetCurve,
        configuration: EqualLoudnessCompensationConfiguration
    ) -> DRCTargetCurve {
        let profile = profile(configuration: configuration)
        let compensation = Dictionary(
            profile.map {
                ($0.frequencyHz, $0.compensationDecibels)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let frequencies = Set(base.points.map(\.frequencyHz) + frequenciesHz).sorted()
        return .init(points: frequencies.map { frequency in
            let value = compensation[frequency]
                ?? interpolate(profile, at: frequency)
            return .init(
                frequencyHz: frequency,
                gainDB: base.gainDB(at: frequency) + value
            )
        })
    }

    public static func targetPhon(
        referencePhon: Double,
        masterAttenuationDB: Double
    ) -> Double {
        min(
            min(100, max(20, referencePhon)),
            max(20, referencePhon + masterAttenuationDB)
        )
    }

    public static func safePreampDecibels(for points: [EqualLoudnessPreviewPoint]) -> Double {
        -max(0, points.map(\.compensationDecibels).max() ?? 0)
    }

    private static func rawCompensation(
        frequencyHz: Double,
        bassMaximum: Double,
        trebleMaximum: Double
    ) -> Double {
        let frequency = min(20_000, max(20, frequencyHz))
        let bassWeight = 1 / (1 + pow(frequency / 110, 1.55))
        let trebleWeight = 1 / (1 + pow(4_500 / frequency, 2.2))
        return bassMaximum * bassWeight + trebleMaximum * trebleWeight
    }

    private static func boundedApproximationProfile(
        configuration: EqualLoudnessCompensationConfiguration
    ) -> [EqualLoudnessPreviewPoint] {
        let safeReference = min(100, max(20, configuration.referencePhon))
        let safeTarget = min(safeReference, max(20, configuration.targetPhon))
        let strength = min(1, max(0, (safeReference - safeTarget) / 40))
        let bassMaximum = min(12, max(0, configuration.maximumBassBoostDB)) * strength
        let trebleMaximum = min(6, max(0, configuration.maximumTrebleBoostDB)) * strength
        let reference = rawCompensation(
            frequencyHz: 1_000,
            bassMaximum: bassMaximum,
            trebleMaximum: trebleMaximum
        )
        return frequenciesHz.map { frequency in
            let value = rawCompensation(
                frequencyHz: frequency,
                bassMaximum: bassMaximum,
                trebleMaximum: trebleMaximum
            ) - reference
            return EqualLoudnessPreviewPoint(
                frequencyHz: frequency,
                compensationDecibels: min(12, max(-12, value))
            )
        }
    }

    private static func applyCeilings(
        _ value: Double,
        frequencyHz: Double,
        maximumBassBoostDB: Double,
        maximumTrebleBoostDB: Double
    ) -> Double {
        var bounded = value
        if bounded > 0, frequencyHz <= 125 {
            bounded = min(bounded, maximumBassBoostDB)
        } else if bounded > 0, frequencyHz >= 4_000 {
            bounded = min(bounded, maximumTrebleBoostDB)
        }
        return min(12, max(-12, bounded))
    }

    private static func interpolate(
        _ points: [EqualLoudnessPreviewPoint],
        at frequencyHz: Double
    ) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if frequencyHz <= first.frequencyHz { return first.compensationDecibels }
        if frequencyHz >= last.frequencyHz { return last.compensationDecibels }
        guard let upper = points.firstIndex(where: { $0.frequencyHz >= frequencyHz }),
              upper > 0 else { return 0 }
        let lower = points[upper - 1]
        let higher = points[upper]
        let ratio = log(frequencyHz / lower.frequencyHz)
            / log(higher.frequencyHz / lower.frequencyHz)
        return lower.compensationDecibels
            + ratio * (higher.compensationDecibels - lower.compensationDecibels)
    }
}
