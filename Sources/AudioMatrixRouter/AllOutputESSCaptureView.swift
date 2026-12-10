import AudioMatrixCore
import SwiftUI

struct AllOutputESSCaptureView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var router: RouterStore
    var targets: [LevelCalibrationTarget]
    var setupReady: Bool
    var preferredChannelID: String? = nil
    @State private var scope = 0
    @State private var singleChannelID: String?
    @AppStorage("sweepCalibrationStartDelaySeconds") private var delaySeconds = 10
    @AppStorage("sweepCalibrationSignalDBFS") private var levelDBFS = -30.0

    var body: some View {
        GroupBox(L("Before 量測 · 共用工作台", "Before Measurement · Shared Workbench", language: appLanguage)) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("一般聲道、LFE／SUB、單顆補量與位置紀錄，統一在量測工作台。",
                           "Main channels, LFE/SUB, single-speaker retakes, and position records are all managed in the Measurement Workbench.",
                           language: appLanguage))
                    Text(L("只切換畫面；按工作台的開始按鈕才會發聲。",
                           "Switches views only; audio plays only after pressing Start in the workbench.",
                           language: appLanguage)).font(.interfaceCaption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("前往 Before 量測／補量", "Go to Before Measurement / Retake", language: appLanguage)) {
                    calibration.openMeasurementWorkbench(.before, channelID: preferredChannelID)
                }.disabled(calibration.isAnyCalibrationActive)
            }.padding(8)
        }
    }
}

/// Pure selection UI, also used by the no-audio native preview.
struct SingleOutputESSPicker: View {
    @Environment(\.appLanguage) private var appLanguage
    var targets: [LevelCalibrationTarget]
    @Binding var channelID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker(L("補量聲道", "Retake Channel", language: appLanguage), selection: $channelID) {
                Text(L("請選擇一個輸出", "Select an Output", language: appLanguage)).tag(Optional<String>.none)
                ForEach(targets.sorted { $0.outputIndex < $1.outputIndex }, id: \.channelID) { target in
                    Text(target.displayName).tag(Optional(target.channelID))
                }
            }
            .frame(maxWidth: 600, alignment: .leading)
            Text(L("只替所選輸出新增兩次 Before＋品質檢查；不必重跑其他聲道。不改 FIR bank、Trim 或 Timing。",
                   "Adds two Before takes plus quality checks for the selected output only; no need to re-run other channels. Does not modify FIR bank, Trim, or Timing.",
                   language: appLanguage))
                .font(.interfaceCaption2).foregroundStyle(.secondary)
        }
        .help(L("只列出已 routing、已納入校準且已指派的輸出。請保持相同 MLP、麥克風方向、校正檔與硬體音量；點開始才會倒數發聲。選取已失效時不會改測其他輸出。",
                "Lists only routed, calibration-included, assigned outputs. Keep the same MLP, microphone orientation, calibration file, and hardware volume; countdown and audio start only when you press Start. If the selection becomes invalid, no other output is measured instead.",
                language: appLanguage))
    }
}
