import AudioMatrixCore
import SwiftUI

struct GainLedgerPanel: View {
    @Environment(\.audioFlowScale) private var flowScale
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var router: RouterStore
    var output: Int
    var useAudioFlowTypography: Bool = false

    var body: some View {
        DisclosureGroup(L("Headroom 明細 · OUT \(output + 1)（不額外扣音量）",
                          "Headroom Ledger · OUT \(output + 1) (No Extra Gain Applied)",
                          language: appLanguage)) {
            if let ledger = router.gainLedger(forOutput: output) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ledger.summary).textSelection(.enabled)
                    Text(L("\(ledger.dolbyMode.title)；不把 limiter 當成額外可借用的線性 headroom。",
                           "\(ledger.dolbyMode.title); the limiter is never counted as borrowable linear headroom.",
                           language: appLanguage))
                    ForEach(Array(ledger.firReferences.enumerated()), id: \.offset) { _, bank in
                        Text(String(
                            format: "%@ · %@ · FIR %@ · pre-trim %.2f dB · B dry %.2f dB",
                            bank.state,
                            String(bank.bankID.uuidString.prefix(8)),
                            bank.filterID.map { String($0.rawValue.prefix(8)) } ?? "delta",
                            bank.preTrimDB,
                            bank.dryReferenceDB
                        ))
                    }
                    Text(L("FIR pre-trim 由 bank 執行一次；B dry 是替代路徑的比較電位，不與 wet pre-trim 相加。既有／rollback 的衰減不抵扣新 FIR 的預算。",
                           "FIR pre-trim is applied once by the bank; B dry is the alternate-path comparison trim and is not summed with wet pre-trim. Existing or rollback attenuation does not credit new FIR budget.",
                           language: appLanguage))
                    Text(L("Loudness 預算取尚未退役路徑的較大值，不把新舊 bank 相加。Final 是 output snapshot 目標，包含衰減下限 clamp；ramp 中的實際值請看 Audio Flow。",
                           "Loudness budget takes the maximum across non-retired paths rather than summing old and new banks. Final is the output snapshot target including floor clamp; inspect Audio Flow for live values during ramps.",
                           language: appLanguage))
                    Text(L("目前仍是設計參考，不是 true-peak 或全鏈 sample-peak 安全證明。後方 Master 的餘裕不能取消前方 FIR 保護。",
                           "Design reference only—not true-peak or end-to-end sample-peak certification. Downstream Master headroom does not cancel upstream FIR protection.",
                           language: appLanguage))
                        .foregroundStyle(.orange)
                }
                .font(useAudioFlowTypography ? .system(size: 14 * flowScale) : .interfaceCaption2)
                .foregroundStyle(.secondary)
                .help(L("這是同一份逐輸出帳目供自動 DRC 與診斷讀取，不會改動 DSP 音量或自動回收 pre-trim。",
                        "Shared per-output ledger read by automatic DRC and diagnostics; never mutates DSP gain or reclaims pre-trim.",
                        language: appLanguage))
            } else {
                Text(L("未 routing 或量測正在使用獨立 gain snapshot；不推測播放預算。",
                       "Unrouted or measurement is using an isolated gain snapshot; playback budget is not guessed.",
                       language: appLanguage))
                    .font(useAudioFlowTypography ? .system(size: 14 * flowScale) : .interfaceCaption2)
                    .foregroundStyle(.orange)
            }
        }
        .font(useAudioFlowTypography ? .system(size: 16 * flowScale, weight: .semibold) : .interfaceCallout)
    }
}
