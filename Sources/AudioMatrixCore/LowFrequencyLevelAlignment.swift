import Foundation

/// A direct-speaker level pair. Both tones share a nominal generator level;
/// the low-frequency tone is attenuated before it is emitted.
public struct LowFrequencyLevelPair: Codable, Equatable, Sendable {
    public let id: UUID
    public let referenceChannelID: String
    public let lowChannelID: String
    public let nominalSignalDBFS: Double
    public let baseAttenuationDB: Double

    public init(referenceChannelID: String, lowChannelID: String,
                nominalSignalDBFS: Double, baseAttenuationDB: Double) {
        self.id = UUID()
        self.referenceChannelID = referenceChannelID
        self.lowChannelID = lowChannelID
        self.nominalSignalDBFS = nominalSignalDBFS
        self.baseAttenuationDB = baseAttenuationDB
    }
}

public struct LowFrequencyLevelAlignment: Codable, Equatable, Sendable {
    public static let baseRange: ClosedRange<Double> = -60...0
    public static let defaultProbeAttenuationDB = -54.0
    public static let fineRange: ClosedRange<Double> = -6...6
    public static let minimumFinalGainDB = -114.0 // legacy -48 plus -60 base and -6 fine

    public let pair: LowFrequencyLevelPair
    public let referenceMicDBFS: Double
    public let lowMicDBFS: Double
    public let referenceTrimDB: Double
    public let fineAdjustmentDB: Double

    public var attenuationDB: Double { pair.baseAttenuationDB + fineAdjustmentDB }

    public var canApply: Bool {
        let expectedFineDB = referenceMicDBFS + referenceTrimDB - lowMicDBFS
        return !pair.referenceChannelID.isEmpty && pair.referenceChannelID != pair.lowChannelID
            && (-60 ... -20).contains(pair.nominalSignalDBFS)
            && Self.baseRange.contains(pair.baseAttenuationDB)
            && referenceMicDBFS.isFinite && lowMicDBFS.isFinite
            && (-48...0).contains(referenceTrimDB)
            && abs(expectedFineDB - fineAdjustmentDB) < 0.000_001
            && Self.fineRange.contains(fineAdjustmentDB)
            && (-66...0).contains(attenuationDB)
    }

    /// The legacy trim floor is applied first. Preserve the speaker alignment
    /// as an independent attenuation in the same final DSP gain snapshot.
    public static func applying(_ alignmentDB: Double?, toLegacyTrimDB trimDB: Double) -> Double {
        trimDB + (alignmentDB ?? 0)
    }

    public static func estimate(pair: LowFrequencyLevelPair,
                                referenceMicDBFS: Double, lowMicDBFS: Double,
                                referenceTrimDB: Double) -> Self {
        .init(pair: pair, referenceMicDBFS: referenceMicDBFS, lowMicDBFS: lowMicDBFS,
              referenceTrimDB: referenceTrimDB,
              fineAdjustmentDB: referenceMicDBFS + referenceTrimDB - lowMicDBFS)
    }
}
