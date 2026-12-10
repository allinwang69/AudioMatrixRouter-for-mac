import Foundation

extension LFEInBandCalibration {
    public static func validAlignmentBands(_ frequencies: [Double]) -> Bool {
        frequencies.count >= minimumUsableBands && frequencies == frequencies.sorted()
            && Set(frequencies).count == frequencies.count
            && frequencies.allSatisfy { bandCenters.contains($0) }
    }

    /// The next take must retain every declared comparison band. SNR can
    /// reject a take; it must never silently redefine the level being fitted.
    static func fixedBandAdjustment(report: Report, subCeilingDB: Double) -> AutomaticAdjustment? {
        guard report.alignmentSelectionIsValid else { return nil }
        let selected = report.alignmentBands
        if selected.contains(where: { $0.lowUsable != true }) {
            guard selected.contains(where: { ($0.lowMinimumSNRDB ?? .infinity) < minimumSNRDB }),
                  selected.allSatisfy({ ($0.lowRepeatSpreadDB ?? .infinity) <= maximumRepeatSpreadDB }),
                  report.trialTrimDB < subCeilingDB else { return nil }
            return .init(referenceBoostDB: report.effectiveReferenceProbeBoostDB,
                trialTrimDB: min(subCeilingDB, report.trialTrimDB + 3),
                reason: L("固定頻帶的 LFE 訊噪比不足，在原 SUB 上限內增加最多 3 dB；保留所有比較頻帶。", "Insufficient LFE SNR in fixed bands; increasing by up to 3 dB within the current SUB ceiling while retaining all comparison bands."))
        }
        if selected.contains(where: { $0.referenceUsable != true }) {
            let limit = maximumReferenceBoostDB(trimDB: report.referenceTrimDB)
            guard selected.contains(where: { ($0.referenceMinimumSNRDB ?? .infinity) < minimumSNRDB }),
                  selected.allSatisfy({ ($0.referenceRepeatSpreadDB ?? .infinity) <= maximumRepeatSpreadDB }),
                  report.effectiveReferenceProbeBoostDB < limit else { return nil }
            return .init(referenceBoostDB: min(limit, report.effectiveReferenceProbeBoostDB + 3),
                trialTrimDB: report.trialTrimDB,
                reason: L("固定頻帶的中置訊噪比不足，測試增量增加最多 3 dB；不加入其他頻帶。", "Insufficient Center SNR in fixed bands; increasing probe boost by up to 3 dB without adding other bands."))
        }
        guard report.alignmentQualityPassed, report.shapeWithinTolerance == true,
              let fine = report.fineAdjustmentDB, let target = report.recommendedTrimDB,
              target <= subCeilingDB, abs(fine) > LowFrequencyLevelAlignment.fineRange.upperBound else { return nil }
        let step = min(6, max(-6, fine))
        let next = min(subCeilingDB, max(trialTrimRange.lowerBound, report.trialTrimDB + step))
        let actualStep = next - report.trialTrimDB
        guard abs(actualStep) > 0.001,
              selected.allSatisfy({ ($0.lowMinimumSNRDB ?? -.infinity) + actualStep >= minimumSNRDB }) else { return nil }
        return .init(referenceBoostDB: report.effectiveReferenceProbeBoostDB, trialTrimDB: next,
            reason: L("以相同固定頻帶調整 LFE 試測衰減，最多 6 dB；預估每個頻帶仍達訊噪比門檻。", "Adjusting LFE trial attenuation by up to 6 dB using the same fixed bands; all bands are projected to remain above the SNR threshold."))
    }
}

