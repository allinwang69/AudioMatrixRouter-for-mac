import Foundation

public enum DolbyLFEHeadroomMode: String, CaseIterable, Codable, Sendable {
    case fullAlignment
    case lfePeakLimited
    public var title: String {
        switch self {
        case .fullAlignment: return L("完整 +10 · 限制 Master 上限", "Full +10 · Limit Master Ceiling")
        case .lfePeakLimited: return L("LFE 峰值限制 · Master 可提高", "LFE Peak-Limited · Higher Master Allowed")
        }
    }
}

/// LFE format-gain validation and explicit headroom policy. Legacy common
/// reserve helpers remain only for migration and regression fixtures; normal
/// playback uses a Master ceiling or a protected LFE-only positive gain.
public enum DolbyLFEGainPolicy {
    public static let alignmentDB = 10.0

    /// Do not credit FIR pre-trim: it already pays for FIR boost.
    public static func masterUpperLimitDB(staticLFETrimDB: [Double]) -> Double {
        guard !staticLFETrimDB.isEmpty,
              staticLFETrimDB.allSatisfy({ $0.isFinite && (-48...0).contains($0) }) else { return -10 }
        return min(0, -alignmentDB - (staticLFETrimDB.max() ?? 0))
    }

    public static func playbackLinearGains(decibels: [Double], lfeModes: [UInt32]) -> [Float]? {
        guard !decibels.isEmpty, decibels.count == lfeModes.count else { return nil }
        var result: [Float] = []
        for (db, mode) in zip(decibels, lfeModes) {
            guard mode <= 2, db.isFinite, db >= LowFrequencyLevelAlignment.minimumFinalGainDB,
                  db <= (mode == 2 ? alignmentDB : 0) else { return nil }
            result.append(Float(pow(10, db / 20)))
        }
        return result
    }

    public static func eligibleSourceInputs(
        gains: [Float],
        inputCount: Int,
        outputRoles: [CalibrationChannelRole]
    ) -> [Int]? {
        guard inputCount > 0, !outputRoles.isEmpty,
              gains.count == inputCount * outputRoles.count else { return nil }
        let lfeOutputs = outputRoles.indices.filter { output in
            outputRoles[output] == .lfe
                && (0..<inputCount).contains { input in
                    abs(gains[output * inputCount + input]) > 0.001
                }
        }
        guard !lfeOutputs.isEmpty else { return nil }
        let sourceInputs = (0..<inputCount).filter { input in
            lfeOutputs.contains { output in
                abs(gains[output * inputCount + input]) > 0.001
            }
        }
        guard !sourceInputs.isEmpty else { return nil }
        for output in outputRoles.indices {
            if !lfeOutputs.contains(output) {
                for source in sourceInputs
                where abs(gains[output * inputCount + source]) > 0.001 {
                    return nil
                }
            }
        }
        return sourceInputs
    }

    public static func commonReserveDB(lfeBaseTrimDB: [Double]) -> Double? {
        guard !lfeBaseTrimDB.isEmpty,
              lfeBaseTrimDB.allSatisfy({ $0.isFinite && (-48...0).contains($0) }) else {
            return nil
        }
        return max(0, alignmentDB + (lfeBaseTrimDB.max() ?? 0))
    }

    /// Exact scalar form of commonReserveDB for a moving Router Master
    /// preview. `staticMaximumBaseTrimDB` is the maximum LFE base trim with
    /// Master excluded. Because clamping is monotonic, the maximum of all
    /// per-output clamped trims is the clamp of this one maximum.
    public static func commonReserveDBForMasterPreview(
        masterDB: Double,
        staticMaximumBaseTrimDB: Double
    ) -> Double? {
        guard masterDB.isFinite, (-48...0).contains(masterDB),
              staticMaximumBaseTrimDB.isFinite,
              (-48...0).contains(staticMaximumBaseTrimDB) else {
            return nil
        }
        let lfeBaseTrim = max(-48, min(0, staticMaximumBaseTrimDB + masterDB))
        return max(0, alignmentDB + lfeBaseTrim)
    }

    public static func outputTrimDB(
        baseTrimDB: Double,
        commonReserveDB: Double,
        isLFE: Bool
    ) -> Double? {
        guard baseTrimDB.isFinite, (-48...0).contains(baseTrimDB),
              commonReserveDB.isFinite, (0...alignmentDB).contains(commonReserveDB) else {
            return nil
        }
        let value = baseTrimDB - commonReserveDB + (isLFE ? alignmentDB : 0)
        guard value <= 0.000_001 else { return nil }
        return max(-48, min(0, value))
    }
}
