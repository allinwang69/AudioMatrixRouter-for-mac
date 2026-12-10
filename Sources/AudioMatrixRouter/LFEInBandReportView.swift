import AudioMatrixCore
import SwiftUI

struct LFEInBandReportView: View {
    @Environment(\.appLanguage) private var appLanguage
    let report: LFEInBandCalibration.Report

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let path = report.usedInstalledFIR
                ? (report.wetFIR ? L("FIR 校正路徑", "FIR Corrected Path", language: appLanguage)
                                 : L("FIR 等延遲 Dry", "FIR Latency-Matched Dry", language: appLanguage))
                : L("無 FIR", "No FIR", language: appLanguage)
            Text(L("量測結果 · \(path) · 共同可用 \(report.usableBands.count)／\(report.bands.count) 頻帶",
                   "Results · \(path) · \(report.usableBands.count)/\(report.bands.count) shared usable bands",
                   language: appLanguage))
                .font(.interfaceHeadline)
                .fixedSize(horizontal: false, vertical: true)
            assessment
            Label {
                Text(report.guidance).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: report.canApply ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            }
                .font(.interfaceCallout)
                .foregroundStyle(report.canApply && report.shapeWithinTolerance != false ? Color.green : Color.orange)
            if report.hasSeparateQuality {
                Text(L("中置 \(report.referenceUsableBandCount)／7 可用 · LFE \(report.lowUsableBandCount)／7 可用。訊噪比需 ≥15 dB，兩次讀值差需 ≤2 dB。",
                       "Center \(report.referenceUsableBandCount)/7 usable · LFE \(report.lowUsableBandCount)/7 usable. Requires SNR ≥15 dB and repeat spread ≤2 dB.",
                       language: appLanguage))
                    .font(.interfaceCaption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                table.fixedSize(horizontal: true, vertical: false)
                cards
            }
            Text(String(format: L("中置測試增量 %+.1f dB 已換算回播放基準。",
                                  "Center test boost %+.1f dB normalized back to playback reference.",
                                  language: appLanguage), report.effectiveReferenceProbeBoostDB))
                .font(.interfaceCaption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let ceiling = report.subLevelCeilingDB {
                Text(String(format: L("本輪 SUB 上限 %.2f dB · 最後試測 %.2f dB",
                                      "Session SUB limit %.2f dB · Final trial %.2f dB",
                                      language: appLanguage), ceiling, report.trialTrimDB))
                    .font(.interfaceCaption)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let delta = report.fineAdjustmentDB, let trim = report.recommendedTrimDB {
                if let previous = report.applicationReferenceTrimDB {
                    Text(String(format: L("既有電平基準 %+.2f → 建議 %+.2f dB；實際變更 %+.2f dB",
                                          "Existing baseline %+.2f → Recommended %+.2f dB; net change %+.2f dB",
                                          language: appLanguage), previous, trim, trim - previous))
                        .font(.interfaceCallout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                }
                Text(String(format: L("LFE 試測 %+.2f dB ＋ 建議微調 %+.2f dB ＝ 帶內基準 %+.2f dB",
                                      "LFE trial %+.2f dB + Recommended fine %+.2f dB = In-band baseline %+.2f dB",
                                      language: appLanguage),
                            report.trialTrimDB, delta, trim))
                    .font(.interfaceCallout.monospacedDigit())
                    .fixedSize(horizontal: false, vertical: true)
                if report.alignmentQualityPassed {
                    Text(L("預計 .1 差是使用推算電平基準並加一次 Dolby +10 dB 的估計；尚未套用。橙色表示偏離目標超過 3 dB。",
                           "Projected .1 delta estimates the result using the recommended baseline plus one Dolby +10 dB boost; not yet applied. Orange marks deviations over 3 dB from target.",
                           language: appLanguage))
                        .font(.interfaceCaption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            DisclosureGroup(L("各路讀值與重測差", "Per-Channel Readings & Repeat Spread", language: appLanguage)) {
                ForEach(report.bands) { band in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(format: L("%.1f Hz · C 換算 %+.1f dBFS · LFE %+.1f dBFS",
                                              "%.1f Hz · C norm. %+.1f dBFS · LFE %+.1f dBFS",
                                              language: appLanguage),
                                    band.frequencyHz, band.referenceMicDBFS, band.lowMicDBFS))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L("兩次差 · C \(number(band.referenceRepeatSpreadDB)) dB · LFE \(number(band.lowRepeatSpreadDB)) dB",
                               "Repeat spread · C \(number(band.referenceRepeatSpreadDB)) dB · LFE \(number(band.lowRepeatSpreadDB)) dB",
                               language: appLanguage))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.font(.interfaceCaption.monospacedDigit())
            if let notes = report.adaptationNotes, !notes.isEmpty {
                DisclosureGroup(L("本輪調整紀錄", "Session Adjustment Log", language: appLanguage)) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                        Text(note).frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.font(.interfaceCaption)
            }
        }.textSelection(.enabled)
    }

    private var assessment: some View {
        VStack(alignment: .leading, spacing: 8) {
            if report.alignmentBandCenters != nil {
                Text(L("固定配平：\(report.alignmentBandLabel)", "Fixed alignment: \(report.alignmentBandLabel)", language: appLanguage)).bold()
            } else {
                Text(L("歷史結果使用當時的可用頻帶計算；原配對值保留。新量測會固定配平頻帶。",
                       "Historical results were computed from bands usable at the time; original match preserved. New measurements use fixed alignment bands.",
                       language: appLanguage))
                    .foregroundStyle(.secondary)
            }
            Label(report.alignmentQualityPassed
                  ? L("錄音品質：配平頻帶資料合格", "Capture Quality: Alignment bands passed", language: appLanguage)
                  : L("錄音品質：配平頻帶資料不足", "Capture Quality: Alignment band data insufficient", language: appLanguage),
                  systemImage: report.alignmentQualityPassed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(report.alignmentQualityPassed ? Color.green : Color.orange)
            Label(report.canApply
                  ? L("電平建議：可檢查後套用", "Level Recommendation: Ready to review & apply", language: appLanguage)
                  : (report.recommendedTrimDB != nil
                     ? L("電平建議：已有推算值，尚不可套用", "Level Recommendation: Estimate available, not yet eligible to apply", language: appLanguage)
                     : L("電平建議：等待完整配平資料", "Level Recommendation: Waiting for complete alignment data", language: appLanguage)),
                  systemImage: "slider.horizontal.3")
            if let residual = report.maximumShapeResidualDB {
                Label(String(format: L("頻響形狀：配平後最大偏差 %.1f dB（目標 ≤3 dB）",
                                       "Response Shape: Max post-alignment deviation %.1f dB (target ≤3 dB)",
                                       language: appLanguage), residual),
                      systemImage: report.shapeWithinTolerance == true ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(report.shapeWithinTolerance == true ? Color.green : Color.orange)
            }
            Text(L("本量測旁路低頻管理。錄音合格或電平基準可套用，都不代表 Bass 合流／交越驗證通過。",
                   "This measurement bypasses Bass Management. Passing capture quality or an applicable level baseline does not verify Bass summation/crossover.",
                   language: appLanguage))
                .foregroundStyle(.secondary)
        }.font(.interfaceCaption).fixedSize(horizontal: false, vertical: true)
    }

    private var table: some View {
        Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 7) {
            GridRow {
                Text("Hz")
                Text(L("中置 SNR", "Center SNR", language: appLanguage))
                Text("LFE SNR")
                Text(L("換算試測差", "Adj. Trial Δ", language: appLanguage))
                Text(L("預計 .1 差", "Est. .1 Δ", language: appLanguage))
                Text(L("需要處理", "Status", language: appLanguage))
            }.foregroundStyle(.secondary)
            ForEach(report.bands) { band in
                GridRow {
                    Text(band.frequencyHz, format: .number)
                    snr(band.referenceMinimumSNRDB)
                    snr(band.lowMinimumSNRDB)
                    Text(String(format: "%+.1f dB", band.deltaDB))
                    projection(band)
                    Text(quality(band)).foregroundStyle(band.usable ? Color.secondary : Color.orange)
                }
            }
        }.font(.interfaceCaption.monospacedDigit())
    }

    private var cards: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(report.bands) { band in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("\(band.frequencyHz, specifier: "%.1f") Hz").bold()
                        Text(quality(band)).foregroundStyle(band.usable ? Color.secondary : Color.orange)
                    }
                    HStack {
                        Text(L("中置", "Center", language: appLanguage))
                        snr(band.referenceMinimumSNRDB)
                        Text("LFE")
                        snr(band.lowMinimumSNRDB)
                    }
                    HStack {
                        Text(String(format: L("換算試測差 %+.1f dB · 預計 .1",
                                              "Adj. trial Δ %+.1f dB · Est. .1",
                                              language: appLanguage), band.deltaDB))
                        projection(band)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
        }.font(.interfaceCaption.monospacedDigit())
    }

    private func number(_ value: Double?) -> String {
        value.map { String(format: "%.1f", $0) } ?? "—"
    }

    private func snr(_ value: Double?) -> some View {
        Text("\(number(value)) dB")
            .foregroundStyle(value.map { $0 >= LFEInBandCalibration.minimumSNRDB ? Color.primary : Color.orange } ?? .secondary)
    }

    private func projection(_ band: LFEInBandCalibration.Band) -> some View {
        let projected = report.includesInAlignment(band.frequencyHz)
            ? report.projectedDeltaDB(for: band, formatGainDB: DolbyLFEGainPolicy.alignmentDB) : nil
        return Text(projected.map { String(format: "%+.1f dB", $0) } ?? "—")
            .foregroundStyle(projected.map {
                abs($0 - DolbyLFEGainPolicy.alignmentDB) > LFEInBandCalibration.maximumResidualDB
                    ? Color.orange : Color.primary
            } ?? .secondary)
    }

    private func quality(_ band: LFEInBandCalibration.Band) -> String {
        if report.alignmentBandCenters != nil && !report.includesInAlignment(band.frequencyHz) {
            return L("觀察用", "Monitor Only", language: appLanguage)
        }
        guard report.hasSeparateQuality else {
            return band.usable
                ? L("可用", "Usable", language: appLanguage)
                : L("待補算品質", "Pending Quality", language: appLanguage)
        }
        let centerQuiet = (band.referenceMinimumSNRDB ?? -.infinity) < LFEInBandCalibration.minimumSNRDB
        let lowQuiet = (band.lowMinimumSNRDB ?? -.infinity) < LFEInBandCalibration.minimumSNRDB
        if centerQuiet && lowQuiet { return L("兩路太小", "Both Too Quiet", language: appLanguage) }
        if centerQuiet { return L("中置太小", "Center Too Quiet", language: appLanguage) }
        if lowQuiet { return L("LFE 太小", "LFE Too Quiet", language: appLanguage) }
        if (band.referenceRepeatSpreadDB ?? 0) > LFEInBandCalibration.maximumRepeatSpreadDB {
            return L("中置兩次不一致", "Center Inconsistent", language: appLanguage)
        }
        if (band.lowRepeatSpreadDB ?? 0) > LFEInBandCalibration.maximumRepeatSpreadDB {
            return L("LFE 兩次不一致", "LFE Inconsistent", language: appLanguage)
        }
        return L("可用", "Usable", language: appLanguage)
    }
}
