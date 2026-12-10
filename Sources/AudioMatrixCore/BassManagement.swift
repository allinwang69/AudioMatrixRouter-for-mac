import Foundation

/// The first bass-management checkpoint models the crossover policy without
/// changing the live graph. Keeping the order explicit avoids silently mixing
/// an LFE content bus with a physical subwoofer output.
public enum BassManagementCrossoverOrder: Int, Codable, CaseIterable, Identifiable, Sendable {
    case linkwitzRiley2 = 2
    case linkwitzRiley4 = 4

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .linkwitzRiley2: return "LR2 · 12 dB/oct"
        case .linkwitzRiley4: return "LR4 · 24 dB/oct"
        }
    }
}

public struct BassManagementConfiguration: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var crossoverFrequencyHz: Double
    public var mainHighPassOrder: BassManagementCrossoverOrder
    public var subLowPassOrder: BassManagementCrossoverOrder
    public var redirectMainBassToSubwoofer: Bool
    public var routeLFEToPhysicalSubwoofer: Bool
    public var subGainDB: Double
    public var lfeGainDB: Double
    public var subDelayMilliseconds: Double
    public var subPolarityInverted: Bool

    public init(
        enabled: Bool = false,
        crossoverFrequencyHz: Double = 80,
        mainHighPassOrder: BassManagementCrossoverOrder = .linkwitzRiley4,
        subLowPassOrder: BassManagementCrossoverOrder = .linkwitzRiley4,
        redirectMainBassToSubwoofer: Bool = false,
        routeLFEToPhysicalSubwoofer: Bool = true,
        subGainDB: Double = 0,
        lfeGainDB: Double = 0,
        subDelayMilliseconds: Double = 0,
        subPolarityInverted: Bool = false
    ) {
        self.enabled = enabled
        self.crossoverFrequencyHz = crossoverFrequencyHz
        self.mainHighPassOrder = mainHighPassOrder
        self.subLowPassOrder = subLowPassOrder
        self.redirectMainBassToSubwoofer = redirectMainBassToSubwoofer
        self.routeLFEToPhysicalSubwoofer = routeLFEToPhysicalSubwoofer
        self.subGainDB = subGainDB
        self.lfeGainDB = lfeGainDB
        self.subDelayMilliseconds = subDelayMilliseconds
        self.subPolarityInverted = subPolarityInverted
    }

    public var isValid: Bool {
        crossoverFrequencyHz.isFinite && (30...200).contains(crossoverFrequencyHz)
            && subGainDB.isFinite && (-24...12).contains(subGainDB)
            && lfeGainDB.isFinite && (-24...12).contains(lfeGainDB)
            && subDelayMilliseconds.isFinite && (0...50).contains(subDelayMilliseconds)
    }

    public var normalized: BassManagementConfiguration {
        var copy = self
        copy.crossoverFrequencyHz = min(
            200,
            max(30, crossoverFrequencyHz.isFinite ? crossoverFrequencyHz : 80)
        )
        copy.subGainDB = min(12, max(-24, subGainDB.isFinite ? subGainDB : 0))
        copy.lfeGainDB = min(12, max(-24, lfeGainDB.isFinite ? lfeGainDB : 0))
        copy.subDelayMilliseconds = min(
            50,
            max(0, subDelayMilliseconds.isFinite ? subDelayMilliseconds : 0)
        )
        return copy
    }
}

public struct BassManagementResponsePoint: Equatable, Sendable {
    public let frequencyHz: Double
    public let mainPathDB: Double
    public let subPathDB: Double
    public let lfePathDB: Double
    public let combinedMainSubDB: Double

    public init(
        frequencyHz: Double,
        mainPathDB: Double,
        subPathDB: Double,
        lfePathDB: Double,
        combinedMainSubDB: Double
    ) {
        self.frequencyHz = frequencyHz
        self.mainPathDB = mainPathDB
        self.subPathDB = subPathDB
        self.lfePathDB = lfePathDB
        self.combinedMainSubDB = combinedMainSubDB
    }
}

/// Magnitude-only crossover preview for the 0.14 control-plane checkpoint.
/// It intentionally does not claim phase alignment or implement realtime DSP.
public enum BassManagementDesigner {
    public static func response(
        configuration: BassManagementConfiguration,
        frequenciesHz: [Double] = defaultFrequenciesHz
    ) -> [BassManagementResponsePoint] {
        let safe = configuration.normalized
        return frequenciesHz.compactMap { frequency in
            guard frequency.isFinite, frequency > 0 else { return nil }
            let mainPath = safe.enabled && safe.redirectMainBassToSubwoofer
                ? highPassDB(
                    frequencyHz: frequency,
                    crossoverHz: safe.crossoverFrequencyHz,
                    order: safe.mainHighPassOrder
                )
                : 0
            let subPath = safe.enabled
                && (safe.redirectMainBassToSubwoofer || safe.routeLFEToPhysicalSubwoofer)
                ? lowPassDB(
                    frequencyHz: frequency,
                    crossoverHz: safe.crossoverFrequencyHz,
                    order: safe.subLowPassOrder
                ) + safe.subGainDB
                : -120
            let lfePath = safe.enabled && safe.routeLFEToPhysicalSubwoofer
                ? lowPassDB(
                    frequencyHz: frequency,
                    crossoverHz: safe.crossoverFrequencyHz,
                    order: safe.subLowPassOrder
                ) + safe.lfeGainDB
                : -120
            let combined = safe.enabled && safe.redirectMainBassToSubwoofer
                ? sumDecibels(mainPath, subPath)
                : -120
            return .init(
                frequencyHz: frequency,
                mainPathDB: mainPath,
                subPathDB: subPath,
                lfePathDB: lfePath,
                combinedMainSubDB: combined
            )
        }
    }

    public static let defaultFrequenciesHz: [Double] = (0..<160).map { index in
        // A compact logarithmic display grid is enough for the preview and
        // avoids allocating a large response array in the UI.
        20 * pow(1_000, Double(index) / 159)
    }

    public static func lowPassDB(
        frequencyHz: Double,
        crossoverHz: Double,
        order: BassManagementCrossoverOrder
    ) -> Double {
        let ratio = max(1.0e-9, frequencyHz / max(1.0e-9, crossoverHz))
        return decibels(fromLinear: 1 / (1 + pow(ratio, Double(order.rawValue))))
    }

    public static func highPassDB(
        frequencyHz: Double,
        crossoverHz: Double,
        order: BassManagementCrossoverOrder
    ) -> Double {
        let ratio = max(1.0e-9, crossoverHz / max(1.0e-9, frequencyHz))
        return decibels(fromLinear: 1 / (1 + pow(ratio, Double(order.rawValue))))
    }

    private static func sumDecibels(_ first: Double, _ second: Double) -> Double {
        let firstLinear = pow(10, first / 20)
        let secondLinear = pow(10, second / 20)
        return decibels(fromLinear: firstLinear + secondLinear)
    }

    private static func decibels(fromLinear value: Double) -> Double {
        guard value.isFinite, value > 0 else { return -120 }
        return max(-120, 20 * log10(value))
    }
}
