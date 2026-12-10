import AudioMatrixCore
import SwiftUI

struct OutputTimingOverviewView: View {
    var channels: [CalibrationChannel]
    @Binding var selectedChannelID: String?
    @Environment(\.appLanguage) private var appLanguage
    @State private var expanded = true

    var body: some View {
        GroupBox(L("全聲道補償總覽 · \(channels.count) 個可見輸出",
                   "All-Channel Correction Overview · \(channels.count) Visible Outputs",
                   language: appLanguage)) {
            DisclosureGroup(L("查看每顆的目前設定／已帶入資料",
                              "Inspect Current Settings / Imported Data per Speaker",
                              language: appLanguage),
                            isExpanded: $expanded) {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                        GridRow {
                            Text(L("輸出／角色", "Output / Role", language: appLanguage))
                            Text("Delay")
                            Text("Polarity")
                            Text("All-pass")
                            Text(L("已帶入 Session", "Imported Session", language: appLanguage))
                            Text(L("對齊狀態", "Alignment Status", language: appLanguage))
                        }.font(.interfaceCaption2.weight(.semibold))
                        ForEach(channels) { channel in
                            GridRow {
                                Button { selectedChannelID = channel.id } label: {
                                    Text("\(channel.channelName) · \((channel.role ?? .unassigned).shortLabel)")
                                }
                                .buttonStyle(.borderless)
                                .help(L("選取這個輸出查看來源、曲線與手動控制；不會帶入或清除任何設定。",
                                        "Select this output to inspect its source, phase curve, and manual controls; does not import or clear any settings.",
                                        language: appLanguage))
                                Text(String(format: "%.2f ms", channel.delayMilliseconds)).monospacedDigit()
                                Text(channel.invertPolarity
                                    ? L("反轉", "Inverted", language: appLanguage)
                                    : L("正常", "Normal", language: appLanguage))
                                Text(channel.phaseAlignmentEnabled == true
                                    ? String(format: "%.1f° @ %.0f Hz", channel.phaseLagDegrees ?? 0,
                                        channel.phaseReferenceFrequencyHz ?? (channel.role?.isLowFrequency == true ? 80 : 1_000))
                                    : L("關閉", "Off", language: appLanguage))
                                Text(channel.automaticESSMeasurementSessionID.map { String($0.rawValue.prefix(8)) }
                                    ?? L("未帶入", "Not Imported", language: appLanguage))
                                    .font(.interfaceCaption2.monospaced())
                                Text(OutputTimingVisualization.isNeutral(channel)
                                    ? L("中性／未驗證", "Neutral / Unverified", language: appLanguage)
                                    : L("有補償／未驗證", "Active / Unverified", language: appLanguage))
                                    .foregroundStyle(.orange)
                            }.font(.interfaceCaption2)
                        }
                    }.padding(.vertical, 6)
                }
                Text(L("這是 Profile 保存的設定，不是全聲道校準 PASS。每次帶入只處理選取的輸出；清除選項不會沿用到下一顆，全聲道 Before 量測也不會清除它們。",
                       "These are settings saved in the Profile, not a full-system calibration PASS. Each import applies only to the selected output; reset options do not carry over to the next speaker, and full-system Before sweeps will not clear them.",
                       language: appLanguage))
                    .font(.interfaceCaption2).foregroundStyle(.secondary)
            }.padding(8)
        }
    }
}
