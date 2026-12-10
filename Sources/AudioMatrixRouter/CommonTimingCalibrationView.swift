import AudioMatrixCore
import SwiftUI

/// Reuse qualified evidence, never reinterpret independently restarted DRC
/// arrivals as a shared clock. This action is separate from magnitude import:
/// importing metadata changes the plan snapshot and can invalidate its proof.
struct StoredTimingCorrectionView: View {
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var router: RouterStore
    @Environment(\.appLanguage) private var appLanguage
    var channelID: String
    var importPending: Bool
    @State private var directlyApply = false
    @State private var applyPolarity = true
    @State private var applyPhase = true

    var body: some View {
        let plan = calibration.activeProfile.commonTimingPlan
        let coversOutput = plan?.adjustments.contains { $0.id == channelID } == true
        let current = coversOutput && calibration.commonTimingPlanIsCurrent(router: router)
        let applied = current && plan?.appliedAt != nil
        let verified = applied && plan?.afterResults?.contains { $0.id == channelID && $0.passed } == true
        let available = current && !applied
        let blocked = importPending || calibration.isAnyCalibrationActive
            || calibration.isSweepCalibrationBusy || calibration.commonTimingBusy
            || !calibration.rawESSReanalysisRunning.isEmpty
            || !calibration.rawESSRepeatabilityRunning.isEmpty
        VStack(alignment: .leading, spacing: 9) {
            Label(notice(coversOutput: coversOutput, current: current, applied: applied, verified: verified),
                  systemImage: verified ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                .font(.interfaceCallout.weight(.semibold))
                .foregroundStyle(verified ? Color.green : Color.orange)
            Text(L("DRC 幅頻 PASS／arrival 信心不代表跨喇叭對齊。舊單聲道資料缺少共同時間參考，不能可靠計算 Delay、相對 Polarity 或交越 All-pass；不會拿它猜值，也不會自動清除手動補償。",
                   "DRC magnitude PASS or arrival confidence does not mean cross-speaker alignment. Legacy single-channel data lacks a common timing reference and cannot reliably compute Delay, relative Polarity, or crossover All-Pass; it is never guessed from or used to clear manual corrections.",
                   language: appLanguage))
                .font(.interfaceCaption2)
            Toggle(L("選擇直接套用已量測的共同 Timing 方案（不重測）",
                     "Directly apply saved Common Timing plan (no re-measurement)",
                     language: appLanguage),
                   isOn: $directlyApply)
                .toggleStyle(.checkbox).disabled(blocked || !available)
                .help(L("需先有已保存、條件仍相符且尚未套用的共同參考方案；不是從目前 DRC session 推算。勾選本身不改聲音，按下套用才寫入整組補償。資料帶入與 Timing 套用是兩個獨立動作。",
                        "Requires a saved, still-matching, unapplied common-reference plan—never inferred from the current DRC session. Checking this box alone does not change audio; clicking Apply writes the full set of corrections. Data import and Timing apply are separate actions.",
                        language: appLanguage))
            if available, let plan {
                if directlyApply {
                    let zhNames = plan.adjustments.map(\.name).joined(separator: "、")
                    let enNames = plan.adjustments.map(\.name).joined(separator: ", ")
                    Text(L("將套用整組 \(plan.adjustments.count) 個輸出：\(zhNames)。不只目前選取聲道；保持同一時間基準，避免只改一顆造成失配。",
                           "Applies to the full set of \(plan.adjustments.count) output(s): \(enNames) — not just the selected channel — to preserve one shared time reference and avoid misalignment.",
                           language: appLanguage))
                        .font(.interfaceCaption.weight(.semibold)).foregroundStyle(.orange)
                    DisclosureGroup(L("查看既有方案數值與判定依據",
                                      "Inspect Saved Plan Values & Evidence",
                                      language: appLanguage)) {
                        CommonTimingPlanPreview(adjustments: plan.adjustments)
                    }.font(.interfaceCaption)
                    Toggle(L("同時套用有可信依據的相對 Polarity",
                             "Also apply evidence-backed relative Polarity",
                             language: appLanguage),
                           isOn: $applyPolarity)
                        .disabled(blocked)
                        .help(L("未能可靠判定的聲道保留原值，不因 impulse 峰值為負就反轉。",
                                "Channels without reliable polarity evidence keep their current value; polarity is never inverted solely because the impulse peak is negative.",
                                language: appLanguage))
                    Toggle(L("同時套用有改善的低頻交越 All-pass",
                             "Also apply beneficial low-frequency crossover All-Pass",
                             language: appLanguage),
                           isOn: $applyPhase)
                        .disabled(blocked || !applyPolarity)
                        .help(L("只套用已有交越相位改善依據的項目；不足者保留原值。此建議與 Polarity 配對，不能獨立套用；不是全頻房間相位校正。",
                                "Applies only where crossover phase improvement is supported by evidence; others keep their current value. Paired with Polarity and cannot be applied standalone; not full-band room phase correction.",
                                language: appLanguage))
                    Button(L("直接套用整組 \(plan.adjustments.count) 個輸出的 Timing（改變聲音）",
                             "Apply Timing to All \(plan.adjustments.count) Outputs (Changes Audio)",
                             language: appLanguage)) {
                        calibration.applyCommonTiming(router: router, polarity: applyPolarity,
                            phase: applyPhase && applyPolarity)
                        directlyApply = false
                    }.buttonStyle(.borderedProminent).disabled(blocked)
                        .help(L("重新核對目前 Profile、bank／A-B、路由及量測條件後，寫入下方 Delay／Polarity／All-pass 控制。未計算的項目保留；不更動 FIR、Master、Trim 或 headroom，不啟動測試音。復原與 After 驗證在上方自動 Timing 區塊。",
                                "Re-verifies the active Profile, bank/A-B state, routing, and measurement conditions before writing to Delay/Polarity/All-Pass controls below. Uncomputed items stay unchanged; FIR, Master, Trim, and headroom are untouched, and no test tone plays. Restore and After verification live in the Auto Timing section above.",
                                language: appLanguage))
                }
            } else if !applied {
                Text(L("請先在上方「自動 Timing 校準」量一次共同參考並產生合格方案。之後可直接套用既有結果；不需要重做 DRC 幅頻量測。過期方案不可直接套用。",
                       "Run one common-reference measurement in \"Auto Timing Calibration\" above to generate a qualified plan. You can then apply saved results directly without redoing DRC magnitude sweeps. Stale plans cannot be applied directly.",
                       language: appLanguage))
                    .font(.interfaceCaption2).foregroundStyle(.secondary)
            }
            Text(L("已有手動值不等於已量測驗收；套用建議也不等於 After 通過。全頻 All-pass、絕對接線極性及全頻房間相位不在此自動驗收範圍。",
                   "Existing manual values are not measured verification, and applying recommendations is not an After PASS. Full-band All-Pass, absolute wiring polarity, and full-band room phase are outside this automatic verification scope.",
                   language: appLanguage))
                .font(.interfaceCaption2).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((verified ? Color.green : Color.orange).opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke((verified ? Color.green : Color.orange).opacity(0.5), lineWidth: 1))
        .onChange(of: available) { _, value in
            if !value { directlyApply = false }
        }
        .onChange(of: plan?.id) { _, _ in directlyApply = false }
    }

    private func notice(coversOutput: Bool, current: Bool, applied: Bool, verified: Bool) -> String {
        if !coversOutput {
            return L("尚無此輸出的共同參考 Timing 量測：Delay／Polarity／All-pass 尚未自動校準。",
                     "No common-reference Timing measurement for this output yet: Delay / Polarity / All-Pass are not auto-calibrated.",
                     language: appLanguage)
        }
        if !current {
            return L("已保存 Timing 量測，但條件已變更：目前補償未經此方案驗證，禁止直接套用舊結果。",
                     "Saved Timing measurement is outdated because conditions changed: current corrections are unverified and old results cannot be directly applied.",
                     language: appLanguage)
        }
        if verified {
            return L("此輸出的共同 Timing After 通過（僅方案內已評估項目／頻帶）。",
                     "Common Timing After passed for this output (evaluated items/bands in plan only).",
                     language: appLanguage)
        }
        if applied {
            return L("Timing 建議已寫入播放控制：尚未通過此輸出的 After 驗證。",
                     "Timing recommendations written to playback controls: After verification has not passed yet for this output.",
                     language: appLanguage)
        }
        return L("已有相符的共同 Timing 量測：尚未套用，可選擇直接修正。",
                 "Matching common-reference Timing measurement available: not yet applied; you may apply it directly.",
                 language: appLanguage)
    }
}

struct CommonTimingCalibrationView: View {
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var router: RouterStore
    @Environment(\.appLanguage) private var appLanguage
    var targets: [LevelCalibrationTarget]
    var setupReady: Bool
    var workbenchResultsOnly = false
    @State private var referenceID: String?
    @State private var includeLowFrequency = true
    @State private var crossoverHz = 80.0
    @State private var applyPolarity = true
    @State private var applyPhase = true
    @AppStorage("sweepCalibrationStartDelaySeconds") private var delaySeconds = 10
    @AppStorage("sweepCalibrationSignalDBFS") private var levelDBFS = -30.0
    @AppStorage("commonTimingMaximumAttemptsPerChannel") private var maximumAttempts = 4

    private var selectedTargets: [LevelCalibrationTarget] {
        targets.filter { includeLowFrequency || !$0.role.isLowFrequency }
    }
    private var blocked: Bool {
        !setupReady || calibration.isAnyCalibrationActive || calibration.commonTimingBusy
            || calibration.isSweepCalibrationBusy || !calibration.rawESSReanalysisRunning.isEmpty
            || !calibration.rawESSRepeatabilityRunning.isEmpty
    }

    var body: some View {
        GroupBox(L("自動 Timing 校準 · 固定共同聲學參考（新量測）",
                   "Auto Timing Calibration · Fixed Common Acoustic Reference (New Measurement)",
                   language: appLanguage)) {
            VStack(alignment: .leading, spacing: 10) {
                if !workbenchResultsOnly {
                    Button(L("前往 Timing 量測／單顆補量",
                             "Open Timing Measurement / Single-Channel Retake",
                             language: appLanguage)) {
                        calibration.openMeasurementWorkbench(.timing)
                    }.disabled(blocked)
                    Text(L("量測、套用、After 是獨立動作；此處保留方案、套用與報告。",
                           "Measurement, Apply, and After verification are independent steps; this panel holds the plan, apply controls, and reports.",
                           language: appLanguage)).font(.interfaceCaption).foregroundStyle(.secondary)
                }
                Text(calibration.commonTimingStatus).font(.interfaceCaption).foregroundStyle(.orange)
                afterReport
                if let batch = calibration.activeProfile.commonTimingCaptureBatch {
                    CommonTimingBatchResultsView(batch: batch,
                        current: calibration.commonTimingBatchIsCurrent(router: router), blocked: blocked,
                        maximumAttempts: maximumAttempts,
                        resume: { channelID in
                            calibration.workbenchOptions.referenceID = batch.context.referenceChannelID
                            calibration.workbenchOptions.crossoverHz = batch.context.crossoverHz
                            let selected = channelID.map { Set([$0]) } ?? Set(batch.pendingTargets.map(\.channelID))
                            calibration.openMeasurementWorkbench(batch.context.verificationPlanID == nil ? .timing : .timingAfter,
                                channelID: channelID, channelIDs: selected,
                                delaySeconds: delaySeconds, signalDBFS: batch.context.levelDBFS)
                        })
                }
                if let plan = calibration.activeProfile.commonTimingPlan {
                    let refName = plan.originalChannels.first { $0.id == plan.referenceChannelID }?.channelName ?? plan.referenceChannelID
                    let planPrefix = plan.id.uuidString.prefix(8)
                    let createdText = plan.createdAt.formatted(date: .abbreviated, time: .shortened)
                    Text(L("方案 \(planPrefix) · 固定參考：\(refName) · \(createdText)",
                           "Plan \(planPrefix) · Fixed Ref: \(refName) · \(createdText)",
                           language: appLanguage))
                        .font(.interfaceCaption2).foregroundStyle(.secondary)
                    CommonTimingPlanPreview(adjustments: plan.adjustments)
                    if !calibration.commonTimingPlanIsCurrent(router: router) {
                        Text(L("方案不可直接套用：定位器版本／品質證據或播放 bank／A-B、補償、量測條件不符；保留歷史資料，請重新量測。",
                               "Plan cannot be applied directly: analyzer version/evidence or playback bank/A-B, corrections, or measurement conditions no longer match. History is kept; please re-measure.",
                               language: appLanguage))
                            .font(.interfaceCaption).foregroundStyle(.orange)
                    }
                    Toggle(L("套用有可信依據的相對 Polarity（不足者保留原值）",
                             "Apply evidence-backed relative Polarity (keep existing where uncertain)",
                             language: appLanguage),
                           isOn: $applyPolarity)
                        .disabled(blocked || plan.appliedAt != nil)
                    Toggle(L("套用有改善的低頻交越 All-pass（不足者保留原值）",
                             "Apply beneficial low-frequency crossover All-Pass (keep existing where insufficient)",
                             language: appLanguage),
                           isOn: $applyPhase)
                        .disabled(blocked || !applyPolarity || plan.appliedAt != nil)
                    Button(plan.appliedAt == nil
                        ? L("一鍵套用建議並啟用 Profile", "Apply Recommendations & Enable Profile", language: appLanguage)
                        : L("此方案已寫入補償控制", "Plan Already Applied to Controls", language: appLanguage)) {
                        calibration.applyCommonTiming(router: router, polarity: applyPolarity,
                            phase: applyPhase && applyPolarity)
                    }.buttonStyle(.borderedProminent)
                        .disabled(blocked || plan.appliedAt != nil || !calibration.commonTimingPlanIsCurrent(router: router))
                        .help(L("只寫入本方案的 Delay 與勾選、有依據的 Polarity／低頻 All-pass。未計算的項目不歸零；不修改 FIR、Master、Trim 或 headroom。下方滑桿／開關會同步；你仍可手動微調。套用不等於 After 聲學驗收通過。",
                                "Writes only this plan's Delay and selected evidence-backed Polarity / low-frequency All-Pass. Uncomputed items are not zeroed; FIR, Master, Trim, and headroom are untouched. Sliders and toggles below stay synced and remain manually editable. Applying does not constitute an After acoustic PASS.",
                                language: appLanguage))
                    Text(L("共同參考品質通過 ≠ 最終聲學 PASS。套用後請量 After 驗證；不是全頻房間相位／同時發聲總和認證。改 FIR bank、手動補償或重啟 App 後須重新評估。",
                           "Common-reference capture quality PASS ≠ final acoustic PASS. Run After verification after applying; this does not certify full-band room phase or simultaneous summation. Re-evaluate after changing FIR banks, manual corrections, or restarting the app.",
                           language: appLanguage))
                        .font(.interfaceCaption2).foregroundStyle(.orange)
                    if plan.appliedAt != nil {
                        Button(L("復原本方案之前的 Timing", "Restore Timing Before This Plan", language: appLanguage)) {
                            calibration.restoreBeforeCommonTiming(router: router)
                        }
                            .disabled(blocked || !calibration.commonTimingPlanIsCurrent(router: router, requireCurrentAnalysis: false))
                            .help(L("回復本方案涉及聲道的 Delay／Polarity／All-pass；不改 FIR、Master、Trim 或其他輸出。若你已手動修改，方案失效而不可覆蓋新設定。",
                                    "Restores Delay / Polarity / All-Pass for channels covered by this plan without changing FIR, Master, Trim, or other outputs. Disabled if you have manually edited values afterward so new edits are not overwritten.",
                                    language: appLanguage))
                        Button(plan.sweepTargets?.contains(where: { $0.role.isLowFrequency }) == true
                            ? L("前往 Timing／交越 After 量測", "Open Timing / Crossover After Measurement", language: appLanguage)
                            : L("前往 Timing After 量測", "Open Timing After Measurement", language: appLanguage)) {
                            calibration.openMeasurementWorkbench(.timingAfter)
                        }.disabled(blocked || !calibration.commonTimingPlanIsCurrent(router: router))
                            .help(L("重新量測相同共同參考與實際已套用補償，不重新設計、不改滑桿。全頻驗證相對到達差與有依據的極性；低頻驗證與參考的交越相位。無論配對是否完整都會出逐聲道報告：通過、未通過、無法判定，並分開顯示驗證項目。動態 Loudness 仍旁路；不是全頻房間相位或同時發聲總和的認證。最新失敗不被旧 PASS 覆蓋。",
                                    "Re-measures with the same common reference and live applied corrections without redesigning or changing sliders. Verifies relative arrival and evidence-backed polarity on full-range channels, and crossover phase against reference on low-frequency channels. Generates per-channel Passed / Failed / Not Evaluated reports with itemized statuses regardless of pair completeness. Dynamic Loudness stays bypassed; does not certify full-band room phase or simultaneous summation. Recent failures are never overwritten by a prior PASS.",
                                    language: appLanguage))
                    }
                }
            }.padding(8)
        }
        .onAppear {
            referenceID = targets.first(where: { $0.role == .frontLeft })?.channelID
                ?? targets.first(where: { !$0.role.isLowFrequency })?.channelID
        }
    }

    @ViewBuilder private var afterReport: some View {
        if let plan = calibration.activeProfile.commonTimingPlan {
            if let results = plan.afterResults, !results.isEmpty {
                CommonTimingAfterReportView(results: results, measuredAt: plan.afterMeasuredAt,
                    current: calibration.commonTimingPlanIsCurrent(router: router),
                    measuring: calibration.commonTimingBusy)
            } else if !calibration.commonTimingBusy,
                      let batch = calibration.activeProfile.commonTimingCaptureBatch,
                      batch.context.verificationPlanID == plan.id, !batch.attempts.isEmpty {
                // Older versions saved failed After inputs but skipped the
                // report. Display that saved evidence without reanalysis,
                // playback changes or pretending the old run is current.
                Text(L("由已保存的 After 批次重建報告；沒有重新發聲或套用修正。",
                       "Reconstructed report from the saved After batch; no audio was played and no corrections were applied.",
                       language: appLanguage))
                    .font(.interfaceCaption2).foregroundStyle(.secondary)
                CommonTimingAfterReportView(results: CommonTimingAlignment.reportAfter(plan: plan, batch: batch),
                    measuredAt: nil, current: calibration.commonTimingBatchIsCurrent(router: router)
                        && calibration.commonTimingPlanIsCurrent(router: router), measuring: false)
            }
        }
    }
}

struct CommonTimingAfterReportView: View {
    var results: [CommonTimingAfterResult]
    var measuredAt: Date?
    var current: Bool
    var measuring: Bool
    @Environment(\.appLanguage) private var appLanguage
    var body: some View {
        let passedCount = results.filter { $0.outcome == .passed }.count
        let failedCount = results.filter { $0.outcome == .failed }.count
        let notEvaluatedCount = results.filter { $0.outcome == .notEvaluated }.count
        GroupBox(L("After 逐聲道驗證報告", "After Per-Channel Verification Report", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("\(passedCount) 通過 · \(failedCount) 未通過 · \(notEvaluatedCount) 無法判定／待驗證",
                       "\(passedCount) Passed · \(failedCount) Failed · \(notEvaluatedCount) Not Evaluated / Pending",
                       language: appLanguage))
                    .font(.interfaceCallout.weight(.semibold))
                if let measuredAt {
                    let timeText = measuredAt.formatted(date: .abbreviated, time: .standard)
                    Text(L("報告時間：\(timeText)", "Report time: \(timeText)", language: appLanguage))
                        .font(.interfaceCaption2).foregroundStyle(.secondary)
                }
                if !current || measuring {
                    Text(measuring
                        ? L("補測進行中：以下尚未完成更新，不代表本輪最終結果。",
                            "Retake in progress: items below are not yet updated and do not represent the final result of this round.",
                            language: appLanguage)
                        : L("歷史報告：播放／量測條件已變更，不代表目前播放通過。",
                            "Historical report: playback or measurement conditions changed; does not validate current playback.",
                            language: appLanguage))
                        .font(.interfaceCaption).foregroundStyle(.orange)
                }
                Text(L("Delay 通過不代表極性也通過；一般聲道的 All-pass 不在本次自動驗收範圍。低頻『交越合成』包含實際 Delay／Polarity／All-pass，不單獨認證各項。",
                       "A Delay PASS does not imply a Polarity PASS; All-Pass on full-range channels is outside this automatic verification scope. Low-frequency \"Crossover Sum\" evaluates combined Delay / Polarity / All-Pass rather than certifying each individually.",
                       language: appLanguage))
                    .font(.interfaceCaption2).foregroundStyle(.secondary)
                ForEach(results) { result in
                    VStack(alignment: .leading, spacing: 4) {
                        Label("\(result.name) · \(result.outcome.label)",
                            systemImage: result.outcome == .passed ? "checkmark.circle.fill"
                                : (result.outcome == .failed ? "xmark.circle.fill" : "questionmark.circle.fill"))
                            .font(.interfaceCaption.weight(.semibold))
                            .foregroundStyle(current && !measuring && result.outcome == .passed
                                ? Color.green : (result.outcome == .failed ? Color.red : Color.orange))
                        if let delay = result.delayStatus, let polarity = result.polarityStatus,
                           let phase = result.allPassStatus {
                            Text(L("Delay：\(delay.label) · Polarity：\(polarity.label) · All-pass／交越合成：\(phase.label)",
                                   "Delay: \(delay.label) · Polarity: \(polarity.label) · All-Pass / Crossover Sum: \(phase.label)",
                                   language: appLanguage))
                                .font(.interfaceCaption2).foregroundStyle(.secondary)
                        }
                        Text(result.detail).font(.interfaceCaption2).textSelection(.enabled)
                    }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .help(L("報告在量測完成、部分配對失敗或中止時都會保存。無法判定不是已通過，也不等於已證實聲學不合格。整批條件改變或中止時不保留綠色 PASS；補測只更新證據，不再次套用 Delay、不重扣 headroom。",
                "Reports are saved on completion, partial pair failure, or cancellation. Not Evaluated is neither a PASS nor proof of acoustic failure. Green PASS badges are cleared if batch conditions change or are aborted; retakes update evidence only without re-applying Delay or re-deducting headroom.",
                language: appLanguage))
    }
}

struct CommonTimingAttemptLimitInput: View {
    @Binding var maximumAttempts: Int
    var blocked: Bool
    @Environment(\.appLanguage) private var appLanguage
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("每聲道每輪最多嘗試", "Max attempts per channel per round", language: appLanguage))
                TextField("2–12", value: $maximumAttempts, format: .number).frame(width: 65)
                Text(L("次（含成功／失敗；需兩次合格且一致）",
                       "attempts (pass + fail; requires 2 qualified consistent takes)",
                       language: appLanguage))
            }.font(.interfaceCaption).disabled(blocked)
                .help(L("預設4次、可設2–12次；超出範圍會限制在2–12。已有完整配對就停止，不必用完上限。某顆用完次數會標示待補並繼續其他聲道；不增加音量、不降低品質門檻。每次按補測會給新的本輪預算，累積紀錄另外顯示。上限越高，最長發聲時間越長；不要以反覆掃頻處理 clipping 或穩定低 SNR。",
                        "Default 4, configurable 2–12 (clamped outside range). Stops as soon as a valid pair is captured without exhausting the limit. Channels that reach the limit are marked for retake while remaining channels continue; never increases volume or relaxes quality gates. Each retake grants a fresh session limit while cumulative totals are tracked separately. Higher limits increase max playback time; do not use repeated sweeps to work around clipping or persistent low SNR.",
                        language: appLanguage))
            if !(2...12).contains(maximumAttempts) {
                let normalizedLimit = CommonTimingCaptureBatch.normalizedAttemptLimit(maximumAttempts)
                Text(L("實際上限將使用 \(normalizedLimit) 次。",
                       "Effective limit will be clamped to \(normalizedLimit).",
                       language: appLanguage))
                    .font(.interfaceCaption2).foregroundStyle(.orange)
            }
        }
    }
}

