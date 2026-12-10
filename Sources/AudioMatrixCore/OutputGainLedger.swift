import Foundation

/// Ownership metadata, not another audio gain. Nil on a legacy design means
/// unknown, never proof that ISO was absent from its saved target curve.
public enum DRCTonalTargetOwnership: String, Codable, Sendable {
    case roomCorrectionOnly
    case bakedStaticISO
}

public enum StaticDRCISOPolicy {
    public static let archived = true
    public static var explanation: String {
        L(
            "靜態 DRC ISO 已封存；新 FIR 不烘焙 ISO。等響度由 Loudness 即時處理；舊 bank 保留原曲線與資料。",
            "Static DRC ISO is archived; new FIR filters do not bake in ISO curves. Equal-loudness is handled live by Loudness; legacy banks retain their original curves and data."
        )
    }
}

public struct FIRGainLedgerReference: Codable, Equatable, Sendable {
    public var bankID: UUID
    public var filterID: FIRFilterID?
    public var state: String
    public var preTrimDB: Double
    public var dryReferenceDB: Double
    public init(bankID: UUID, filterID: FIRFilterID?, state: String,
                preTrimDB: Double, dryReferenceDB: Double) {
        self.bankID = bankID; self.filterID = filterID; self.state = state
        self.preTrimDB = preTrimDB; self.dryReferenceDB = dryReferenceDB
    }
}

/// One per-output accounting receipt for design and inspection. This must
/// never be sent as an additional DSP gain. finalOutputTrimDB is the actual
/// clamped snapshot target, including eligible Dolby format gain exactly once.
/// Current/rollback FIR pre-trims are listed, NOT credited to a replacement FIR.
public struct OutputGainLedger: Codable, Equatable, Sendable {
    public var output: Int
    public var masterDB: Double
    public var calibrationDB: Double
    public var nightDB: Double
    public var subSafetyDB: Double
    public var dolbyDB: Double
    public var dolbyMode: DolbyLFEHeadroomMode
    public var finalOutputTrimDB: Double
    public var matrixAbsoluteGainSum: Double
    /// Worst budget retained for old/new/backend-switch Loudness paths.
    public var loudnessPeakBudgetDB: Double
    public var firReferences: [FIRGainLedgerReference]
    /// Descriptive stage-owned attenuation, never added to finalOutputTrimDB.
    public var bassPreTrimDB: Double?
    public var bassLFEFormatGainDB: Double?
    public var lowFrequencyAlignmentDB: Double?
    /// Combined routed Matrix and unattenuated Bass peak estimate.
    public var integratedBassPeakBound: Double?

    public init(output: Int, masterDB: Double, calibrationDB: Double, nightDB: Double,
                subSafetyDB: Double, dolbyDB: Double, dolbyMode: DolbyLFEHeadroomMode,
                finalOutputTrimDB: Double, matrixAbsoluteGainSum: Double,
                loudnessPeakBudgetDB: Double, firReferences: [FIRGainLedgerReference] = [],
                bassPreTrimDB: Double? = nil, bassLFEFormatGainDB: Double? = nil,
                lowFrequencyAlignmentDB: Double? = nil, integratedBassPeakBound: Double? = nil) {
        self.output = output; self.masterDB = masterDB; self.calibrationDB = calibrationDB
        self.nightDB = nightDB; self.subSafetyDB = subSafetyDB; self.dolbyDB = dolbyDB
        self.dolbyMode = dolbyMode; self.finalOutputTrimDB = finalOutputTrimDB
        self.matrixAbsoluteGainSum = matrixAbsoluteGainSum
        self.loudnessPeakBudgetDB = loudnessPeakBudgetDB; self.firReferences = firReferences
        self.bassPreTrimDB = bassPreTrimDB; self.bassLFEFormatGainDB = bassLFEFormatGainDB
        self.lowFrequencyAlignmentDB = lowFrequencyAlignmentDB
        self.integratedBassPeakBound = integratedBassPeakBound
    }

    public var isValid: Bool {
        output >= 0 && [masterDB, calibrationDB, nightDB, subSafetyDB].allSatisfy {
            $0.isFinite && (-48...0).contains($0)
        } && dolbyDB.isFinite && (dolbyDB == 0 || dolbyDB == 10)
            && finalOutputTrimDB.isFinite && (LowFrequencyLevelAlignment.minimumFinalGainDB...10).contains(finalOutputTrimDB)
            && (lowFrequencyAlignmentDB.map { (-66...0).contains($0) } ?? true)
            && matrixAbsoluteGainSum.isFinite && matrixAbsoluteGainSum > 0
            && loudnessPeakBudgetDB.isFinite && loudnessPeakBudgetDB >= 0
            && (bassPreTrimDB.map { $0.isFinite && (-96...0).contains($0) } ?? true)
            && (bassLFEFormatGainDB.map { $0 == 0 || $0 == 10 } ?? true)
            && (integratedBassPeakBound.map { $0.isFinite && $0 > 0 } ?? true)
            && firReferences.allSatisfy {
                $0.preTrimDB.isFinite && (-24...0).contains($0.preTrimDB)
                    && $0.dryReferenceDB.isFinite && (-24...0).contains($0.dryReferenceDB)
            }
    }

    public func designBudget(requestedMaximumBoostDB: Double,
                             reservedSafetyDB: Double = 1) -> DRCHeadroomBudget? {
        guard isValid else { return nil }
        return DRCHeadroomPlanner.evaluate(
            routerMasterAttenuationDB: masterDB, nightAttenuationDB: nightDB,
            lowFrequencySafetyAttenuationDB: subSafetyDB,
            outputCalibrationAttenuationDB: calibrationDB,
            matrixAbsoluteGainSum: integratedBassPeakBound ?? matrixAbsoluteGainSum, reservedSafetyDB: reservedSafetyDB,
            requestedMaximumBoostDB: requestedMaximumBoostDB,
            finalOutputTrimDB: finalOutputTrimDB,
            loudnessPeakBudgetDB: loudnessPeakBudgetDB, dolbyFormatGainDB: dolbyDB
        )
    }

    public var summary: String {
        String(format: L(
                   "OUT%d · Final %+.2f dB（M %+.1f / Cal %+.1f / Night %+.1f / SUB %+.1f / Dolby %+.1f）· Matrix Σ %.3f · Loudness peak budget +%.2f dB",
                   "OUT%d · Final %+.2f dB (M %+.1f / Cal %+.1f / Night %+.1f / SUB %+.1f / Dolby %+.1f) · Matrix Σ %.3f · Loudness peak budget +%.2f dB"
               ),
               output + 1, finalOutputTrimDB, masterDB, calibrationDB, nightDB,
               subSafetyDB, dolbyDB, matrixAbsoluteGainSum, loudnessPeakBudgetDB)
        + (lowFrequencyAlignmentDB.map { String(format: L(" · 低頻配對 %+.2f dB（已計入 Final）", " · LF Alignment %+.2f dB (included in Final)"), $0) } ?? "")
        + (bassPreTrimDB.map { String(format: L(" · Bass stage %+.2f dB（不重扣）", " · Bass stage %+.2f dB (not double-deducted)"), $0) } ?? "")
        + (integratedBassPeakBound.map { String(format: L(" · Matrix＋Bass 峰值估算 %+.2f dBFS", " · Matrix + Bass peak estimate %+.2f dBFS"), 20 * log10($0)) } ?? "")
        + (bassLFEFormatGainDB.map { String(format: L(" · Bass LFE／比較支路 +%.0f dB", " · Bass LFE / compare branch +%.0f dB"), $0) } ?? "")
    }
}
