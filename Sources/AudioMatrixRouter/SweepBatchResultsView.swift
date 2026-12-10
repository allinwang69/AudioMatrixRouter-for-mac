import AudioMatrixCore
import SwiftUI

struct SweepBatchOutputResult {
    var name: String
    var sessionIDs: [MeasurementSessionID] = []
    var status = L("等待量測", "Waiting for Measurement")
    var errors: [String] = []
    var finished = false
    var magnitudePassed = false
    var timingRepeatabilityPassed = false
}

struct SweepBatchResultsView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var calibration: CalibrationWorkspaceStore
    var retakeEnabledIDs: Set<String> = []
    var retakeBlocked = true
    var retake: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: calibration.sweepCalibrationProgress)
            Text(calibration.sweepCalibrationPhase.label).font(.interfaceCaption)
            Text(L("下列只顯示最新一次量測／補量；其他聲道的既有 Raw 與品質證據仍保留，不需重測。",
                   "Shows only the most recent measurement/retake below; existing Raw captures and quality evidence for other channels are preserved and do not need to be retaken.",
                   language: appLanguage))
                .font(.interfaceCaption2).foregroundStyle(.secondary)
            if calibration.isSweepCalibrationBusy && !calibration.isSweepCalibrationActive {
                Text(L("測試音已停止；正在結束離線分析，完成後才能再次開始。",
                       "Test tone stopped; finishing offline analysis before another measurement can start.",
                       language: appLanguage))
                    .font(.interfaceCaption2).foregroundStyle(.orange)
            }
            ForEach(calibration.sweepBatchResults.keys.sorted(), id: \.self) { id in
                if let result = calibration.sweepBatchResults[id] {
                    HStack(alignment: .top) {
                        Image(systemName: result.magnitudePassed ? "checkmark.circle.fill" :
                            result.finished ? "exclamationmark.circle.fill" : "circle")
                            .foregroundStyle(result.magnitudePassed ? Color.green : Color.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(result.name) · \(result.sessionIDs.count) / 2 · \(result.status)")
                            if result.finished, result.sessionIDs.count == 2 {
                                Text(result.timingRepeatabilityPassed
                                    ? L("單聲道 timing 重複性通過；跨喇叭對齊仍未驗證",
                                        "Single-channel timing repeatability passed; cross-speaker alignment not yet verified",
                                        language: appLanguage)
                                    : L("單聲道 timing 品質未通過／待檢查；未套用 timing",
                                        "Single-channel timing quality failed / needs inspection; timing not applied",
                                        language: appLanguage))
                                    .foregroundStyle(.secondary)
                            }
                            if !result.errors.isEmpty || !result.sessionIDs.isEmpty {
                                DisclosureGroup(L("本次 Session／判定依據", "Session / Gate Details", language: appLanguage)) {
                                    if !result.errors.isEmpty {
                                        Text(result.errors.joined(separator: "\n")).textSelection(.enabled)
                                    }
                                    Text(L("本次 Session：", "This Session: ", language: appLanguage)
                                         + result.sessionIDs.map(\.rawValue).joined(separator: L("、", ", ", language: appLanguage)))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        if let retake {
                            Button(L("補量這顆 ×2（發聲）", "Retake This Speaker ×2 (Audio)", language: appLanguage)) { retake(id) }
                                .disabled(retakeBlocked || !retakeEnabledIDs.contains(id))
                                .help(L("只重測這個輸出兩次，沿用上方倒數及 ESS 電平，再檢查本次兩個新 Session。保留歷史資料、其他聲道與目前 FIR／手動補償；結果列表會切成這次補量。若輸出未 routing、未納入校準或不在目前 Campaign 中則不可補量。",
                                        "Retakes only this output twice using the countdown and ESS level above, then checks the two new sessions. Preserves history, other channels, and current FIR/manual compensation; the result list switches to this retake. Unavailable if the output is unrouted, excluded from calibration, or not in the active Campaign.",
                                        language: appLanguage))
                        }
                    }.font(.interfaceCaption2)
                }
            }
        }
    }
}