/// Pure fixture-friendly UI: no audio controller or saved settings required.
struct CommonTimingBatchResultsView: View {
    var batch: CommonTimingCaptureBatch
    var current: Bool
    var blocked: Bool
    var maximumAttempts: Int
    var resume: (String?) -> Void
    @Environment(\.appLanguage) private var appLanguage
    @State private var confirmedUnchanged = false

    var body: some View {
        let phaseLabel = batch.context.verificationPlanID == nil ? "Before" : "After"
        let batchPrefix = batch.id.uuidString.prefix(8)
        let passedPairs = batch.context.targets.count - batch.pendingTargets.count
        let totalTargets = batch.context.targets.count
        VStack(alignment: .leading, spacing: 10) {
            Text(L("\(phaseLabel) 批次 \(batchPrefix) · 配對合格 \(passedPairs) / \(totalTargets)",
                   "\(phaseLabel) Batch \(batchPrefix) · Qualified Pairs \(passedPairs) / \(totalTargets)",
                   language: appLanguage))
                .font(.interfaceCallout.weight(.semibold))
            Text(L("配對合格只表示量測品質／重複性；不代表補償已套用或 After 聲學驗收成功。補測沿用此批次的參考、ESS電平與交越頻率，不採用上方新選項。",
                   "Qualified pairs indicate capture quality and repeatability only—not applied corrections or After acoustic PASS. Retakes reuse this batch's reference, ESS level, and crossover frequency rather than new options above.",
                   language: appLanguage))
                .font(.interfaceCaption2).foregroundStyle(.secondary)
            if let reason = batch.blockingReason {
                Label(L("此批已因安全／引擎／存檔問題停止：\(reason)。請排除原因後開始新一輪。",
                        "Batch stopped due to a safety, engine, or save error: \(reason). Resolve the issue and start a new round.",
                        language: appLanguage),
                      systemImage: "exclamationmark.octagon.fill")
                    .font(.interfaceCaption).foregroundStyle(.orange)
            } else if !current && !blocked {
                Label(L("歷史批次：播放／量測條件改變或 App 已重啟，不可直接續測／混用。",
                        "Historical batch: playback/measurement conditions changed or the app restarted; cannot resume or mix with new captures.",
                        language: appLanguage),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.interfaceCaption).foregroundStyle(.orange)
            }
            Toggle(L("補測前確認：座位／麥克風位置與方向／喇叭硬體音量都未移動或更改",
                     "Confirm before retake: seating, mic position/orientation, and hardware speaker volumes have not moved or changed",
                     language: appLanguage),
                   isOn: $confirmedUnchanged)
                .font(.interfaceCaption).disabled(blocked || !current)
                .help(L("程式可檢查 bank、Master、取樣率與檔案設定，不能偵測你是否移動麥克風或轉動硬體音量。若有改變，請重新開始整批，不能混用舊錄音。",
                        "The app verifies bank, Master, sample rate, and file settings, but cannot detect mic movement or hardware volume changes. If anything moved, start a fresh batch instead of mixing old captures.",
                        language: appLanguage))
            if !batch.pendingTargets.isEmpty {
                Button(L("前往工作台補未完成聲道", "Open Workbench to Retake Pending Channels", language: appLanguage)) {
                    confirmedUnchanged = false
                    resume(nil)
                }.disabled(blocked || !current || !confirmedUnchanged)
            }
            ForEach(batch.context.targets, id: \.channelID) { target in
                let problem = CommonTimingAlignment.pairProblem(target: target, pair: batch.pair(for: target))
                let history = batch.attempts.filter { $0.channelID == target.channelID }
                let pairStatus = problem == nil
                    ? L("配對合格", "Pair Qualified", language: appLanguage)
                    : L("待補／未通過", "Pending / Failed", language: appLanguage)
                let totalAttempts = batch.attemptCounts[target.channelID] ?? 0
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Label(L("\(target.displayName) · \(pairStatus) · 累計 \(totalAttempts) 次",
                                "\(target.displayName) · \(pairStatus) · Total \(totalAttempts) attempts",
                                language: appLanguage),
                              systemImage: problem == nil ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.interfaceCaption.weight(.semibold))
                            .foregroundStyle(current && problem == nil ? Color.green : Color.orange)
                        Spacer()
                        Button(L("前往工作台只補這顆", "Retake This Speaker in Workbench", language: appLanguage)) {
                            confirmedUnchanged = false
                            resume(target.channelID)
                        }
                            .font(.interfaceCaption2).disabled(blocked || !current || !confirmedUnchanged)
                            .help(L("移除此聲道舊配對，再取兩次新合格且一致錄音；最多使用設定的本輪上限。其他聲道配對保留，所有前／後 pilot 仍由固定全頻參考播放。未完成時不沿用這顆舊 PASS；不改播放補償。",
                                    "Clears this channel's old pair and captures two new qualified, consistent takes up to the configured session limit. Other channels' pairs are preserved, and all leading/trailing pilots still play from the fixed full-range reference. Prior PASS is not retained if incomplete; playback corrections are unchanged.",
                                    language: appLanguage))
                    }
                    if let problem { Text(problem).font(.interfaceCaption2).foregroundStyle(.orange) }
                    if let problem = batch.preflightProblems?[target.channelID] {
                        Text(L("\(problem)；可在同組只補此聲道，其他成功配對保留。",
                               "\(problem); you can retake just this channel in the same group while keeping other qualified pairs.",
                               language: appLanguage))
                            .font(.interfaceCaption2).foregroundStyle(.orange)
                    }
                    if let last = history.last {
                        Text(L("最近第 \(last.number) 次：\(last.detail)",
                               "Latest attempt #\(last.number): \(last.detail)",
                               language: appLanguage))
                            .font(.interfaceCaption2).textSelection(.enabled)
                    }
                    DisclosureGroup(L("逐次紀錄／Raw 身分（\(history.count) 筆）",
                                      "Attempt History / Raw Identity (\(history.count))",
                                      language: appLanguage)) {
                        ForEach(history) { attempt in
                            let timeText = attempt.createdAt.formatted(date: .omitted, time: .standard)
                            let takeStatus = attempt.singleTakePassed
                                ? L("單次合格", "Take Qualified", language: appLanguage)
                                : L("未採納", "Rejected", language: appLanguage)
                            let rawIDs = attempt.rawAssetIDs.map { String($0.uuidString.prefix(8)) }.joined(separator: " / ")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L("第 \(attempt.number) 次 · \(timeText) · \(takeStatus)：\(attempt.detail)",
                                       "Attempt #\(attempt.number) · \(timeText) · \(takeStatus): \(attempt.detail)",
                                       language: appLanguage))
                                    .foregroundStyle(attempt.singleTakePassed ? Color.primary : Color.orange)
                                Text(L("Raw：\(rawIDs)；pre-roll \(attempt.preRollFrames)，sweep \(attempt.sweepStartFrame)+\(attempt.sweepFrameCount)，pilot \(attempt.pilotFrameCount)，trailing \(attempt.trailingPilotStartFrame)。",
                                       "Raw: \(rawIDs); pre-roll \(attempt.preRollFrames), sweep \(attempt.sweepStartFrame)+\(attempt.sweepFrameCount), pilot \(attempt.pilotFrameCount), trailing \(attempt.trailingPilotStartFrame).",
                                       language: appLanguage))
                                    .foregroundStyle(.secondary)
                            }.font(.interfaceCaption2).textSelection(.enabled)
                        }
                    }.font(.interfaceCaption2)
                }.padding(8).background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
        }.padding(8)
            .onChange(of: batch.id) { _, _ in confirmedUnchanged = false }
            .onChange(of: current) { _, value in if !value { confirmedUnchanged = false } }
    }
}

