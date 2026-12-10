import AudioMatrixCore
import SwiftUI

struct LFEInBandMeasurementControls: View {
    @Environment(\.appLanguage) private var appLanguage
    @Binding var automatic: Bool
    @Binding var signalDBFS: Double
    @Binding var referenceBoostDB: Double
    @Binding var trialTrimDB: Double
    @Binding var maximumRounds: Int
    @Binding var alignmentStartHz: Double
    @Binding var alignmentEndHz: Double
    let referenceTrimDB: Double
    let appliedTrimDB: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(L("調整方式", "Adjustment Mode", language: appLanguage), selection: $automatic) {
                Text(L("自動適應", "Auto-Adaptive", language: appLanguage)).tag(true)
                Text(L("手動", "Manual", language: appLanguage)).tag(false)
            }.pickerStyle(.segmented).frame(maxWidth: 380)
            GroupBox(L("固定配平頻帶", "Fixed Alignment Bands", language: appLanguage)) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(L("配平起點", "Start Band", language: appLanguage), selection: $alignmentStartHz) {
                        ForEach(LFEInBandCalibration.bandCenters.filter { start in
                            LFEInBandCalibration.bandCenters.filter { $0 >= start && $0 <= alignmentEndHz }.count >= 3
                        }, id: \.self) { Text("\($0, specifier: "%g") Hz").tag($0) }
                    }
                    Picker(L("配平終點", "End Band", language: appLanguage), selection: $alignmentEndHz) {
                        ForEach(LFEInBandCalibration.bandCenters.filter { end in
                            LFEInBandCalibration.bandCenters.filter { $0 >= alignmentStartHz && $0 <= end }.count >= 3
                        }, id: \.self) { Text("\($0, specifier: "%g") Hz").tag($0) }
                    }
                    Text(L("開始前選好至少三個頻帶。每一輪都使用同一組；其中任何一個品質不足，就不計算配平值。完整 20～80 Hz 仍保留觀察。",
                           "Choose at least three bands before starting. Every round uses the same set; if any band fails quality, no alignment trim is computed. Full 20–80 Hz bands remain shown for monitoring.",
                           language: appLanguage))
                        .font(.interfaceCaption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            numberField(L("粉紅噪音基準", "Pink Noise Reference", language: appLanguage), unit: "dBFS RMS", value: $signalDBFS,
                        range: LFEInBandCalibration.signalRange)
                .help(L("兩路共用的測試訊號基準。各路另套用下方測試設定及目前 FIR。",
                        "Shared test signal reference for both channels. Each channel also applies the test settings below and the active FIR.",
                        language: appLanguage))
            GroupBox(L("中置 C · 改善參考訊號", "Center (C) · Improve Reference Signal", language: appLanguage)) {
                VStack(alignment: .leading, spacing: 8) {
                    numberField(automatic
                                ? L("中置起始增量", "Center Initial Boost", language: appLanguage)
                                : L("中置測試增量", "Center Test Boost", language: appLanguage),
                                unit: "dB", value: $referenceBoostDB,
                                range: 0...LFEInBandCalibration.maximumReferenceBoostDB(trimDB: referenceTrimDB))
                        .help(L("量測時暫時調高中置。自動模式由此值開始調整。上限為 18 dB，且播放 Trim 加測試增量最多為 0 dB。結果會扣回測試增量。",
                                "Temporarily boosts Center during measurement. Auto mode starts from this value. Capped at 18 dB, and playback Trim plus test boost cannot exceed 0 dB. The test boost is subtracted back out of the result.",
                                language: appLanguage))
                    Text(String(format: L("播放 Trim %+.2f dB ＋ 測試增量 %+.1f dB → FIR 前約 %.1f dBFS RMS",
                                          "Playback Trim %+.2f dB + Test Boost %+.1f dB → ~%.1f dBFS RMS pre-FIR",
                                          language: appLanguage),
                                referenceTrimDB, referenceBoostDB, signalDBFS + referenceTrimDB + referenceBoostDB))
                        .font(.interfaceCaption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("結果會扣回中置測試增量，換算成原本的播放電平。",
                           "Results subtract the Center test boost to normalize back to the normal playback level.",
                           language: appLanguage))
                        .font(.interfaceCaption).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            GroupBox(automatic
                     ? L("SUB · 本輪音量上限", "SUB · Session Level Limit", language: appLanguage)
                     : L("LFE · 試測衰減", "LFE · Trial Attenuation", language: appLanguage)) {
                VStack(alignment: .leading, spacing: 8) {
                    numberField(automatic
                                ? L("起始衰減／上限", "Initial Trim / Limit", language: appLanguage)
                                : L("LFE 試測衰減", "LFE Trial Attenuation", language: appLanguage),
                                unit: "dB",
                                value: $trialTrimDB, range: LFEInBandCalibration.trialTrimRange)
                        .help(L("負值越大越小聲。自動模式以按開始時的值限制本輪所有 SUB 測試與建議基準，粉紅噪音基準與 FIR 保持固定。",
                                "More negative values are quieter. Auto mode uses the value at start to cap all SUB trials and the recommended baseline for this session while keeping the pink noise reference and FIR fixed.",
                                language: appLanguage))
                    Text(String(format: L("FIR 前約 %.1f dBFS RMS", "~%.1f dBFS RMS pre-FIR", language: appLanguage), signalDBFS + trialTrimDB))
                        .font(.interfaceCaption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let appliedTrimDB {
                        Text(String(format: L("目前保存的低頻配對 %+.2f dB", "Saved low-frequency level match %+.2f dB", language: appLanguage), appliedTrimDB))
                            .font(.interfaceCaption).fixedSize(horizontal: false, vertical: true)
                    }
                    if automatic {
                        Text(L("開始時鎖定此上限。自動測試和建議套用值都受此上限約束。",
                               "This limit is locked at start. Both automatic trials and the recommended applied value are bounded by it.",
                               language: appLanguage))
                            .font(.interfaceCaption).fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            if automatic {
                Stepper(L("最多 \(maximumRounds) 輪", "Up to \(maximumRounds) rounds", language: appLanguage), value: $maximumRounds, in: 1...6)
                Text(L("每輪中置與 LFE 各兩次，約 40 秒。先改善固定頻帶的錄音品質；兩路頻響差異太大時停止音量搜尋。中置每輪最多增加 3 dB，LFE 最多調整 6 dB，並保留固定頻帶的訊噪比餘裕。結果由你檢查後套用。",
                       "Each round measures Center and LFE twice (~40 s). Improves fixed-band capture quality first and stops level search if response shapes diverge too much. Center increases by at most 3 dB per round, LFE adjusts by at most 6 dB while preserving fixed-band SNR headroom. Review results before applying.",
                       language: appLanguage))
                    .font(.interfaceCaption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L("中置太小時調高中置測試增量。LFE 太小時檢查試測衰減。設定完成後按下量測才會發聲。",
                       "If Center is too quiet, raise the Center test boost. If LFE is too quiet, check the trial attenuation. Audio only plays after pressing Measure.",
                       language: appLanguage))
                    .font(.interfaceCaption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.font(.interfaceCallout)
    }

    private func numberField(_ label: String, unit: String, value: Binding<Double>,
                             range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label)
            TextField(label, value: value, format: .number.precision(.fractionLength(0...2)))
                .labelsHidden().frame(width: 85)
            Stepper(unit, value: value, in: range, step: 1)
        }
    }
}
