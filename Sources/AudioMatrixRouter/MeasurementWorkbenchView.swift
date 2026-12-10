import AudioMatrixCore
import SwiftUI

/// One mounted capture surface; owners and results live in the workspace,
/// never in this view's lifetime. Switching pages cannot restart a sweep.
struct MeasurementWorkbenchView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var router: RouterStore
    var setupReady: Bool
    var showSetup: () -> Void
    var showDRC: () -> Void
    var showCorrection: () -> Void
    @State private var options = WorkbenchMeasurementOptions()
    @State private var levelMatchReferenceID = ""
    @State private var levelMatchLowID = ""
    @State private var conditionsConfirmed = false
    @State private var masterStart = -36.0
    @State private var masterEnd = -18.0
    @State private var masterStep = 6.0
    @State private var showProgramRecording = false
    @State private var showAutomation = false
    @AppStorage("loudnessPreviewReferencePhon") private var referencePhon = 80.0

    private var targets: [LevelCalibrationTarget] {
        (purpose == .bassAfter ? calibration.bassWorkbenchTargets(router: router) : calibration.workbenchTargets(router: router, allowBassManagedSub: purpose == .level))
            .filter { calibration.workbenchRequestedChannelIDs?.contains($0.channelID) ?? true }
    }
    private var blocked: Bool { !setupReady || calibration.isBackupRestoreBlocked }
    private var purpose: MeasurementPurpose { calibration.workbenchPurpose }
    private var measurementOptions: WorkbenchMeasurementOptions {
        var result = options
        result.signalDBFS = min(signalRange.upperBound, max(signalRange.lowerBound, result.signalDBFS))
        result.referencePhon = referencePhon
        result.lowFrequencyLevelProbeAttenuationDB = calibration.activeProfile.effectiveLowFrequencyLevelProbeAttenuationDB
        return result
    }
    private var signalRange: ClosedRange<Double> {
        switch purpose {
        case .level: return -60 ... -20
        case .loudness: return -50 ... -12
        default: return -50 ... -18
        }
    }
    private var group: MeasurementWorkbenchGroup? { calibration.workbenchGroup }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                Button(L("中置與 LFE 自動校準…", "Center & LFE Auto Calibration…", language: appLanguage), systemImage: "wand.and.stars") { showAutomation = true }
                    .help(L("查看簡易流程、設定進階限制，或連接本機模型。", "View the simple flow, configure advanced limits, or connect a local model.", language: appLanguage))
                if !setupReady {
                    HStack {
                        Label(L("請先完成麥克風、校正檔、位置與輸出角色設定。", "Please complete microphone, calibration file, position, and output role setup first.", language: appLanguage), systemImage: "exclamationmark.triangle.fill")
                        Button(L("前往設定", "Go to Setup", language: appLanguage), action: showSetup)
                    }.foregroundStyle(.orange)
                }
                configuration
                if purpose == .lfeInBand {
                    LFEInBandWorkbenchView(calibration: calibration, router: router,
                        ready: !blocked, delaySeconds: options.delaySeconds)
                } else {
                    controls
                    if purpose == .level { lowFrequencyLevelMatchPanel }
                    resultList
                }
                if purpose == .bassAfter {
                    BassWorkbenchResultsView(calibration: calibration, router: router, targets: targets,
                        options: measurementOptions, canStart: !blocked && conditionsConfirmed,
                        showCorrection: showCorrection)
                }
                if purpose == .timing || purpose == .timingAfter {
                    CommonTimingCalibrationView(calibration: calibration, router: router,
                        targets: targets, setupReady: setupReady, workbenchResultsOnly: true)
                }
                if purpose == .loudness { loudnessResults }
                nextSteps
                history
            }.padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            if calibration.workbenchBusy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(liveStatus).font(.interfaceCaption).lineLimit(2)
                    Spacer()
                    Button(L("立即停止", "Stop Now", language: appLanguage), role: .destructive) { calibration.stopWorkbench(router: router) }
                }.padding(12).background(.regularMaterial)
            }
        }
        .onAppear {
            options = calibration.workbenchOptions
            if calibration.workbenchGroup == nil {
                calibration.workbenchGroupID = calibration.workspace.measurementWorkbenchGroups.last { $0.profileID == calibration.activeProfile.id }?.id
            }
            selectReference()
            seedTimingAfterOptions()
        }
        .onDisappear { calibration.workbenchOptions = options }
        .sheet(isPresented: $showAutomation) {
            AutomaticCalibrationView(automation: calibration.automatic, calibration: calibration, router: router)
        }
        .sheet(isPresented: $showProgramRecording) {
            ProgramRecordingView(router: router, calibration: calibration, recorder: router.programRecording)
        }
        .onChange(of: calibration.workbenchNavigationID) { _, _ in
            options = calibration.workbenchOptions
            conditionsConfirmed = false
            selectReference()
            seedTimingAfterOptions()
        }
        .onChange(of: calibration.activeProfile.id) { _, _ in
            calibration.workbenchGroupID = calibration.workspace.measurementWorkbenchGroups.last { $0.profileID == calibration.activeProfile.id }?.id
            conditionsConfirmed = false; selectReference()
        }
        .onChange(of: calibration.workbenchGroupID) { _, _ in conditionsConfirmed = false }
        .onChange(of: calibration.workbenchPurpose) { _, value in
            conditionsConfirmed = false
            seedTimingAfterOptions()
        }
    }

    private func seedTimingAfterOptions() {
        guard purpose == .timingAfter, let batch = calibration.activeProfile.commonTimingCaptureBatch else { return }
        options.referenceID = batch.context.referenceChannelID
        options.signalDBFS = batch.context.levelDBFS
        options.crossoverHz = batch.context.crossoverHz
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L("量測工作台", "Measurement Workbench", language: appLanguage), systemImage: "waveform.and.mic").font(.interfaceTitle2.bold())
                Spacer()
                Picker(L("量測組", "Measurement Group", language: appLanguage), selection: $calibration.workbenchGroupID) {
                    Text(L("尚未建立", "Not Created", language: appLanguage)).tag(Optional<UUID>.none)
                    ForEach(calibration.workspace.measurementWorkbenchGroups.filter { $0.profileID == calibration.activeProfile.id }.reversed()) { group in
                        Text(L("\(group.name) · \(group.attempts.count) 筆",
                               "\(group.name) · \(group.attempts.count) entries",
                               language: appLanguage)).tag(Optional(group.id))
                    }
                }.frame(maxWidth: 420).disabled(calibration.isAnyCalibrationActive)
                Button(L("新量測組", "New Group", language: appLanguage)) { calibration.newWorkbenchGroup() }.disabled(calibration.isAnyCalibrationActive)
            }
            Text(L("同組保存一般聲道、LFE／SUB 和補量。量測只取得證據；套用修正與 After 驗證是下一步。",
                   "Save main channels, LFE/SUB, and retakes in the same group. Measurements only collect evidence; applying corrections and After verification come next.",
                   language: appLanguage))
                .foregroundStyle(.secondary)
            Button(L("同步錄音／分析（目前播放＋麥克風）", "Program Recording / Analysis (Playback + Mic)", language: appLanguage), systemImage: "record.circle") {
                showProgramRecording = true
            }.help(L("被動錄下目前播放與麥克風，保存設定和基本頻譜供進一步分析；不會播放測試音。",
                     "Passively record current playback and microphone, saving settings and basic spectra for further analysis; does not play test tones.",
                     language: appLanguage))
            Picker(L("目的", "Purpose", language: appLanguage), selection: $calibration.workbenchPurpose) {
                ForEach(MeasurementPurpose.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).disabled(calibration.isAnyCalibrationActive)
            if let selected = calibration.workbenchRequestedChannelIDs {
                HStack {
                    Text(L("由原頁面預選 \(selected.count) 個輸出；位置已帶入。",
                           "\(selected.count) output(s) preselected from the source page; position carried over.",
                           language: appLanguage))
                    Button(L("顯示所有 routed 輸出", "Show All Routed Outputs", language: appLanguage)) { calibration.workbenchRequestedChannelIDs = nil }
                        .disabled(calibration.isAnyCalibrationActive)
                }.font(.interfaceCaption)
            }
        }
    }

    private var configuration: some View {
        GroupBox(L("1 · 本次條件", "1 · Session Conditions", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 10) {
                Picker(L("聆聽位置", "Listening Position", language: appLanguage), selection: Binding(get: { calibration.activeProfile.measurementPositionID },
                    set: { if let id = $0 { calibration.selectMeasurementPosition(id); conditionsConfirmed = false } })) {
                    Text(L("請選位置", "Select Position", language: appLanguage)).tag(Optional<MeasurementPositionID>.none)
                    ForEach(calibration.workspace.measurementPositions) { Text($0.name).tag(Optional($0.id)) }
                }.frame(maxWidth: 520)
                if purpose == .before || purpose == .timing || purpose == .timingAfter || purpose == .bassAfter {
                    Picker(L("固定主聲道參考", "Fixed Main Channel Reference", language: appLanguage), selection: $options.referenceID) {
                        Text(L("請選全頻輸出", "Select Full-Range Output", language: appLanguage)).tag("")
                        ForEach(calibration.workbenchTargets(router: router).filter { !$0.role.isLowFrequency }, id: \.channelID) { Text($0.displayName).tag($0.channelID) }
                    }.frame(maxWidth: 520).disabled(purpose == .timingAfter)
                    Text(purpose == .bassAfter
                        ? L("主聲道先／後播 pilot；目標 ESS 經實際分頻。分別量高通、轉送 SUB、兩者合流，各兩次；參考與 ESS 不重疊。",
                            "Main channel plays pre/post pilot; target ESS passes through the active crossover. Measures high-pass, routed SUB, and combined sum twice each; reference and ESS do not overlap.",
                            language: appLanguage)
                        : String(format: L("主聲道播前／後 pilot → 目標單獨播 ESS；兩者不重疊。Pilot ≤ %.0f dBFS。",
                                           "Main channel plays pre/post pilot → target plays ESS solo; no overlap. Pilot ≤ %.0f dBFS.",
                                           language: appLanguage), min(-24, options.signalDBFS)))
                        .font(.interfaceCaption).foregroundStyle(.secondary)
                        .help(L("同組不代表同時發聲。新版 LFE／SUB Before 與外部參考 After 會先播放主聲道前後 pilot，中間保持目標 ESS 靜音；預檢通過才開始正測，正測仍再檢查品質。預檢沿用完整錄音長度，含幾秒安靜等待。",
                                "Same group does not mean simultaneous playback. New LFE/SUB Before and external-reference After first run a preflight with main-channel pre/post pilots while keeping target ESS silent; main capture runs only if preflight passes and still checks quality. Preflight uses the full capture length including several seconds of quiet wait.",
                                language: appLanguage))
                }
                if purpose == .firAfter {
                    Text(L("使用目前已 Stage 的每聲道 FIR 與其 Before 參考／電平；不自動停止 Router 或重載 bank。",
                           "Uses each channel's currently staged FIR and its Before reference/level; will not automatically stop the Router or reload the bank.",
                           language: appLanguage))
                        .font(.interfaceCaption).foregroundStyle(.orange)
                    Toggle(L("補償 Bank Pre-Trim 測試電平（僅限全頻，上限 −18 dBFS）",
                             "Compensate Bank Pre-Trim Test Level (Full-Range Only, Cap −18 dBFS)",
                             language: appLanguage), isOn: $options.compensateFIRPreTrim)
                    Text(L("啟用時僅在安全餘裕內把全頻 After 掃頻提高至多抵消目前 Bank Pre-Trim（不超過 −18 dBFS，實際進喇叭電平仍 ≤ Before）；解卷積自動扣回激勵增益差，讓靈敏度較低的環繞／天空也能滿足 20 dB SNR 門檻。LFE 固定維持原電平。",
                           "When enabled, raises full-range After sweep within safe headroom by up to the active Bank Pre-Trim (capped at −18 dBFS, so actual speaker level stays ≤ Before); deconvolution automatically deducts the excitation offset so lower-sensitivity surrounds/heights can meet the 20 dB SNR threshold. LFE always stays at the original level.",
                           language: appLanguage))
                        .font(.interfaceCaption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let expected = calibration.workbenchExpectedFilterID {
                        Text(L("核對原頁面 FIR：\(expected.rawValue.prefix(8))；不相符時拒絕開始。",
                               "Checking source-page FIR: \(expected.rawValue.prefix(8)); refuses to start on mismatch.",
                               language: appLanguage))
                            .font(.interfaceCaption2)
                        Button(L("改驗證目前整個 staged bank", "Verify Entire Active Staged Bank Instead", language: appLanguage)) {
                            calibration.workbenchExpectedFilterID = nil
                            calibration.workbenchRequestedChannelIDs = nil
                        }
                    }
                }
                if purpose == .bassAfter {
                    Text(L("保留當前 Bass／FIR A 或 B／Delay／Polarity／All-pass／輸出音量；動態 Loudness 旁路。測的是轉送低頻的聲學交越，不是 LFE .1 的 +10 dB 音壓校準。失敗即停，回來後手動補單項。",
                           "Preserves active Bass, FIR A/B, Delay, Polarity, All-pass, and output levels; dynamic Loudness is bypassed. Measures acoustic crossover of redirected bass, not LFE .1 +10 dB level calibration. Stops on failure so you can manually retake individual items.",
                           language: appLanguage))
                        .font(.interfaceCaption).foregroundStyle(.orange)
                        .help(L("三項結果保留絕對相對增益與共同主聲道時間參考，不會各自正規化或把各自 arrival 拉到零。更換 Master、分頻、SUB、FIR、Timing、麥克風或位置後須重新取同條件證據。僅重新補錄失敗項不會清除其他成功資料。",
                                "All three results preserve absolute relative gain and the shared main-channel time reference without per-item normalization or zeroing individual arrivals. Retake matching-condition evidence after changing Master, crossover, SUB, FIR, Timing, mic, or position. Retaking only failed items preserves passing data.",
                                language: appLanguage))
                    Picker(L("市電交流聲單頻排除（手動可選）", "Mains Hum Single-Bin Exclusion (Manual Option)", language: appLanguage), selection: $options.mainsHumExclusion) {
                        ForEach(MainsHumFrequencyExclusion.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .frame(maxWidth: 480)
                    Text(L("僅在手動 Bass After 重複性與交越評估時略過 50 或 60 Hz（±1.5 Hz）單一 FFT 頻點，避免環境市電哼聲干擾高通衰減區；預設不排除，自動校準亦不啟用，啟用時報告會明確註記。",
                           "Skips only the 50 or 60 Hz (±1.5 Hz) FFT bin during manual Bass After repeatability and crossover evaluation so ambient mains hum does not corrupt the high-pass roll-off region; off by default, never enabled in Auto Calibration, and explicitly noted in reports when used.",
                           language: appLanguage))
                        .font(.interfaceCaption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup(L("進階：倒數、電平、重試與響度參數", "Advanced: Countdown, Level, Retries & Loudness", language: appLanguage)) {
                    VStack(alignment: .leading, spacing: 9) {
                        Stepper(L("每顆開始前倒數 \(options.delaySeconds) 秒", "Countdown before each speaker: \(options.delaySeconds) s", language: appLanguage), value: $options.delaySeconds, in: 0...120, step: 5)
                        if purpose != .firAfter && purpose != .lfeInBand {
                            HStack {
                                Text(L("測試音", "Test Tone", language: appLanguage))
                                Slider(value: Binding(get: { measurementOptions.signalDBFS }, set: { options.signalDBFS = $0 }), in: signalRange, step: 1).frame(maxWidth: 260)
                                Text("\(measurementOptions.signalDBFS, specifier: "%.0f") dBFS")
                            }.help(L("不會因品質不過自動加大電平。Level 使用全頻 500–2000 Hz／低頻 40–80 Hz 頻帶粉紅噪音；Before 使用角色頻帶 ESS。量測時旁路動態 Loudness。切換用途時電平限制依該量測協定，畫面顯示實際送出的設定。",
                                     "Level is never raised automatically on quality failure. Level uses 500–2000 Hz full-range / 40–80 Hz low-frequency band-limited pink noise; Before uses role-banded ESS. Dynamic Loudness is bypassed during measurement. Level limits follow the selected protocol and display the actual sent setting.",
                                     language: appLanguage))
                        }
                        if purpose == .before {
                            Picker(L("一般聲道 ESS 長度", "Main Channel ESS Duration", language: appLanguage), selection: $options.durationSeconds) {
                                ForEach([1.0, 2.0, 3.0, 4.0], id: \.self) { seconds in
                                    Text(seconds == 1
                                         ? L("1 秒（僅幅頻）", "1 s (magnitude only)", language: appLanguage)
                                         : String(format: L("%.0f 秒", "%.0f s", language: appLanguage), seconds)).tag(seconds)
                                }
                            }.frame(maxWidth: 360)
                            Text(L("LFE／SUB 固定 4 秒，維持低頻協定；一般聲道預設 4 秒。不因縮短而放寬品質門檻。",
                                   "LFE/SUB is fixed at 4 s to preserve the low-frequency protocol; main channels default to 4 s. Shorter sweeps do not relax quality gates.",
                                   language: appLanguage))
                                .font(.interfaceCaption2).foregroundStyle(.secondary)
                        }
                        if purpose == .timing || purpose == .timingAfter {
                            CommonTimingAttemptLimitInput(maximumAttempts: $options.maximumAttempts, blocked: blocked)
                            HStack {
                                Text(L("交越評估頻率", "Crossover Evaluation Frequency", language: appLanguage))
                                TextField("Hz", value: $options.crossoverHz, format: .number).frame(width: 90)
                                Text(L("Hz（30–200）", "Hz (30–200)", language: appLanguage))
                            }
                            Text(L("一般聲道可在上限內重試；LFE／SUB 第一次品質失敗即停，不耗完上限。參考缺配對時會先補參考；要重測參考請建立新組，不能沿用其他聲道的舊相對證據。",
                                   "Main channels may retry up to the limit; LFE/SUB stops on the first quality failure without exhausting retries. Missing reference pairs are captured first; create a new group to retake the reference instead of reusing prior relative evidence.",
                                   language: appLanguage))
                                .font(.interfaceCaption2).foregroundStyle(.orange)
                        }
                        if purpose == .loudness { loudnessSettings }
                    }.padding(.top, 8)
                }
            }.padding(8).disabled(calibration.isAnyCalibrationActive)
        }
    }

    private var loudnessSettings: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(L("一般聲道頻率", "Main Channel Frequency", language: appLanguage))
                TextField("Hz", value: $options.frequencyHz, format: .number).frame(width: 90)
                Text(L("Hz；低頻固定 63 Hz", "Hz; low-frequency fixed at 63 Hz", language: appLanguage))
            }
            HStack {
                Text(L("Master 階梯", "Master Ladder", language: appLanguage))
                TextField(L("起點", "Start", language: appLanguage), value: $masterStart, format: .number).frame(width: 70)
                Text("→")
                TextField(L("終點", "End", language: appLanguage), value: $masterEnd, format: .number).frame(width: 70)
                Text(L("間距", "Step", language: appLanguage))
                TextField("dB", value: $masterStep, format: .number).frame(width: 65)
                Text("dB")
            }
            HStack {
                Text(L("單點補量 Master", "Single-Point Retake Master", language: appLanguage))
                TextField("dB", value: $options.masterDB, format: .number).frame(width: 90)
                Text(String(format: L("dB（−48 至當前上限 %.1f）", "dB (−48 to current limit %.1f)", language: appLanguage), router.masterUpperLimitDB))
            }
            Toggle(L("我有獨立絕對 SPL 校準，使用 offset", "I have an independent absolute SPL calibration; use offset", language: appLanguage), isOn: $options.absoluteSPL)
            if options.absoluteSPL {
                TextField("SPL offset dB", value: $options.splOffsetDB, format: .number).frame(width: 200)
            }
            Text(L("頻率響應校正檔本身不代表絕對 SPL。沒有可靠 offset 時只顯示 mic dBFS；ISO 換算是純音估計，不是音樂整體主觀響度。每點完成即保存；結束恢復原 Master。",
                   "A frequency-response calibration file alone does not provide absolute SPL. Without a reliable offset, only mic dBFS is shown; ISO conversion is a pure-tone estimate, not overall perceived music loudness. Each point is saved on completion, and the original Master is restored afterward.",
                   language: appLanguage))
                .font(.interfaceCaption2).foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        GroupBox(L("2 · 選擇開始哪一批（會發聲）", "2 · Choose Batch to Start (Plays Audio)", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 9) {
                Toggle(L("確認麥克風位置／方向、喇叭與硬體音量未改；若有變動請建立新組",
                         "Confirm mic position/orientation, speakers, and hardware volume are unchanged; create a new group if anything changed",
                         language: appLanguage), isOn: $conditionsConfirmed)
                    .disabled(calibration.isAnyCalibrationActive)
                if purpose == .loudness {
                    Text(L("請在下方選一顆『量階梯』或『補此點』，避免所有喇叭依序升高 Master。",
                           "Select a single speaker below to \"Measure Ladder\" or \"Retake Point\" to avoid stepping Master up across all speakers sequentially.",
                           language: appLanguage))
                        .font(.interfaceCaption).foregroundStyle(.secondary)
                } else if purpose == .bassAfter {
                    Button(L("開始全部 \(targets.count) 組主聲道→SUB（每組 6 次 ESS，會發聲）",
                             "Start All \(targets.count) Main→SUB Pairs (6 ESS each, Plays Audio)",
                             language: appLanguage)) {
                        start(targets)
                    }.buttonStyle(.borderedProminent).disabled(blocked || !conditionsConfirmed || targets.isEmpty)
                } else {
                    HStack {
                        Button(L("開始一般聲道 ×\(targets.filter { !$0.role.isLowFrequency }.count)",
                                 "Start Main Channels ×\(targets.filter { !$0.role.isLowFrequency }.count)",
                                 language: appLanguage)) {
                            start(targets.filter { !$0.role.isLowFrequency })
                        }.buttonStyle(.borderedProminent).disabled(blocked || !conditionsConfirmed || !targets.contains { !$0.role.isLowFrequency })
                        Button(L("開始 LFE／SUB ×\(targets.filter { $0.role.isLowFrequency }.count)",
                                 "Start LFE/SUB ×\(targets.filter { $0.role.isLowFrequency }.count)",
                                 language: appLanguage)) {
                            start(targets.filter { $0.role.isLowFrequency })
                        }.disabled(blocked || !conditionsConfirmed || !targets.contains { $0.role.isLowFrequency })
                    }
                }
                if calibration.workbenchBusy {
                    HStack {
                        ProgressView().controlSize(.small)
                        Button(L("立即停止", "Stop Now", language: appLanguage), role: .destructive) { calibration.stopWorkbench(router: router) }
                    }
                    Text(liveStatus).font(.interfaceCaption)
                }
                Text(calibration.workbenchStatus).font(.interfaceCaption).textSelection(.enabled)
                Text(purpose == .bassAfter
                    ? L("先選單顆較易確認聲音與品質。合流測試只使用所選主聲道與 SUB。",
                        "Starting with one speaker makes it easier to verify sound and quality. Summation tests use only the selected main channel and SUB.",
                        language: appLanguage)
                    : purpose == .level
                    ? L("一般與低頻可分開量。要配對兩者，使用下方同一輪的參考與低頻量測。",
                        "Main and low-frequency channels can be measured separately. To match their levels, use the same-session paired measurement below.",
                        language: appLanguage)
                    : L("一般與低頻不自動接續。單顆補量只更新該顆／該位置，失敗不沿用舊 PASS。",
                        "Main and low-frequency batches do not auto-chain. Single-speaker retakes update only that speaker/position, and failures never carry over a prior PASS.",
                        language: appLanguage))
                    .font(.interfaceCaption2).foregroundStyle(.secondary)
                if purpose == .before || purpose == .timing || purpose == .firAfter || purpose == .timingAfter {
                    Text(L("新版低頻流程先做主聲道 pilot 預檢（含完整靜音等待視窗）；通過才播目標 ESS。舊 After 來源若無外部參考，仍沿用舊協定。預檢 Raw 會另存，不算作 Before／After 的獨立測次。",
                           "The new low-frequency flow runs a main-channel pilot preflight first (including the full quiet wait window) before playing the target ESS. Legacy After sources without an external reference continue using the legacy protocol. Preflight Raw files are saved separately and do not count as Before/After takes.",
                           language: appLanguage))
                        .font(.interfaceCaption2).foregroundStyle(.secondary)
                }
            }.padding(8)
        }
    }

    private var lowFrequencyProbeAttenuation: Binding<Double> {
        Binding(get: { calibration.activeProfile.effectiveLowFrequencyLevelProbeAttenuationDB },
                set: { value in
                    guard !calibration.isBackupRestoreBlocked,
                          LowFrequencyLevelAlignment.baseRange.contains(value) else { return }
                    calibration.updateActiveProfile { $0.lowFrequencyLevelProbeAttenuationDB = value }
                })
    }

    private var lowFrequencyLevelMatchPanel: some View {
        let allTargets = calibration.workbenchTargets(router: router, allowBassManagedSub: true)
        let mains = allTargets.filter { !$0.role.isLowFrequency }
        let lows = allTargets.filter { $0.role.isLowFrequency }
        let mainLevels = Dictionary(uniqueKeysWithValues: calibration.activeProfile.channels.compactMap { channel in
            channel.automaticRelativeLevelDBFS.map { (channel.id, $0) }
        })
        let quietest = mains.min { (mainLevels[$0.channelID] ?? .infinity) < (mainLevels[$1.channelID] ?? .infinity) }
        let reference = mains.first { $0.channelID == levelMatchReferenceID } ?? quietest
        let low = lows.first { $0.channelID == levelMatchLowID }
            ?? lows.first { $0.channelID == calibration.workbenchRequestedChannelID } ?? lows.first
        let settings = measurementOptions
        return GroupBox(L("一般聲道 ↔ LFE／SUB 音壓配對", "Main Channel ↔ LFE/SUB Level Match", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("保持麥克風位置，先量參考聲道 500–2000 Hz 粉紅噪音，再量所選低頻輸出 40–80 Hz 粉紅噪音。使用麥克風校正後的相對頻帶電平。",
                       "Keep microphone position fixed; measure the reference channel with 500–2000 Hz pink noise first, then the selected low-frequency output with 40–80 Hz pink noise. Uses mic-calibrated relative band levels.",
                       language: appLanguage))
                HStack {
                    Text(L("低頻量測基礎衰減", "Low-Frequency Base Attenuation", language: appLanguage))
                    TextField("dB", value: lowFrequencyProbeAttenuation, format: .number)
                        .frame(width: 76)
                    Stepper("dB", value: lowFrequencyProbeAttenuation,
                            in: LowFrequencyLevelAlignment.baseRange, step: 1)
                    Text(String(format: L("實際測試音 %.1f dBFS", "Actual test tone %.1f dBFS", language: appLanguage),
                                settings.signalDBFS + settings.lowFrequencyLevelProbeAttenuationDB))
                        .monospacedDigit()
                }
                .disabled(calibration.isBackupRestoreBlocked)
                .help(L("設定範圍 −60…0 dB，影響此 Profile 的低頻 40–80 Hz 粉紅噪音 Level 測試音。調整這欄不會立即改變播放。",
                        "Range −60…0 dB; affects the 40–80 Hz pink noise Level test tone for this Profile. Changing this field does not immediately alter playback.",
                        language: appLanguage))
                Picker(L("一般聲道參考", "Main Channel Reference", language: appLanguage), selection: Binding(get: { reference?.channelID ?? "" }, set: { levelMatchReferenceID = $0 })) {
                    ForEach(mains, id: \.channelID) { Text($0.displayName).tag($0.channelID) }
                }
                .disabled(calibration.workbenchBusy || mains.isEmpty)
                Picker(L("低頻輸出", "Low-Frequency Output", language: appLanguage), selection: Binding(get: { low?.channelID ?? "" }, set: { levelMatchLowID = $0 })) {
                    ForEach(lows, id: \.channelID) { Text($0.displayName).tag($0.channelID) }
                }
                .disabled(calibration.workbenchBusy || lows.isEmpty)
                if let reference, let low {
                    Button(L("量測這一對（會發聲）", "Measure This Pair (Plays Audio)", language: appLanguage)) {
                        let pair = LowFrequencyLevelPair(referenceChannelID: reference.channelID,
                            lowChannelID: low.channelID, nominalSignalDBFS: settings.signalDBFS,
                            baseAttenuationDB: settings.lowFrequencyLevelProbeAttenuationDB)
                        calibration.startWorkbench(router: router, requested: [reference, low],
                            options: settings, lowFrequencyLevelPair: pair)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(blocked || !conditionsConfirmed)
                    if let applied = calibration.activeProfile.channels.first(where: { $0.id == low.channelID })?.effectiveLowFrequencyAlignmentDB {
                        Text(String(format: L("已保存的低頻配對 %+.2f dB", "Saved low-frequency level match %+.2f dB", language: appLanguage), applied))
                            .foregroundStyle(.secondary)
                    }
                    if let estimate = calibration.lowFrequencyLevelMatch(router: router, reference: reference, low: low, options: settings) {
                        Text(String(format: L("參考 %.2f dBFS ＋ Trim %+.2f dB · 低頻 %.2f dBFS",
                                              "Ref %.2f dBFS + Trim %+.2f dB · Low %.2f dBFS",
                                              language: appLanguage),
                                    estimate.referenceMicDBFS, estimate.referenceTrimDB, estimate.lowMicDBFS))
                            .monospacedDigit()
                        Text(String(format: L("基礎 %+.2f dB ＋ 微調 %+.2f dB ＝ %+.2f dB",
                                              "Base %+.2f dB + Fine %+.2f dB = %+.2f dB",
                                              language: appLanguage),
                                    estimate.pair.baseAttenuationDB, estimate.fineAdjustmentDB, estimate.attenuationDB))
                            .monospacedDigit()
                        if estimate.canApply {
                            Button(L("套用這顆低頻的配對", "Apply Match to This Low-Frequency Output", language: appLanguage)) {
                                calibration.applyLowFrequencyLevelMatch(router: router,
                                    reference: reference, low: low, options: settings)
                            }
                            .disabled(blocked || !conditionsConfirmed || calibration.activeProfile.playbackDSPEnabled != true)
                            Text(calibration.activeProfile.playbackDSPEnabled == true
                                 ? L("套用時以此配對取代該低頻輸出的舊 Realtime Trim。",
                                     "Applying replaces this low-frequency output's previous Realtime Trim with this match.",
                                     language: appLanguage)
                                 : L("請在輸出校正啟用 Profile 播放後再套用。",
                                     "Enable Profile playback in Output Correction before applying.",
                                     language: appLanguage))
                        } else {
                            Text(L("微調超過 ±6 dB 或總增益會成為正值。請調整低頻基礎衰減後，重新量這一對。",
                                   "Fine adjustment exceeds ±6 dB or total gain would be positive. Adjust the low-frequency base attenuation and re-measure this pair.",
                                   language: appLanguage))
                                .foregroundStyle(.orange)
                        }
                    }
                } else {
                    Text(L("請確認至少一個一般聲道與一個 LFE／SUB 已納入校準。",
                           "Ensure at least one main channel and one LFE/SUB are included in calibration.",
                           language: appLanguage))
                }
                Text(L("這是直接喇叭的相對電平。播放中的 FIR 響應、Bass 合流和 Dolby +10 另行作用。",
                       "This is the direct speaker relative level. Active FIR response, Bass summation, and Dolby +10 apply separately during playback.",
                       language: appLanguage))
                    .foregroundStyle(.secondary)
            }
            .font(.interfaceCaption)
            .padding(8)
        }
    }

    private var resultList: some View {
        GroupBox(L("3 · 逐聲道結果／補量", "3 · Per-Channel Results / Retake", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 6) {
                if purpose != .bassAfter {
                    ForEach(targets, id: \.channelID) { target in resultRow(target) }
                } else { Text(L("下方逐組報告提供『全部三項』及單項補量；不用重新跑其他聲道。",
                                "Per-pair reports below offer \"All Three\" and single-item retakes without re-running other channels.",
                                language: appLanguage)) }
                if targets.isEmpty { Text(L("目前沒有符合角色、實體輸出與 routing 的聲道。",
                                            "No channels currently match role, physical output, and routing.",
                                            language: appLanguage)) }
            }.padding(8)
        }
    }

    private func resultRow(_ target: LevelCalibrationTarget) -> some View {
        let attempt = calibration.activeProfile.measurementPositionID.flatMap { position in
            group?.latest(purpose: purpose, position: position, channel: target.channelID,
                master: purpose == .loudness ? options.masterDB : nil)
        }
        let stale = attempt.map { $0.contextSignature != calibration.workbenchContext(router: router,
            target: target, purpose: purpose, options: measurementOptions) } ?? false
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(target.displayName).font(.interfaceCallout.bold()).frame(minWidth: 135, alignment: .leading)
                Label(stale ? L("條件不同／歷史", "Condition Changed / History", language: appLanguage) : outcome(attempt),
                      systemImage: !stale && attempt?.outcome == .usable ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(!stale && attempt?.outcome == .usable ? Color.green : Color.orange)
                Spacer()
                if purpose == .loudness {
                    Button(L("量階梯（發聲）", "Measure Ladder (Audio)", language: appLanguage)) { start([target], points: ladderPoints) }
                        .disabled(blocked || !conditionsConfirmed || ladderPoints.count < 2)
                }
                Button(purpose == .loudness
                       ? L("補此點（發聲）", "Retake Point (Audio)", language: appLanguage)
                       : L("只量／補這顆（發聲）", "Measure / Retake Only (Audio)", language: appLanguage)) { start([target]) }
                    .disabled(blocked || !conditionsConfirmed)
                    .help(L("僅補所選聲道／位置。Timing 必要時先補共同參考；其他成功聲道保留。重測共同參考會使舊相對證據失效，需新組。",
                            "Retakes only the selected channel/position. Timing captures the common reference first if needed; other passing channels are preserved. Retaking the common reference invalidates prior relative evidence and requires a new group.",
                            language: appLanguage))
            }
            if let attempt {
                Text(attempt.detail).font(.interfaceCaption2).foregroundStyle(.secondary).textSelection(.enabled)
                if let value = attempt.levelDBFS {
                    Text(String(format: L("%.2f mic dBFS（校正後）", "%.2f mic dBFS (calibrated)", language: appLanguage), value)
                         + (attempt.levelStimulusDBFS.map { String(format: L(" · 測試音 %.1f dBFS", " · Test tone %.1f dBFS", language: appLanguage), $0) } ?? ""))
                        .font(.interfaceCaption)
                }
            }
        }.padding(9)
            .background((calibration.workbenchRequestedChannelID == target.channelID ? Color.accentColor : Color.secondary).opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
    }

    private var loudnessResults: some View {
        GroupBox(L("響度點／Router Master 關係（本組、同條件）", "Loudness Points / Router Master Curve (This Group, Matching Conditions)", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(targets, id: \.channelID) { target in
                    if let group, let position = calibration.activeProfile.measurementPositionID {
                        let points = MeasurementWorkbenchEvidence.loudnessPoints(group: group, position: position,
                            channel: target.channelID, context: calibration.workbenchContext(router: router,
                                target: target, purpose: .loudness, options: measurementOptions))
                        if !points.isEmpty {
                            Text(target.displayName).bold()
                            LoudnessMasterMeasurementChart(points: points, absoluteSPL: options.absoluteSPL).frame(height: 180)
                            if let regression = LoudnessMasterMeasurementMath.linearRegression(points: points) {
                                Text(String(format: L("實測斜率 %.3f dB／Master dB · R² %.3f",
                                                      "Measured slope %.3f dB/Master dB · R² %.3f",
                                                      language: appLanguage), regression.slope, regression.rSquared)).font(.interfaceCaption)
                            }
                            ForEach(points) { point in
                                HStack {
                                    Text("Master \(point.routerMasterDB, specifier: "%.1f") dB → mic \(point.microphoneLevelDBFS, specifier: "%.2f") dBFS · SNR \(point.signalToNoiseDB, specifier: "%.1f") dB")
                                    if let spl = point.estimatedSPL { Text("\(spl, specifier: "%.1f") dB SPL") }
                                    Spacer()
                                    Button(L("只補此點", "Retake Point", language: appLanguage)) { options.masterDB = point.routerMasterDB; start([target]) }
                                        .disabled(blocked || !conditionsConfirmed)
                                }.font(.interfaceCaption)
                            }
                        }
                    }
                }
                Text(L("顯示 ISO 換算與實測關係，不自動改寫播放中的 ISO 基準。更改校準 offset／頻率／bank 後，不會混用舊曲線。",
                       "Displays ISO conversion and measured relationship without automatically modifying the active playback ISO baseline. Changing calibration offset, frequency, or bank prevents mixing with older curves.",
                       language: appLanguage))
                    .font(.interfaceCaption2).foregroundStyle(.secondary)
            }.padding(8)
        }
    }

    private var nextSteps: some View {
        HStack {
            Text(L("4 · 檢查結果後，明確選擇下一步：", "4 · After reviewing results, choose your next step:", language: appLanguage))
            Button(L("前往設計／檢查 FIR", "Go to FIR Design / Review", language: appLanguage), action: showDRC)
            Button(L("前往輸出校正／手動調整", "Go to Output Correction / Manual Adjust", language: appLanguage), action: showCorrection)
        }.font(.interfaceCaption)
            .help(L("這些按鈕只切換畫面，不自動套用 FIR、Trim、Delay、Polarity 或 All-pass。",
                    "These buttons only switch views and do not automatically apply FIR, Trim, Delay, Polarity, or All-pass.",
                    language: appLanguage))
    }

    private var history: some View {
        DisclosureGroup(L("本組歷史／來源（\(group?.attempts.count ?? 0) 筆）",
                          "Group History / Sources (\(group?.attempts.count ?? 0) entries)",
                          language: appLanguage)) {
            ForEach(Array((group?.attempts ?? []).suffix(80).reversed())) { attempt in
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(attempt.createdAt.formatted()) · \(attempt.purpose.title) · \(attempt.channelName) · \(outcome(attempt))")
                    Text(attempt.detail)
                    if let component = attempt.bassComponent {
                        Text(L("\(component.title) · \(attempt.bassTakes?.count ?? 0)/2 次 · Bass 專用資料，不送進 DRC solver",
                               "\(component.title) · \(attempt.bassTakes?.count ?? 0)/2 takes · Bass-only data, not sent to DRC solver",
                               language: appLanguage))
                    }
                    Text(L("位置 \(attempt.positionID.rawValue.prefix(8)) · 條件 \(attempt.contextSignature.prefix(10)) · Sessions ",
                           "Position \(attempt.positionID.rawValue.prefix(8)) · Condition \(attempt.contextSignature.prefix(10)) · Sessions ",
                           language: appLanguage) + attempt.sessionIDs.map { String($0.rawValue.prefix(8)) }.joined(separator: ", "))
                    if let raw = attempt.rawAssetIDs, !raw.isEmpty {
                        Text(L("Raw：", "Raw: ", language: appLanguage) + raw.map { String($0.uuidString.prefix(8)) }.joined(separator: ", "))
                    }
                }.font(.interfaceCaption2).textSelection(.enabled).padding(.vertical, 4)
            }
            Text(L("畫面最多顯示最近 80 筆；完整紀錄仍保存在工作區／備份。歷史結果不會自動套用或覆蓋目前設定。",
                   "Shows up to the 80 most recent entries; the full log remains saved in workspace/backups. Historical results never auto-apply or overwrite current settings.",
                   language: appLanguage))
                .font(.interfaceCaption2).foregroundStyle(.secondary)
        }
    }

    private var liveStatus: String {
        switch purpose {
        case .before: return calibration.sweepCalibrationPhase.label
        case .timing, .timingAfter: return calibration.commonTimingStatus
        case .firAfter: return calibration.firVerificationPhase.label
        case .level: return calibration.levelCalibrationPhase.label
        case .loudness: return calibration.loudnessMeasurementPhase.label
        case .bassAfter, .lfeInBand: return calibration.workbenchStatus
        }
    }
    private var ladderPoints: [Double] {
        guard masterStart.isFinite, masterEnd.isFinite, masterStep.isFinite,
              masterStep >= 1, masterStep <= 12, masterStart >= -48,
              masterEnd <= router.masterUpperLimitDB, masterStart < masterEnd else { return [] }
        var points = Array(stride(from: masterStart, through: masterEnd, by: masterStep))
        if points.last != masterEnd { points.append(masterEnd) }
        return points
    }
    private func start(_ selected: [LevelCalibrationTarget], points: [Double]? = nil) {
        calibration.startWorkbench(router: router, requested: selected, options: measurementOptions, masterPoints: points)
    }
    private func selectReference() {
        if calibration.workbenchTargets(router: router).contains(where: { $0.channelID == options.referenceID && !$0.role.isLowFrequency }) { return }
        options.referenceID = calibration.activeProfile.commonTimingCaptureBatch?.context.referenceChannelID
            ?? targets.first(where: { $0.role == .center })?.channelID
            ?? targets.first(where: { !$0.role.isLowFrequency })?.channelID ?? ""
    }
    private func outcome(_ attempt: MeasurementWorkbenchAttempt?) -> String {
        switch attempt?.outcome {
        case .usable: return L("此項目可用", "Usable", language: appLanguage)
        case .running: return L("量測中", "Measuring", language: appLanguage)
        case .failed: return L("未通過／待補量", "Failed / Retake Needed", language: appLanguage)
        case .cancelled: return L("已停止", "Stopped", language: appLanguage)
        case .interrupted: return L("上次中斷／待補量", "Interrupted / Retake Needed", language: appLanguage)
        case nil: return L("未量測", "Not Measured", language: appLanguage)
        }
    }
}