struct CommonTimingPlanPreview: View {
    var adjustments: [CommonTimingAdjustment]
    @Environment(\.appLanguage) private var appLanguage
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("建議預覽 · 所有 Delay 對齊本次最晚到達；不是錄音 arrival",
                   "Recommendation Preview · All Delays Aligned to Latest Arrival (Not Raw Capture Arrival)",
                   language: appLanguage))
                .font(.interfaceCaption.weight(.semibold))
            ForEach(adjustments) { item in
                let polarityText = item.invertPolarity.map {
                    $0 ? L("反轉", "Inverted", language: appLanguage) : L("正常", "Normal", language: appLanguage)
                } ?? L("無建議，保留", "No advice, keep", language: appLanguage)
                let allPassText = item.phaseLagDegrees.map {
                    String(format: "%.0f° @ %.0f Hz", $0, item.phaseReferenceHz)
                } ?? L("無建議，保留", "No advice, keep", language: appLanguage)
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: L("%@ · 相對到達 %+.3f ms · 重複差 %.3f ms → Delay %.2f ms",
                                          "%@ · Rel. Arrival %+.3f ms · Repeat Diff %.3f ms → Delay %.2f ms",
                                          language: appLanguage),
                                item.name, item.relativeArrivalMS, item.repeatabilityMS, item.delayMS))
                        .font(.interfaceCaption.monospacedDigit())
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.secondary.opacity(0.15))
                            Capsule().fill(.cyan).frame(width: max(1, geometry.size.width
                                * item.delayMS / max(1, adjustments.map(\.delayMS).max() ?? 1)))
                        }
                    }.frame(height: 5)
                    Text(L("Polarity：\(polarityText) · All-pass：\(allPassText)",
                           "Polarity: \(polarityText) · All-Pass: \(allPassText)",
                           language: appLanguage))
                        .font(.interfaceCaption2)
                    if let before = item.phaseBeforeErrorDegrees, let after = item.phaseAfterErrorDegrees {
                        Text(String(format: L("交越相位 RMS 預測：%.1f° → %.1f°（不是 After 實測）",
                                              "Predicted Crossover Phase RMS: %.1f° → %.1f° (not After measurement)",
                                              language: appLanguage), before, after))
                            .font(.interfaceCaption2).foregroundStyle(.cyan)
                    }
                    Text(item.notes).font(.interfaceCaption2).foregroundStyle(.secondary)
                }.padding(6).background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}
