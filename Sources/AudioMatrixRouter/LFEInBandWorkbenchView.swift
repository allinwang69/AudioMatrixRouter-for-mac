import AudioMatrixCore
import SwiftUI

struct LFEInBandWorkbenchView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var router: RouterStore
    let ready: Bool
    let delaySeconds: Int
    @State private var referenceID: String?
    @State private var lowID: String?
    @State private var signalDBFS = -35.0
    @State private var trialOverride: Double?
    @State private var automatic = true
    @State private var referenceBoostDB = 0.0
    @State private var maximumRounds = 4
    @State private var alignmentStartHz = 50.0
    @State private var alignmentEndHz = 80.0
    @State private var acceptShapeDifference = false
    @State private var historicalReview: LFEInBandHistoricalReview?
    @State private var conditionsConfirmed = false
    @State private var controlsInitialized = false
    @State private var qualityReport: LFEInBandCalibration.Report?
    @State private var qualityAttemptID: UUID?
    @State private var qualityMessage: String?

    var body: some View {
        let targets = calibration.workbenchTargets(router: router)
        let references = targets.filter { $0.role == .center }
        let lows = targets.filter { $0.role == .lfe }
        let reference = references.first { $0.channelID == referenceID } ?? references.first
        let low = lows.first { $0.channelID == lowID }
            ?? lows.first { $0.channelID == calibration.workbenchRequestedChannelID } ?? lows.first
        let selectedChannel = calibration.activeProfile.channels.first { $0.id == low?.channelID }
        let appliedTrim = selectedChannel?.effectiveLowFrequencyAlignmentDB
        let initialTrim = appliedTrim ?? calibration.activeProfile.effectiveLowFrequencyLevelProbeAttenuationDB
        let trialTrim = trialOverride ?? initialTrim
        let referenceChannel = calibration.activeProfile.channels.first { $0.id == reference?.channelID }
        let referenceTrim = calibration.activeProfile.playbackDSPEnabled == true ? (referenceChannel?.levelTrimDB ?? 0) : 0
        let latestAttempt = low.flatMap { calibration.inBandAttempt(for: $0) }
        let alignmentBands = LFEInBandCalibration.bandCenters.filter { $0 >= alignmentStartHz && $0 <= alignmentEndHz }
        let qualityTaskID = "\(calibration.activeProfile.id)/\(calibration.activeMicrophoneCalibrationAsset()?.id.uuidString ?? "none")/\(latestAttempt?.id.uuidString ?? "none")/\(calibration.isAnyCalibrationActive)"
        return GroupBox(L("中置 C ↔ LFE · 1/3 倍頻程", "Center (C) ↔ LFE · 1/3 Octave", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("在主聆聽位置輪流量中置和 LFE，各兩次。用 20～80 Hz 頻帶的粉紅噪音比較相對聲壓。",
                       "Alternately measure Center and LFE twice each at the Main Listening Position (MLP), using 20–80 Hz band-limited pink noise to compare relative SPL.",
                       language: appLanguage))
                    .fixedSize(horizontal: false, vertical: true)
                Text(L("保留目前 FIR 的 A／B 路徑。測試音直送選取輸出，暫時旁路 Bass Management、ISO 226 和 Dolby 格式增益。",
                       "Preserves the active FIR A/B path. Test tones go directly to the selected output, temporarily bypassing Bass Management, ISO 226, and Dolby format gain.",
                       language: appLanguage))
                    .font(.interfaceCaption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    Picker(L("中置參考", "Center Reference", language: appLanguage), selection: Binding(get: { reference?.channelID }, set: {
                        referenceID = $0
                        referenceBoostDB = 0
                        conditionsConfirmed = false
                    })) {
                        if references.isEmpty { Text(L("請先設定中置 C", "Configure Center (C) first", language: appLanguage)).tag(String?.none) }
                        ForEach(references, id: \.channelID) { Text($0.displayName).tag(Optional($0.channelID)) }
                    }
                    Picker(L("獨立 LFE", "Dedicated LFE", language: appLanguage), selection: Binding(get: { low?.channelID }, set: {
                        lowID = $0
                        trialOverride = nil
                        conditionsConfirmed = false
                    })) {
                        if lows.isEmpty { Text(L("請先設定 LFE 輸出", "Configure LFE output first", language: appLanguage)).tag(String?.none) }
                        ForEach(lows, id: \.channelID) { Text($0.displayName).tag(Optional($0.channelID)) }
                    }
                    LFEInBandMeasurementControls(automatic: $automatic, signalDBFS: $signalDBFS,
                        referenceBoostDB: $referenceBoostDB,
                        trialTrimDB: Binding(get: { trialTrim }, set: { trialOverride = $0 }),
                        maximumRounds: $maximumRounds, alignmentStartHz: $alignmentStartHz,
                        alignmentEndHz: $alignmentEndHz, referenceTrimDB: referenceTrim, appliedTrimDB: appliedTrim)
                    Toggle(L("已確認聆聽位置、麥克風方向和超低音旋鈕位置",
                             "Confirmed listening position, microphone orientation, and subwoofer dial settings",
                             language: appLanguage), isOn: $conditionsConfirmed)
                    Button(automatic
                           ? L("開始自動適應量測（會發聲）", "Start Auto-Adaptive Measurement (Plays Audio)", language: appLanguage)
                           : L("量測中置與 LFE ×2（會發聲）", "Measure Center & LFE ×2 (Plays Audio)", language: appLanguage)) {
                        guard let reference, let low else { return }
                        calibration.startLFEInBand(router: router, reference: reference, low: low,
                            signalDBFS: signalDBFS, trialTrimDB: trialTrim,
                            referenceProbeBoostDB: referenceBoostDB, automatic: automatic,
                            maximumRounds: maximumRounds, alignmentBandCenters: alignmentBands,
                            delaySeconds: delaySeconds)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ready || !conditionsConfirmed || reference == nil || low == nil
                        || !LFEInBandCalibration.signalRange.contains(signalDBFS)
                        || !LFEInBandCalibration.trialTrimRange.contains(trialTrim)
                        || !LFEInBandCalibration.validAlignmentBands(alignmentBands)
                        || !(0...LFEInBandCalibration.maximumReferenceBoostDB(trimDB: referenceTrim)).contains(referenceBoostDB))
                }
                .disabled(calibration.isAnyCalibrationActive)
                Button(L("用本組既有錄音檢查固定頻帶（不發聲）", "Check Fixed Bands from Existing Group Recordings (Silent)", language: appLanguage)) {
                    guard let reference, let low else { return }
                    if let review = calibration.inBandHistoricalReview(reference: reference, low: low, bands: alignmentBands) {
                        historicalReview = review
                    } else {
                        calibration.workbenchStatus = L(
                            "本組同條件錄音尚無完整的固定頻帶資料，請依上方設定重新量測。",
                            "No complete fixed-band data in matching-condition recordings for this group; measure again with the settings above."
                        )
                    }
                }.disabled(calibration.isAnyCalibrationActive || reference == nil || low == nil)
                Text(calibration.workbenchStatus).font(.interfaceCaption).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let low, let reference, let attempt = latestAttempt,
                   let report = attempt.lfeInBandReport {
                    let applicationReport = calibration.inBandApplicationReport(low: low, attempt: attempt) ?? report
                    let appliedReport = selectedChannel?.lfeInBandAlignment
                    let alreadyApplied = appliedReport?.sameCapturedData(as: report) == true
                    Text(attempt.createdAt, format: .dateTime.year().month().day().hour().minute())
                        .font(.interfaceCaption).foregroundStyle(.secondary)
                    LFEInBandReportView(report: alreadyApplied ? (appliedReport ?? applicationReport)
                        : (qualityAttemptID == attempt.id ? (qualityReport ?? applicationReport) : applicationReport))
                    if let qualityMessage {
                        Text(qualityMessage).font(.interfaceCaption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(router.dolbyLFEBoostActive
                         ? L("Router 的 Dolby +10 dB 已啟用。",
                             "Router's Dolby +10 dB is active.",
                             language: appLanguage)
                         : L("Router 的 Dolby +10 dB 目前關閉。預計 .1 差值以播放鏈有一次 +10 dB 計算。",
                             "Router's Dolby +10 dB is currently off. Projected .1 delta assumes one +10 dB boost in the playback chain.",
                             language: appLanguage))
                        .font(.interfaceCaption).foregroundStyle(.secondary)
                    let canApply = calibration.inBandCanApply(router: router, reference: reference, low: low, attempt: attempt)
                    if alreadyApplied {
                        Label(L("已套用這份帶內基準", "This in-band baseline is applied", language: appLanguage), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        if calibration.lfeLevelApplyUndo?.profileID == calibration.activeProfile.id {
                            Button(L("復原本次電平套用", "Undo Level Application", language: appLanguage)) { calibration.restoreLFELevelApplication() }
                                .disabled(calibration.isAnyCalibrationActive)
                        }
                    } else if applicationReport.canApply {
                        if report.shapeWithinTolerance == false {
                            Toggle(L("接受頻響差異，只套用電平基準", "Accept response shape difference and apply level baseline only", language: appLanguage), isOn: $acceptShapeDifference)
                            Text(L("只改整體電平，頻帶間的差異仍會存在；低頻管理合流與 After 仍需另外驗證。",
                                   "Changes overall level only; band-to-band differences will remain. Bass Management summation and After still require separate verification.",
                                   language: appLanguage))
                                .font(.interfaceCaption).foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button(report.shapeWithinTolerance == false
                               ? L("只套用電平基準", "Apply Level Baseline Only", language: appLanguage)
                               : L("套用帶內基準", "Apply In-Band Baseline", language: appLanguage)) {
                            calibration.applyLFEInBand(router: router, reference: reference, low: low, attempt: attempt)
                        }
                        .disabled(!ready || !canApply || !conditionsConfirmed
                            || (report.shapeWithinTolerance == false && !acceptShapeDifference)
                            || (report.alignmentBandCenters != nil && report.alignmentBandCenters != alignmentBands)
                            || signalDBFS != report.probeRMSDBFS
                            || trialTrim != (report.subLevelCeilingDB ?? report.trialTrimDB)
                            || (report.subLevelCeilingDB == nil && referenceBoostDB != report.effectiveReferenceProbeBoostDB))
                        if signalDBFS != report.probeRMSDBFS
                            || (report.alignmentBandCenters != nil && report.alignmentBandCenters != alignmentBands)
                            || trialTrim != (report.subLevelCeilingDB ?? report.trialTrimDB)
                            || (report.subLevelCeilingDB == nil && referenceBoostDB != report.effectiveReferenceProbeBoostDB) {
                            Text(L("測試設定已變動，請重新量測，或恢復這份結果的測試設定後套用。",
                                   "Test settings have changed; measure again or restore this result's test settings before applying.",
                                   language: appLanguage))
                                .font(.interfaceCaption).foregroundStyle(.orange)
                        }
                        Text(L("這會取代目前的低頻配對和 LFE Realtime Trim。播放 .1 時由 Dolby 增益提供帶內 +10 dB。",
                               "This replaces the current low-frequency match and LFE Realtime Trim. During .1 playback, Dolby gain provides the in-band +10 dB.",
                               language: appLanguage))
                            .font(.interfaceCaption).foregroundStyle(.secondary)
                        if !canApply && !calibration.isAnyCalibrationActive {
                            Text(calibration.activeProfile.playbackDSPEnabled == true
                                 ? L("量測與目前參考或播放條件不一致，請重測。",
                                     "Measurement does not match the current reference or playback conditions; please retake.",
                                     language: appLanguage)
                                 : L("套用前，請啟用此 Profile 的輸出校正並重測。",
                                     "Enable Output Correction for this Profile and retake before applying.",
                                     language: appLanguage))
                                .font(.interfaceCaption).foregroundStyle(.orange)
                        }
                    }
                }
            }.padding(8)
        }
        .sheet(item: $historicalReview) { review in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L("既有錄音 · 固定頻帶離線檢查", "Existing Recordings · Offline Fixed-Band Check", language: appLanguage)).font(.interfaceHeadline)
                    Text(review.createdAt, format: .dateTime.year().month().day().hour().minute())
                    Text(L("自動選取本組相同條件下、固定頻帶品質最好的錄音。這是歷史資料的診斷，不發聲、不更改原結果或播放配對；套用資格仍以主畫面的來源檢查為準。",
                           "Automatically selects the recording with the best fixed-band quality under matching conditions in this group. This is a read-only historical diagnostic—no audio is played and no results or playback alignment are changed; apply eligibility still follows the main screen check.",
                           language: appLanguage))
                        .font(.interfaceCaption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    LFEInBandReportView(report: review.report)
                    Button(L("關閉", "Close", language: appLanguage)) { historicalReview = nil }
                }.padding(22)
            }.frame(minWidth: 520, idealWidth: 860, minHeight: 550)
        }
        .task(id: qualityTaskID) {
            if !controlsInitialized {
                if let rms = latestAttempt?.lfeInBandReport?.probeRMSDBFS,
                   LFEInBandCalibration.signalRange.contains(rms) { signalDBFS = rms }
                if let selected = latestAttempt?.lfeInBandReport?.alignmentBandCenters,
                   LFEInBandCalibration.validAlignmentBands(selected),
                   let first = selected.first, let last = selected.last {
                    alignmentStartHz = first
                    alignmentEndHz = last
                }
                controlsInitialized = true
            }
            qualityReport = nil
            qualityAttemptID = nil
            qualityMessage = nil
            acceptShapeDifference = false
            guard !calibration.isAnyCalibrationActive, let attempt = latestAttempt,
                  let report = attempt.lfeInBandReport, !report.hasSeparateQuality else { return }
            qualityMessage = L("正在從保存錄音補算兩路品質…", "Computing per-channel quality from saved recordings…")
            do {
                let enriched = try await calibration.inBandSeparateQuality(attempt: attempt)
                guard !Task.isCancelled else { return }
                qualityReport = enriched
                qualityAttemptID = attempt.id
                qualityMessage = L(
                    "舊錄音的品質欄使用目前選定的麥克風校正檔補算；原本的電平和套用資格保留。",
                    "Quality columns for prior recordings were computed using the currently selected mic calibration file; original levels and apply eligibility are preserved."
                )
            } catch {
                guard !Task.isCancelled else { return }
                qualityMessage = error.localizedDescription
            }
        }
        .onChange(of: calibration.activeProfile.id) { _, _ in
            trialOverride = nil
            conditionsConfirmed = false
            referenceID = nil
            lowID = nil
            referenceBoostDB = 0
            controlsInitialized = false
        }
        .onChange(of: referenceTrim) { _, newTrim in
            referenceBoostDB = min(referenceBoostDB, LFEInBandCalibration.maximumReferenceBoostDB(trimDB: newTrim))
            conditionsConfirmed = false
        }
        .onChange(of: alignmentBands) { _, _ in
            conditionsConfirmed = false
            acceptShapeDifference = false
        }
        .onChange(of: calibration.workbenchNavigationID) { _, _ in
            conditionsConfirmed = false
            lowID = nil
            trialOverride = nil
        }
    }

}