extension LFEInBandCalibration.Report {
    public func sameCapturedData(as other: Self) -> Bool {
        var a = self, b = other
        a.applicationReferenceTrimDB = nil; b.applicationReferenceTrimDB = nil
        return a == b
    }
    public var alignmentSelectionIsValid: Bool {
        alignmentBandCenters.map { LFEInBandCalibration.validAlignmentBands($0) } ?? true
    }
    public var alignmentBands: [LFEInBandCalibration.Band] {
        guard let selected = alignmentBandCenters else { return usableBands }
        return bands.filter { selected.contains($0.frequencyHz) }
    }
    public var alignmentQualityPassed: Bool {
        guard alignmentSelectionIsValid else { return false }
        let selected = alignmentBands
        return selected.count >= LFEInBandCalibration.minimumUsableBands
            && (alignmentBandCenters.map { selected.count == $0.count } ?? true)
            && selected.allSatisfy { $0.usable && $0.deltaDB.isFinite }
    }
    public var calculationBands: [LFEInBandCalibration.Band] {
        alignmentQualityPassed ? alignmentBands : []
    }
    public func includesInAlignment(_ frequency: Double) -> Bool {
        alignmentBandCenters?.contains(frequency) ?? usableBands.contains { $0.frequencyHz == frequency }
    }
    public var maximumShapeResidualDB: Double? {
        guard let fine = fineAdjustmentDB else { return nil }
        return calculationBands.map { abs($0.deltaDB + fine) }.max()
    }
    public var shapeWithinTolerance: Bool? {
        maximumShapeResidualDB.map { $0 <= LFEInBandCalibration.maximumResidualDB }
    }
    public var alignmentBandLabel: String {
        let frequencies = alignmentBandCenters ?? calculationBands.map(\.frequencyHz)
        return frequencies.map { String(format: "%g", $0) }.joined(separator: L("、", ", ")) + " Hz"
    }

    var fixedAlignmentGuidance: String {
        guard alignmentSelectionIsValid else { return L("固定配平頻帶設定無效，請選擇至少三個不同的量測頻帶。", "Invalid fixed alignment band selection; choose at least three distinct measurement bands.") }
        if !alignmentQualityPassed {
            let selected = alignmentBands
            let center = selected.filter { $0.referenceUsable == true }.count
            let low = selected.filter { $0.lowUsable == true }.count
            return L("固定頻帶資料不足：中置 \(center)／\(selected.count)、LFE \(low)／\(selected.count) 合格。本輪保留原頻帶，未計算配平值。", "Insufficient fixed-band data: Center \(center)/\(selected.count) and LFE \(low)/\(selected.count) qualified. Retaining selected bands without computing a trim.")
        }
        if shapeWithinTolerance == false, let residual = maximumShapeResidualDB {
            let action = canApply
                ? L("可選擇只套用電平基準；頻響差異仍須另行處理。", "You may apply the level baseline only; frequency response differences must still be addressed separately.")
                : L("已停止自動音量搜尋；請檢查兩路頻響與 FIR。", "Automatic level search stopped; check both frequency responses and FIR filters.")
            return String(
                format: L(
                    "固定頻帶錄音合格；單一音量配平後仍有最大 %.1f dB 差異（目標 ≤3 dB）。%@",
                    "Fixed-band captures qualified; after single-gain trim, a maximum %.1f dB difference remains (target ≤3 dB). %@"
                ),
                residual, action
            )
        }
        if canApply { return L("固定頻帶錄音與電平調整範圍合格，可檢查後套用；Bass 交越仍需另行驗證。", "Fixed-band captures and trim adjustment range qualified; review and apply. Bass crossover must still be verified separately.") }
        if let ceiling = subLevelCeilingDB, let target = recommendedTrimDB, target > ceiling {
            return L("推算電平基準超過本輪 SUB 上限，已停止；不會提高上限。", "Estimated level baseline exceeds this round's SUB ceiling; stopped without raising the ceiling.")
        }
        if let fine = fineAdjustmentDB, fine < LowFrequencyLevelAlignment.fineRange.lowerBound {
            let step = max(-6, fine)
            if alignmentBands.contains(where: { ($0.lowMinimumSNRDB ?? -.infinity) + step < LFEInBandCalibration.minimumSNRDB }) {
                return L("錄音合格，但繼續降低 LFE 預計會使固定頻帶掉出訊噪比門檻。保留推算值，停止自動搜尋。", "Captures qualified, but lowering LFE further is projected to push fixed bands below the SNR threshold. Retaining estimate and stopping automatic search.")
            }
        }
        return L("固定頻帶錄音合格；需要的電平微調超過 ±6 dB，尚不可套用。", "Fixed-band captures qualified, but the required trim adjustment exceeds ±6 dB and cannot be applied yet.")
    }
}
