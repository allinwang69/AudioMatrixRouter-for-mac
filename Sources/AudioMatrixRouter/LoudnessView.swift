import AudioMatrixCore
import SwiftUI

struct LoudnessView: View {
    // The page shell contains mostly static controls.  Keep the broad router
    // publisher out of this view so an unrelated runtime update cannot rebuild
    // the whole Loudness page.  The small panels that need live state observe
    // RouterStore independently below.
    let store: RouterStore
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage("loudnessPreviewReferencePhon") private var referencePhon = 80.0
    @AppStorage("loudnessPreviewBassMaximumDB") private var bassMaximumDB = 10.0
    @AppStorage("loudnessPreviewTrebleMaximumDB") private var trebleMaximumDB = 3.0
    @AppStorage("drcAutoEqualLoudnessEnabled") private var autoEqualLoudnessEnabled = false
    @AppStorage("loudnessRuntimeBackend") private var runtimeBackendRaw = LoudnessRuntimeBackend.sosBiquad.rawValue
    @AppStorage("loudnessRuntimeLFEMode") private var runtimeLFEModeRaw = LoudnessLFEMode.independentLowFrequency.rawValue
    @AppStorage("loudnessRuntimeMaximumLowFrequencyDB") private var runtimeMaximumLowFrequencyDB = 6.0
    @State private var benchmarkReport: LoudnessDSPBenchmarkReport?
    @State private var benchmarkRunning = false
    @State private var showingMeasurement = false

    init(store: RouterStore, calibration: CalibrationWorkspaceStore) {
        self.store = store
        self.calibration = calibration
    }

    private var targetPhon: Double {
        min(referencePhon, max(20, referencePhon + store.effectiveRouterMasterDB))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                GroupBox { LoudnessQuickControls(store: store).padding(.vertical, 5) }
                controls
                curvePanel
                acousticMeasurementEntry
                realtimePanel
                dolbyLFEPanel
                benchmarkPanel
                safetyPanel
            }
            .padding(20)
        }
        .onAppear {
            if store.loudnessRuntimeConfiguration != configurationForRuntime.normalized {
                applyRuntimeConfiguration()
            }
        }
        .onChange(of: referencePhon) { _, _ in applyRuntimeConfiguration() }
        .onChange(of: bassMaximumDB) { _, _ in applyRuntimeConfiguration() }
        .onChange(of: trebleMaximumDB) { _, _ in applyRuntimeConfiguration() }
        .onChange(of: runtimeBackendRaw) { _, _ in applyRuntimeConfiguration() }
        .onChange(of: runtimeLFEModeRaw) { _, _ in applyRuntimeConfiguration() }
        .onChange(of: runtimeMaximumLowFrequencyDB) { _, _ in applyRuntimeConfiguration() }
        .sheet(isPresented: $showingMeasurement) {
            LoudnessMasterMeasurementView(
                store: store,
                calibration: calibration,
                referencePhon: referencePhon
            )
                .frame(minWidth: 920, minHeight: 680)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Loudness／等響度", "Loudness / Equal-Loudness", language: appLanguage))
                .font(.interfaceTitle2.weight(.semibold))
            Text(L("ISO 226:2023 等響度參考；可選擇以 Accelerate 的 vDSP FIR 或 SOS Biquad 套用到 realtime playback。",
                   "ISO 226:2023 equal-loudness reference; apply to realtime playback using Accelerate vDSP FIR or SOS Biquad.",
                   language: appLanguage))
                .foregroundStyle(.secondary)
            Label(
                L("ISO 226:2023 計算曲線：純音／自由場／正面入射／雙耳參考。",
                  "ISO 226:2023 computed curve: pure tone / free-field / frontal incidence / binaural reference.",
                  language: appLanguage),
                systemImage: "checkmark.seal.fill"
            )
            .font(.interfaceCallout.weight(.semibold))
            .foregroundStyle(.green)
            Label(
                L("標準資料到 12.5 kHz；圖表 16／20 kHz 為末端保持延伸，不代表 ISO 數據。",
                  "Standard data extends to 12.5 kHz; 16/20 kHz points on the chart are flat-held extrapolations, not ISO data.",
                  language: appLanguage),
                systemImage: "info.circle.fill"
            )
            .font(.interfaceCaption)
            .foregroundStyle(.orange)
        }
    }

    private var controls: some View {
        GroupBox(L("聆聽基準", "Listening Reference", language: appLanguage)) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 14) {
                controlRow(
                    title: "Reference",
                    detail: L("校準時的參考聆聽響度", "Reference listening loudness at calibration", language: appLanguage),
                    value: $referencePhon,
                    range: 60...100,
                    suffix: "phon"
                )
                controlRow(
                    title: "Bass ceiling",
                    detail: L("20–120 Hz 最大預覽補償", "Maximum 20–120 Hz preview compensation", language: appLanguage),
                    value: $bassMaximumDB,
                    range: 0...12,
                    suffix: "dB"
                )
                controlRow(
                    title: "Treble ceiling",
                    detail: L("高頻最大預覽補償", "Maximum high-frequency preview compensation", language: appLanguage),
                    value: $trebleMaximumDB,
                    range: 0...6,
                    suffix: "dB"
                )
            }
            .padding(.vertical, 6)
        }
    }

    private func controlRow(
        title: String,
        detail: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        suffix: String
    ) -> some View {
        GridRow {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.interfaceHeadline)
                Text(detail).font(.interfaceCaption).foregroundStyle(.secondary)
            }
            .frame(width: 210, alignment: .leading)
            Slider(value: value, in: range, step: 1)
                .frame(minWidth: 280)
            Text("\(value.wrappedValue, specifier: "%.0f") \(suffix)")
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
        }
    }

    private var curvePanel: some View {
        LoudnessCurvePanel(
            store: store,
            referencePhon: referencePhon,
            bassMaximumDB: bassMaximumDB,
            trebleMaximumDB: trebleMaximumDB
        )
    }

    private var acousticMeasurementEntry: some View {
        GroupBox(L("實際響度量測 · Router Master ↔ MLP",
                   "Acoustic Loudness Measurement · Router Master ↔ MLP",
                   language: appLanguage)) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Label(
                        L("量測實際聽音位置的聲壓／響度",
                          "Measure actual SPL / loudness at the listening position",
                          language: appLanguage),
                        systemImage: "waveform.and.mic"
                    )
                    .font(.interfaceHeadline.weight(.semibold))
                    Text(L("以固定測試音逐步改變 Router Master，使用目前 Profile 的 UMIK-1 取樣；結果會同時帶出 ISO 226:2023 修正與 Master 線性關係。",
                           "Steps Router Master with a fixed test tone and samples via the active Profile's UMIK-1; reports both ISO 226:2023 weighting and Master linearity.",
                           language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                    Text(L("這是獨立的實測工具，不會自動寫入 level trim、DRC FIR 或 realtime loudness 設定。開始前請確認喇叭音量與測試頻率安全。",
                           "Standalone measurement tool—does not automatically write level trims, DRC FIR, or realtime loudness settings. Verify speaker volume and test frequency safety before starting.",
                           language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 12)
                Button {
                    calibration.openMeasurementWorkbench(.loudness)
                } label: {
                    Label(L("進入實測", "Open Measurement", language: appLanguage), systemImage: "mic.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(calibration.isAnyCalibrationActive)
            }
            .padding(.vertical, 6)
        }
    }

    private var dolbyLFEPanel: some View {
        LoudnessDolbyLFEPanel(store: store)
    }

    private var safetyPanel: some View {
        GroupBox(L("Realtime 導入條件", "Realtime Deployment Notes", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 8) {
                Label(StaticDRCISOPolicy.explanation, systemImage: "archivebox")
                    .foregroundStyle(.secondary)
                    .help(L("只封存把 ISO 固定寫入 DRC 的入口。上方 FIR／SOS 即時 ISO 功能不受影響；既有 bank 不改寫。",
                            "Only the entry point for baking static ISO into DRC is archived. The realtime FIR/SOS ISO stage above is unaffected, and existing banks are not modified.",
                            language: appLanguage))
                let legacyFilters = calibration.workspace.firFilters.filter {
                    $0.minimumPhaseDesign?.configuration.tonalTargetOwnership != .roomCorrectionOnly
                }
                if !legacyFilters.isEmpty {
                    Label(L("歷史／匯入 FIR 有 \(legacyFilters.count) 筆未確認為 room-only；啟用即時等響度前請查看當次設計資料，不能靠目前開關判斷。",
                            "\(legacyFilters.count) legacy/imported FIR filter(s) are not verified as room-only; inspect their original design metadata before enabling realtime equal-loudness rather than relying on the current toggle.",
                            language: appLanguage), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                Label(L("LFE／SUB 仍需遵守獨立低頻 headroom 與 null 分類；不會強行補房間深 null。",
                        "LFE/SUB still obeys independent low-frequency headroom and null classification; deep room nulls are never forcefully boosted.",
                        language: appLanguage), systemImage: "exclamationmark.octagon.fill")
                    .foregroundStyle(.red)
                Label(L("LFE／SUB 不再硬編碼排除：可在 realtime panel 選擇『LFE 頻段內 ISO』或『獨立低頻補償』。",
                        "LFE/SUB is no longer hardcoded out: choose \"In-Band LFE ISO\" or \"Independent Low-Frequency Boost\" in the realtime panel.",
                        language: appLanguage), systemImage: "checkmark.shield.fill")
                    .foregroundStyle(.green)
                Text(L("正式使用仍需量測 reference SPL。系統使用每輸出的 headroom 預算，不要因看到 FIR pre-trim 數字就再手動扣一次 Master。這個 realtime stage 不是房間校正，也不取代聲壓量測或個人聽力校正。",
                       "Regular use still requires measuring reference SPL. The system tracks per-output headroom budgets—do not manually cut Master again just because FIR pre-trim is shown. This realtime stage is not room correction and does not replace SPL measurement or personal hearing calibration.",
                       language: appLanguage))
                    .foregroundStyle(.secondary)
            }
            .font(.interfaceCallout)
            .padding(.vertical, 6)
        }
    }

    private var realtimePanel: some View {
        LoudnessRealtimePanel(
            store: store,
            referencePhon: referencePhon,
            bassMaximumDB: bassMaximumDB,
            trebleMaximumDB: trebleMaximumDB,
            runtimeBackendRaw: $runtimeBackendRaw,
            runtimeLFEModeRaw: $runtimeLFEModeRaw,
            runtimeMaximumLowFrequencyDB: $runtimeMaximumLowFrequencyDB
        )
    }

    private var benchmarkPanel: some View {
        GroupBox(L("Accelerate FIR／SOS benchmark", "Accelerate FIR / SOS Benchmark", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("單聲道、\(configurationForRuntime.firTapCount) taps、256 frames；比較同一條 loudness 曲線的 realtime DSP 成本。",
                           "Single channel, \(configurationForRuntime.firTapCount) taps, 256 frames; compares realtime DSP cost for the same loudness curve.",
                           language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        runBenchmark()
                    } label: {
                        Label(
                            benchmarkRunning
                                ? L("測量中…", "Benchmarking…", language: appLanguage)
                                : L("執行 benchmark", "Run Benchmark", language: appLanguage),
                            systemImage: "gauge.with.dots.needle.33percent"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(benchmarkRunning)
                }
                if let benchmarkReport {
                    LoudnessBenchmarkChart(report: benchmarkReport)
                        .frame(height: 190)
                    ForEach(benchmarkReport.resultByBackend) { result in
                        HStack {
                            Text(result.backend.shortTitle)
                                .frame(width: 125, alignment: .leading)
                            Text("P50 \(result.p50Microseconds, specifier: "%.1f") µs")
                            Text("P99 \(result.p99Microseconds, specifier: "%.1f") µs")
                            Text("max \(result.maximumMicroseconds, specifier: "%.1f") µs")
                            Text("deadline P99 \(result.p99DeadlineUtilizationPercent, specifier: "%.1f")%")
                            Text(result.status)
                                .foregroundStyle(result.simulatedDeadlineMissCount == 0 ? .green : .red)
                        }
                        .font(.interfaceCaption.monospacedDigit())
                    }
                    if let recommendation = benchmarkReport.recommendation {
                        Label(
                            L("這次離線微基準較適合：\(recommendation.shortTitle)。仍以實際 IOProc 與長時間 soak 作最後判定。",
                              "Preferred by this offline microbenchmark: \(recommendation.shortTitle). Final selection should still rely on live IOProc and extended soak testing.",
                              language: appLanguage),
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.interfaceCaption)
                        .foregroundStyle(.cyan)
                    }
                } else {
                    Text(L("尚未測量。這個 benchmark 不會改變目前 routing 或 loudness 設定。",
                           "Not benchmarked yet. This benchmark does not change current routing or loudness settings.",
                           language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
        }
    }

    private var selectedLFEMode: LoudnessLFEMode {
        LoudnessLFEMode(rawValue: runtimeLFEModeRaw) ?? .independentLowFrequency
    }

    private var selectedRuntimeBackend: LoudnessRuntimeBackend {
        LoudnessRuntimeBackend(rawValue: runtimeBackendRaw) ?? .sosBiquad
    }

    private var configurationForRuntime: LoudnessRuntimeConfiguration {
        .init(
            enabled: store.loudnessRuntimeConfiguration.enabled,
            backend: selectedRuntimeBackend,
            lfeMode: selectedLFEMode,
            referencePhon: referencePhon,
            targetPhon: targetPhon,
            maximumBassBoostDB: bassMaximumDB,
            maximumTrebleBoostDB: trebleMaximumDB,
            maximumLowFrequencyBoostDB: runtimeMaximumLowFrequencyDB,
            availableHeadroomDB: store.loudnessAvailableHeadroomDB,
            firTapCount: 129
        )
    }

    private func applyRuntimeConfiguration() {
        store.setLoudnessRuntimeConfiguration(configurationForRuntime)
    }

    private func runBenchmark() {
        benchmarkRunning = true
        let runtimeConfiguration = configurationForRuntime
        let roles = store.loudnessOutputRoles
        let sampleRate = store.configuration.sampleRate
        Task { @MainActor in
            let report = await Task.detached(priority: .userInitiated) {
                LoudnessDSPBenchmark.run(
                    configuration: runtimeConfiguration,
                    outputRoles: roles,
                    sampleRate: sampleRate,
                    bufferFrames: 256,
                    measuredCallbacks: 1_000
                )
            }.value
            benchmarkReport = report
            benchmarkRunning = false
        }
    }
}

private struct LoudnessDolbyLFEPanel: View {
    @ObservedObject var store: RouterStore
    @Environment(\.appLanguage) private var appLanguage

    var body: some View {
        GroupBox(L("Dolby LFE 數位播放對齊", "Dolby LFE Digital Playback Alignment", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Toggle("LFE +10 dB", isOn: Binding(
                        get: { store.dolbyLFEBoostActive },
                        set: { store.setDolbyLFEBoostEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .disabled(store.calibrationAudioActive
                        || (!store.dolbyLFEBoostActive
                            && store.dolbyLFEEligibleSourceInputs == nil))
                    Text(store.dolbyLFEBoostActive
                        ? (store.state.isRunning
                            ? L("作用中 · +10 dB", "Active · +10 dB", language: appLanguage)
                            : L("已開啟，待 Router 啟動", "Enabled · Standby (Router stopped)", language: appLanguage))
                        : L("關閉 · +0 dB", "Off · +0 dB", language: appLanguage))
                        .font(.interfaceCallout.weight(.semibold))
                        .foregroundStyle(store.dolbyLFEBoostActive ? .green : .secondary)
                    Spacer()
                }
                if let sources = store.dolbyLFEEligibleSourceInputs {
                    let zhSources = sources.map { "IN \($0 + 1)" }.joined(separator: "、")
                    let enSources = sources.map { "IN \($0 + 1)" }.joined(separator: ", ")
                    Text(L("來源 \(zhSources) → 專屬 LFE 輸出；不套用到 physical SUB 或其他聲道。",
                           "Source \(enSources) → dedicated LFE output; not applied to physical SUB or other channels.",
                           language: appLanguage))
                        .font(.interfaceCaption)
                } else {
                    Text(L("先在 Matrix 將 LFE 來源只路由至已標示 LFE 的專屬輸出；若同一來源也送往其他聲道，開關不會啟用。",
                           "Route the LFE source in Matrix exclusively to a dedicated output tagged LFE; if the same source also feeds other channels, this toggle stays unavailable.",
                           language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.orange)
                }
                DolbyLFEHeadroomControls(store: store)
                Text(L("+10 只在專屬 LFE 最終輸出套用一次；不額外壓低其他聲道。校準測試音不加此格式增益，也不扣 Dolby reserve。",
                       "+10 dB is applied once at the dedicated LFE final output without attenuating other channels. Calibration test tones do not apply this format gain or deduct the Dolby reserve.",
                       language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
                Text(L("若既有 LFE level matching 已包含 +10 dB，請勿再次啟用。",
                       "Do not enable this again if your existing LFE level matching already includes +10 dB.",
                       language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.orange)
                Text(L("數位 +10 dB 不等於聽音位置實測必然增加 10 dBC；實際聲壓仍需 UMIK 驗證。",
                       "Digital +10 dB does not guarantee +10 dBC measured at the listening position; verify actual SPL with UMIK.",
                       language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
        }
    }
}

private struct LoudnessRealtimePanel: View {
    @ObservedObject var store: RouterStore
    @ObservedObject private var runtimeUI: RouterRuntimeUIStore
    @Environment(\.appLanguage) private var appLanguage
    let referencePhon: Double
    let bassMaximumDB: Double
    let trebleMaximumDB: Double
    @Binding var runtimeBackendRaw: String
    @Binding var runtimeLFEModeRaw: String
    @Binding var runtimeMaximumLowFrequencyDB: Double

    init(store: RouterStore, referencePhon: Double, bassMaximumDB: Double, trebleMaximumDB: Double,
         runtimeBackendRaw: Binding<String>, runtimeLFEModeRaw: Binding<String>, runtimeMaximumLowFrequencyDB: Binding<Double>) {
        self.store = store
        _runtimeUI = ObservedObject(wrappedValue: store.runtimeUI)
        self.referencePhon = referencePhon; self.bassMaximumDB = bassMaximumDB; self.trebleMaximumDB = trebleMaximumDB
        _runtimeBackendRaw = runtimeBackendRaw; _runtimeLFEModeRaw = runtimeLFEModeRaw
        _runtimeMaximumLowFrequencyDB = runtimeMaximumLowFrequencyDB
    }

    private var selectedLFEMode: LoudnessLFEMode {
        LoudnessLFEMode(rawValue: runtimeLFEModeRaw) ?? .independentLowFrequency
    }

    private var selectedRuntimeBackend: LoudnessRuntimeBackend {
        LoudnessRuntimeBackend(rawValue: runtimeBackendRaw) ?? .sosBiquad
    }

    private var targetPhon: Double {
        min(referencePhon, max(20, referencePhon + store.effectiveRouterMasterDB))
    }

    var body: some View {
        GroupBox(L("Realtime 等響度處理", "Realtime Equal-Loudness Processing", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    Text(L("ISO 226 開關位於頁面上方／macOS 選單列",
                           "ISO 226 toggle is at the top of this page and in the macOS menu bar",
                           language: appLanguage))
                        .font(.interfaceCaption).foregroundStyle(.secondary)
                    Spacer()
                    Text("Matrix → playback FIR → Loudness → Output trim")
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 18) {
                    Picker(L("Accelerate 路徑", "Accelerate Backend", language: appLanguage), selection: $runtimeBackendRaw) {
                        ForEach(LoudnessRuntimeBackend.allCases) { backend in
                            Text(backend.title).tag(backend.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                    Picker(L("LFE／SUB 模式", "LFE / SUB Mode", language: appLanguage), selection: $runtimeLFEModeRaw) {
                        ForEach(LoudnessLFEMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                }
                Text(selectedLFEMode.detail)
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Text(L("LFE／SUB 最大補償", "LFE / SUB Max Boost", language: appLanguage))
                        .frame(width: 150, alignment: .leading)
                    Slider(value: $runtimeMaximumLowFrequencyDB, in: 0...12, step: 0.5)
                    Text("\(runtimeMaximumLowFrequencyDB, specifier: "%.1f") dB")
                        .monospacedDigit()
                        .frame(width: 70, alignment: .trailing)
                }
                LoudnessHeadroomStatus(store: store)
                Label(
                    L("LFE／SUB 只會依上方模式處理；不會把完整高頻等響度曲線送進低頻輸出。校準／ESS 期間自動旁路。",
                      "LFE/SUB follows the mode selected above and never receives the full high-frequency equal-loudness curve. Automatically bypassed during calibration / ESS sweeps.",
                      language: appLanguage),
                    systemImage: "checkmark.shield.fill"
                )
                .font(.interfaceCaption)
                .foregroundStyle(.green)
                HStack(spacing: 14) {
                    Label(
                        L("目前：\(runtimeUI.loudnessDiagnostics.backendTitle)",
                          "Current: \(runtimeUI.loudnessDiagnostics.backendTitle)",
                          language: appLanguage),
                        systemImage: store.loudnessRuntimeConfiguration.enabled ? "waveform" : "waveform.slash"
                    )
                    Text(L(
                        "已啟用 routed \(runtimeUI.loudnessDiagnostics.enabledChannelCount) / \(store.configuration.matrixOutputCount) ch",
                        "Active routed \(runtimeUI.loudnessDiagnostics.enabledChannelCount) / \(store.configuration.matrixOutputCount) ch",
                        language: appLanguage
                    ))
                    Text(L("轉換剩餘 \(runtimeUI.loudnessDiagnostics.transitionFramesRemaining) frames",
                           "Transition remaining \(runtimeUI.loudnessDiagnostics.transitionFramesRemaining) frames",
                           language: appLanguage))
                    Text(store.loudnessRuntimeStatus)
                        .foregroundStyle(.cyan)
                }
                .font(.interfaceCaption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
        }
    }
}

/// Master-dependent curve rendering is isolated from the rest of the
/// Loudness page.  Dragging Master therefore redraws this small chart only;
/// controls, benchmark history, and the measurement workflow keep their
/// existing view identity.
private struct LoudnessCurvePanel: View {
    @ObservedObject var store: RouterStore
    @ObservedObject private var masterControl: RouterMasterControlState
    @Environment(\.appLanguage) private var appLanguage
    let referencePhon: Double
    let bassMaximumDB: Double
    let trebleMaximumDB: Double

    init(
        store: RouterStore,
        referencePhon: Double,
        bassMaximumDB: Double,
        trebleMaximumDB: Double
    ) {
        self.store = store
        _masterControl = ObservedObject(wrappedValue: store.masterControl)
        self.referencePhon = referencePhon
        self.bassMaximumDB = bassMaximumDB
        self.trebleMaximumDB = trebleMaximumDB
    }

    private var targetPhon: Double {
        min(referencePhon, max(20, referencePhon + store.effectiveRouterMasterDB))
    }

    private var points: [EqualLoudnessPreviewPoint] {
        EqualLoudnessPreviewModel.profile(configuration: .init(
            enabled: true,
            referencePhon: referencePhon,
            targetPhon: targetPhon,
            maximumBassBoostDB: bassMaximumDB,
            maximumTrebleBoostDB: trebleMaximumDB
        ))
    }

    private var safePreampDB: Double {
        EqualLoudnessPreviewModel.safePreampDecibels(for: points)
    }

    var body: some View {
        GroupBox(L("相對補償曲線", "Relative Compensation Curve", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(String(format: L("Router Master 有效 %+.1f dB",
                                          "Effective Router Master %+.1f dB",
                                          language: appLanguage),
                                store.effectiveRouterMasterDB))
                    Text(String(format: L("推估 %.0f phon", "Estimated %.0f phon", language: appLanguage), targetPhon))
                    Text(ISO2262023.identifier)
                        .foregroundStyle(.cyan)
                    Spacer()
                    Text(String(format: L("安全 preamp %+.1f dB", "Safe Preamp %+.1f dB", language: appLanguage), safePreampDB))
                        .foregroundStyle(.orange)
                }
                .font(.interfaceCallout.monospacedDigit())
                LoudnessCurveChart(points: points)
                    .frame(height: 330)
                if referencePhon > 90 || targetPhon > 90 {
                    Label(
                        L("90–100 phon 在部分頻帶屬資訊性計算；請不要把它當成精密聽力或房間校正。",
                          "90–100 phon is informative only in some bands; do not treat it as precision hearing or room correction.",
                          language: appLanguage),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(.orange)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

private struct LoudnessHeadroomStatus: View {
    @ObservedObject var store: RouterStore
    @ObservedObject private var masterControl: RouterMasterControlState
    @Environment(\.appLanguage) private var appLanguage

    init(store: RouterStore) {
        self.store = store
        _masterControl = ObservedObject(wrappedValue: store.masterControl)
    }

    var body: some View {
        HStack(spacing: 14) {
            let headroom = store.loudnessAvailableHeadroomDB
            Label(
                String(format: L("Routed 最小餘裕 %+.1f dB",
                                 "Min. Routed Headroom %+.1f dB",
                                 language: appLanguage),
                       headroom),
                systemImage: headroom > 0.5
                    ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
            )
            .foregroundStyle(headroom > 0.5 ? .green : .orange)
            Text(L("各聲道獨立計算（預留 0.5 dB）；不是共同扣除",
                   "Computed per channel (0.5 dB reserve); not a shared cut",
                   language: appLanguage))
                .font(.interfaceCaption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct LoudnessBenchmarkChart: View {
    let report: LoudnessDSPBenchmarkReport
    @Environment(\.appLanguage) private var appLanguage

    var body: some View {
        GeometryReader { proxy in
            let maximum = max(
                1,
                report.resultByBackend.map(\.p99Microseconds).max() ?? 1
            )
            HStack(alignment: .bottom, spacing: 30) {
                ForEach(report.resultByBackend) { result in
                    VStack(spacing: 6) {
                        Text("\(result.p99Microseconds, specifier: "%.1f") µs")
                            .font(.interfaceCaption2.monospacedDigit())
                        RoundedRectangle(cornerRadius: 5)
                            .fill(result.backend == .fir ? Color.cyan : Color.mint)
                            .frame(
                                width: 90,
                                height: max(8, proxy.size.height * 0.72 * result.p99Microseconds / maximum)
                            )
                        Text(result.backend.shortTitle)
                            .font(.interfaceCaption)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("P99 callback cost")
                        .font(.interfaceCaption.weight(.semibold))
                    Text(L("越低越省 realtime 預算", "Lower saves more realtime budget", language: appLanguage))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.secondary)
                    Text(L("比較單位：µs", "Unit: µs", language: appLanguage))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
        }
        .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel(L("FIR 與 SOS Biquad P99 realtime 成本比較",
                              "FIR vs. SOS Biquad P99 realtime cost comparison",
                              language: appLanguage))
    }
}

private struct LoudnessCurveChart: View {
    let points: [EqualLoudnessPreviewPoint]
    @Environment(\.appLanguage) private var appLanguage

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(0.22))
                grid(in: proxy.size)
                curve(in: proxy.size)
            }
            .overlay(alignment: .bottomLeading) {
                Text("20 Hz")
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
            .overlay(alignment: .bottomTrailing) {
                Text("20 kHz")
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
            .overlay(alignment: .topLeading) {
                Text("+12 dB")
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
        }
        .accessibilityLabel(L("等響度補償預覽曲線", "Equal-loudness compensation preview curve", language: appLanguage))
    }

    private func grid(in size: CGSize) -> some View {
        Canvas { context, canvas in
            var path = Path()
            for division in 1..<6 {
                let y = canvas.height * CGFloat(division) / 6
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: canvas.width, y: y))
            }
            for frequency in [31.5, 63.0, 125.0, 250.0, 500.0, 1_000.0, 2_000.0, 4_000.0, 8_000.0, 16_000.0] {
                let x = xPosition(frequency, width: canvas.width)
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: canvas.height))
            }
            context.stroke(path, with: .color(.white.opacity(0.08)), lineWidth: 1)
            let zeroY = yPosition(0, height: canvas.height)
            var zero = Path()
            zero.move(to: CGPoint(x: 0, y: zeroY))
            zero.addLine(to: CGPoint(x: canvas.width, y: zeroY))
            context.stroke(zero, with: .color(.white.opacity(0.3)), lineWidth: 1)
        }
    }

    private func curve(in size: CGSize) -> some View {
        Canvas { context, canvas in
            guard let first = points.first else { return }
            var path = Path()
            path.move(to: CGPoint(
                x: xPosition(first.frequencyHz, width: canvas.width),
                y: yPosition(first.compensationDecibels, height: canvas.height)
            ))
            for point in points.dropFirst() {
                path.addLine(to: CGPoint(
                    x: xPosition(point.frequencyHz, width: canvas.width),
                    y: yPosition(point.compensationDecibels, height: canvas.height)
                ))
            }
            context.stroke(
                path,
                with: .linearGradient(
                    Gradient(colors: [.cyan, .mint, .yellow]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: canvas.width, y: 0)
                ),
                lineWidth: 3
            )
        }
    }

    private func xPosition(_ frequency: Double, width: CGFloat) -> CGFloat {
        let minimum = log10(20.0)
        let maximum = log10(20_000.0)
        return width * CGFloat((log10(frequency) - minimum) / (maximum - minimum))
    }

    private func yPosition(_ decibels: Double, height: CGFloat) -> CGFloat {
        height * CGFloat(1 - (min(12, max(-12, decibels)) + 12) / 24)
    }
}

private struct LoudnessMasterMeasurementView: View {
    @ObservedObject var store: RouterStore
    @ObservedObject var calibration: CalibrationWorkspaceStore
    let referencePhon: Double
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var appLanguage
    @State private var selectedOutput = 0
    @State private var frequencyHz = 1_000.0
    @State private var delaySeconds = 3
    @State private var signalLevelDBFS = -24.0
    @State private var masterStartDB = -30.0
    @State private var masterEndDB = -6.0
    @State private var masterStepDB = 3.0
    @State private var useAbsoluteSPL = false
    @State private var splOffsetDB = 0.0

    private let measurementFrequencies: [Double] = [
        31.5, 63, 80, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 12_500
    ]

    private var routedOutputs: [Int] { store.routedOutputIndices }
    private var isActive: Bool { calibration.loudnessMeasurementPhase.isActive }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    titlePanel
                    prerequisitesPanel
                    setupPanel
                    actionPanel
                    resultPanel
                }
                .padding(20)
            }
            .navigationTitle(L("實際響度量測", "Acoustic Loudness Measurement", language: appLanguage))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("關閉", "Close", language: appLanguage)) {
                        if isActive {
                            calibration.cancelLoudnessMasterMeasurement(router: store)
                        }
                        dismiss()
                    }
                }
            }
        }
        .onAppear { normalizeSelectedOutput() }
        .onChange(of: routedOutputs) { _, _ in normalizeSelectedOutput() }
    }

    private var titlePanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L("實測 Router Master 與聽音位置響度的關係",
                   "Measure Router Master vs. Listening Position Loudness",
                   language: appLanguage))
                .font(.interfaceTitle2.weight(.semibold))
            Text(L("固定測試音電平，只改變 Router Master；UMIK-1 在 MLP 取樣。每個點都會做背景扣除，並以 ISO 226:2023 對所選頻率做等響度解讀。",
                   "Holds test tone level fixed while stepping Router Master, sampled at MLP with UMIK-1. Each point subtracts background noise and applies ISO 226:2023 equal-loudness interpretation at the selected frequency.",
                   language: appLanguage))
                .foregroundStyle(.secondary)
            Label(
                L("不會把量測結果自動寫入 level trim、DRC FIR 或 realtime loudness。完成／停止後會恢復原本 Router Master。",
                  "Does not automatically write results to level trim, DRC FIR, or realtime loudness. Restores the original Router Master on completion or stop.",
                  language: appLanguage),
                systemImage: "checkmark.shield.fill"
            )
            .font(.interfaceCallout.weight(.semibold))
            .foregroundStyle(.green)
            Label(
                L("量測期間不套用 FIR 濾波係數，但會保留目前 FIR 的固定 headroom/pre-trim；realtime loudness 仍旁路。報告中的 ISO 226 是對實測值的解讀，不是額外播放增益。",
                  "FIR filter coefficients are bypassed during measurement while keeping the current FIR headroom/pre-trim; realtime loudness stays bypassed. ISO 226 values in the report interpret measured data rather than adding playback gain.",
                  language: appLanguage),
                systemImage: "info.circle.fill"
            )
            .font(.interfaceCaption)
            .foregroundStyle(.orange)
        }
    }

    private var prerequisitesPanel: some View {
        GroupBox(L("量測條件", "Measurement Conditions", language: appLanguage)) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                measurementInfoRow("Profile", calibration.activeProfile.name)
                measurementInfoRow(
                    "UMIK-1 input",
                    calibration.activeProfile.measurementInputDeviceUID
                        ?? L("未指定", "Not set", language: appLanguage)
                )
                measurementInfoRow(
                    "Calibration file",
                    calibration.activeProfile.microphoneCalibrationFilename.isEmpty
                        ? L("未指定", "Not set", language: appLanguage)
                        : calibration.activeProfile.microphoneCalibrationFilename
                )
                measurementInfoRow(
                    L("方向", "Orientation", language: appLanguage),
                    (calibration.activeProfile.microphoneOrientation ?? .ninetyDegrees).title
                )
                measurementInfoRow(
                    "Router",
                    String(
                        format: "%.0f Hz · %d frames · routed %d ch",
                        store.configuration.sampleRate,
                        store.configuration.bufferFrameSize,
                        routedOutputs.count
                    )
                )
                measurementInfoRow(
                    "FIR headroom",
                    String(
                        format: L("%+.2f dB（量測會保留）", "%+.2f dB (preserved during measurement)", language: appLanguage),
                        store.firHeadroomAttenuationDB
                    )
                )
            }
            .padding(.vertical, 5)
            Text(L("UMIK calibration file 會修正頻率響應；若要顯示絕對 dB SPL，還要以聲壓校準器／已知 SPL 來源取得 offset。",
                   "The UMIK calibration file corrects frequency response; displaying absolute dB SPL also requires an offset from an SPL calibrator or known SPL source.",
                   language: appLanguage))
                .font(.interfaceCaption)
                .foregroundStyle(.orange)
                .padding(.top, 6)
        }
    }

    private func measurementInfoRow(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title)
                .font(.interfaceCallout.weight(.semibold))
                .frame(width: 125, alignment: .leading)
            Text(value)
                .font(.interfaceCallout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var setupPanel: some View {
        GroupBox(L("測試設定", "Test Settings", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 18) {
                    Picker(L("輸出聲道", "Output Channel", language: appLanguage), selection: $selectedOutput) {
                        ForEach(routedOutputs, id: \.self) { output in
                            Text(outputLabel(output)).tag(output)
                        }
                    }
                    .frame(width: 310, alignment: .leading)
                    Picker(L("頻率", "Frequency", language: appLanguage), selection: $frequencyHz) {
                        ForEach(measurementFrequencies, id: \.self) { frequency in
                            Text(frequencyLabel(frequency)).tag(frequency)
                        }
                    }
                    .frame(width: 210, alignment: .leading)
                    Stepper(L("延遲 \(delaySeconds) 秒", "Delay \(delaySeconds) s", language: appLanguage),
                            value: $delaySeconds, in: 0...15)
                        .frame(width: 160, alignment: .leading)
                }
                measurementSlider(
                    title: L("測試音", "Test Tone", language: appLanguage),
                    value: $signalLevelDBFS,
                    range: -50 ... -12,
                    suffix: "dBFS",
                    format: "%.0f"
                )
                measurementSlider(
                    title: L("Master 起點", "Master Start", language: appLanguage),
                    value: $masterStartDB,
                    range: -48 ... 0,
                    suffix: "dB",
                    format: "%+.0f"
                )
                measurementSlider(
                    title: L("Master 終點", "Master End", language: appLanguage),
                    value: $masterEndDB,
                    range: -48 ... 0,
                    suffix: "dB",
                    format: "%+.0f"
                )
                HStack(spacing: 18) {
                    Text(L("Master 間隔", "Master Step", language: appLanguage))
                        .frame(width: 120, alignment: .leading)
                    Slider(value: $masterStepDB, in: 1 ... 12, step: 1)
                    Text(String(format: "%.0f dB", masterStepDB))
                        .monospacedDigit()
                        .frame(width: 76, alignment: .trailing)
                }
                Toggle(L("以 SPL offset 顯示絕對聲壓與 ISO phon",
                         "Display absolute SPL and ISO phon using SPL offset",
                         language: appLanguage),
                       isOn: $useAbsoluteSPL)
                if useAbsoluteSPL {
                    HStack(spacing: 18) {
                        Text("SPL offset")
                            .frame(width: 120, alignment: .leading)
                        Slider(value: $splOffsetDB, in: -60 ... 60, step: 0.1)
                        Text(String(format: "%+.1f dB", splOffsetDB))
                            .monospacedDigit()
                            .frame(width: 86, alignment: .trailing)
                    }
                    Text(L("offset = 將 UMIK 校正後的 mic dBFS 對到已知 dB SPL 的差值；沒有這個基準時請保持關閉。",
                           "offset = difference mapping calibrated UMIK mic dBFS to a known dB SPL; leave off without a reference.",
                           language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 5)
        }
    }

    private func measurementSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        suffix: String,
        format: String
    ) -> some View {
        HStack(spacing: 18) {
            Text(title)
                .frame(width: 120, alignment: .leading)
            Slider(value: value, in: range, step: 1)
            Text(String(format: "%@ %@", String(format: format, value.wrappedValue), suffix))
                .monospacedDigit()
                .frame(width: 86, alignment: .trailing)
        }
    }

    private var actionPanel: some View {
        GroupBox(L("開始量測", "Start Measurement", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    if isActive {
                        Button {
                            calibration.cancelLoudnessMasterMeasurement(router: store)
                        } label: {
                            Label(L("停止並恢復音量", "Stop & Restore Volume", language: appLanguage), systemImage: "stop.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else {
                        Button {
                            startMeasurement()
                        } label: {
                            Label(L("開始 Router Master ↔ MLP 實測",
                                    "Start Router Master ↔ MLP Measurement",
                                    language: appLanguage),
                                  systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(routedOutputs.isEmpty || calibration.isAnyCalibrationActive)
                    }
                    if calibration.loudnessMeasurementProgress > 0 && isActive {
                        ProgressView(value: calibration.loudnessMeasurementProgress)
                            .frame(width: 220)
                    }
                    Text(calibration.loudnessMeasurementPhase.label)
                        .font(.interfaceCallout)
                        .foregroundStyle(phaseColor)
                }
                if routedOutputs.isEmpty {
                    Label(L("Matrix 目前沒有 routed output，不能做聲學實測。",
                            "No routed outputs in Matrix; acoustic measurement cannot run.",
                            language: appLanguage),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .padding(.vertical, 5)
        }
    }

    private var resultPanel: some View {
        GroupBox(L("量測結果", "Measurement Results", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                if let report = calibration.loudnessMeasurementReport {
                    HStack(spacing: 18) {
                        resultMetric("Output", report.outputName)
                        resultMetric(L("頻率", "Frequency", language: appLanguage), frequencyLabel(report.frequencyHz))
                        resultMetric(L("背景", "Noise Floor", language: appLanguage), String(format: "%.1f dBFS", report.noiseLevelDBFS))
                        resultMetric("FIR trim", String(format: "%+.2f dB", report.firHeadroomTrimDB))
                        if let slope = report.slopeDBPerMasterDB {
                            resultMetric(L("實測斜率", "Measured Slope", language: appLanguage), String(format: "%+.3f dB/dB", slope))
                        }
                        if let rSquared = report.rSquared {
                            resultMetric("R²", String(format: "%.4f", rSquared))
                        }
                    }
                    Label(
                        report.absoluteSPL
                            ? L("已使用 SPL offset；phon 是 ISO 226 純音等響度估計，不是房間校正結果。",
                                "SPL offset applied; phon is an ISO 226 pure-tone equal-loudness estimate, not a room correction result.",
                                language: appLanguage)
                            : L("目前顯示 mic dBFS；ISO correction 已計入相對曲線，但尚未宣稱絕對 dB SPL／phon。",
                                "Showing mic dBFS; ISO correction is included in the relative curve without claiming absolute dB SPL/phon.",
                                language: appLanguage),
                        systemImage: report.absoluteSPL ? "checkmark.seal.fill" : "info.circle.fill"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(report.absoluteSPL ? .green : .orange)
                    LoudnessMasterMeasurementChart(
                        points: report.points,
                        absoluteSPL: report.absoluteSPL
                    )
                    .frame(height: 250)
                    measurementTable(report)
                } else {
                    Text(L("尚未量測。按下開始後，App 會依序播放固定測試音並逐步改變 Router Master；不會播放你目前的音樂內容。",
                           "Not measured yet. Pressing Start plays a fixed test tone while stepping Router Master; your current audio playback is muted.",
                           language: appLanguage))
                        .foregroundStyle(.secondary)
                }
                if case .failed(let message) = calibration.loudnessMeasurementPhase {
                    Label(message, systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                }
            }
            .padding(.vertical, 5)
        }
    }

    private func resultMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.interfaceCaption).foregroundStyle(.secondary)
            Text(value).font(.interfaceCallout.monospacedDigit().weight(.semibold))
        }
    }

    private func measurementTable(_ report: LoudnessMasterMeasurementReport) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Master").frame(width: 85, alignment: .leading)
                Text(report.absoluteSPL
                    ? L("實測 SPL", "Measured SPL", language: appLanguage)
                    : L("實測 mic dBFS", "Measured mic dBFS", language: appLanguage))
                    .frame(width: 125, alignment: .leading)
                Text("ISO adjusted")
                    .frame(width: 125, alignment: .leading)
                Text("ISO correction")
                    .frame(width: 120, alignment: .leading)
                Text("Target phon")
                    .frame(width: 90, alignment: .leading)
                Text(report.absoluteSPL
                    ? L("phon／SNR", "phon / SNR", language: appLanguage)
                    : "SNR")
                    .frame(width: 120, alignment: .leading)
            }
            .font(.interfaceCaption.weight(.semibold))
            .foregroundStyle(.secondary)
            ForEach(report.points) { point in
                HStack {
                    Text(String(format: "%+.1f dB", point.routerMasterDB))
                        .frame(width: 85, alignment: .leading)
                    Text(levelLabel(point, absoluteSPL: report.absoluteSPL))
                        .frame(width: 125, alignment: .leading)
                    Text(String(format: "%+.2f", point.isoAdjustedLevelDBFS))
                        .frame(width: 125, alignment: .leading)
                    Text(String(format: "%+.2f dB", point.isoCorrectionDB))
                        .frame(width: 120, alignment: .leading)
                    Text(String(format: "%.1f", point.targetPhon))
                        .frame(width: 90, alignment: .leading)
                    Text(snrLabel(point, absoluteSPL: report.absoluteSPL))
                        .frame(width: 120, alignment: .leading)
                }
                .font(.interfaceCaption.monospacedDigit())
            }
        }
    }

    private var phaseColor: Color {
        switch calibration.loudnessMeasurementPhase {
        case .failed: return .red
        case .completed: return .green
        case .cancelled: return .orange
        default: return .cyan
        }
    }

    private func startMeasurement() {
        calibration.startLoudnessMasterMeasurement(
            router: store,
            output: selectedOutput,
            frequencyHz: frequencyHz,
            delaySeconds: delaySeconds,
            signalLevelDBFS: signalLevelDBFS,
            masterStartDB: masterStartDB,
            masterEndDB: masterEndDB,
            masterStepDB: masterStepDB,
            referencePhon: referencePhon,
            useAbsoluteSPL: useAbsoluteSPL,
            splOffsetDB: splOffsetDB
        )
    }

    private func normalizeSelectedOutput() {
        if let first = routedOutputs.first, !routedOutputs.contains(selectedOutput) {
            selectedOutput = first
        }
    }

    private func outputLabel(_ output: Int) -> String {
        store.outputLabels.indices.contains(output)
            ? "OUT \(output + 1) · \(store.outputLabels[output])"
            : "OUT \(output + 1)"
    }

    private func frequencyLabel(_ frequency: Double) -> String {
        frequency >= 1_000
            ? String(format: "%.1f kHz", frequency / 1_000)
            : String(format: "%.1f Hz", frequency)
    }

    private func levelLabel(
        _ point: LoudnessMasterMeasurementPoint,
        absoluteSPL: Bool
    ) -> String {
        if absoluteSPL, let spl = point.estimatedSPL {
            return String(format: "%.2f dB SPL", spl)
        }
        return String(format: "%+.2f dBFS", point.microphoneLevelDBFS)
    }

    private func snrLabel(
        _ point: LoudnessMasterMeasurementPoint,
        absoluteSPL: Bool
    ) -> String {
        if absoluteSPL, let phon = point.estimatedPhon {
            return String(format: "%.1f phon · %.1f dB", phon, point.signalToNoiseDB)
        }
        return String(format: "%.1f dB", point.signalToNoiseDB)
    }
}

struct LoudnessMasterMeasurementChart: View {
    let points: [LoudnessMasterMeasurementPoint]
    let absoluteSPL: Bool
    @Environment(\.appLanguage) private var appLanguage

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(0.22))
                Canvas { context, size in
                    drawChart(context: &context, size: size)
                }
                .padding(.leading, 42)
                .padding(.bottom, 28)
                .padding(.top, 14)
                Text(absoluteSPL ? "dB SPL" : "mic dBFS")
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                    .position(x: 25, y: 18)
                Text("Router Master (dB)")
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                    .position(x: proxy.size.width / 2, y: proxy.size.height - 8)
            }
        }
        .accessibilityLabel(L("Router Master 與聽音位置實測聲壓關係",
                              "Router Master vs. measured listening-position SPL",
                              language: appLanguage))
    }

    private func drawChart(context: inout GraphicsContext, size: CGSize) {
        guard points.count >= 1 else { return }
        let xValues = points.map(\.routerMasterDB)
        let primaryValues = points.map(primaryValue)
        let adjustedValues = points.map(adjustedValue)
        let xMin = min(xValues.min() ?? -48, xValues.max() ?? 0)
        let xMax = max(xValues.max() ?? 0, xMin + 1)
        let rawMin = min(primaryValues.min() ?? -60, adjustedValues.min() ?? -60)
        let rawMax = max(primaryValues.max() ?? 0, adjustedValues.max() ?? 0)
        let yMin = floor((rawMin - 3) / 5) * 5
        let yMax = ceil((rawMax + 3) / 5) * 5
        let safeYMax = max(yMax, yMin + 5)

        var grid = Path()
        for index in 0...5 {
            let ratio = CGFloat(index) / 5
            let y = size.height * (1 - ratio)
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
        }
        for index in 0...4 {
            let ratio = CGFloat(index) / 4
            let x = size.width * ratio
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: size.height))
        }
        context.stroke(grid, with: .color(.white.opacity(0.10)), lineWidth: 1)
        drawLine(
            values: primaryValues,
            color: .cyan,
            context: &context,
            size: size,
            xMin: xMin,
            xMax: xMax,
            yMin: yMin,
            yMax: safeYMax
        )
        drawLine(
            values: adjustedValues,
            color: .orange,
            context: &context,
            size: size,
            xMin: xMin,
            xMax: xMax,
            yMin: yMin,
            yMax: safeYMax
        )
    }

    private func drawLine(
        values: [Double],
        color: Color,
        context: inout GraphicsContext,
        size: CGSize,
        xMin: Double,
        xMax: Double,
        yMin: Double,
        yMax: Double
    ) {
        guard let first = points.first, let firstValue = values.first else { return }
        var path = Path()
        path.move(to: point(
            x: first.routerMasterDB,
            y: firstValue,
            size: size,
            xMin: xMin,
            xMax: xMax,
            yMin: yMin,
            yMax: yMax
        ))
        for index in 1..<min(points.count, values.count) {
            path.addLine(to: point(
                x: points[index].routerMasterDB,
                y: values[index],
                size: size,
                xMin: xMin,
                xMax: xMax,
                yMin: yMin,
                yMax: yMax
            ))
        }
        context.stroke(path, with: .color(color), lineWidth: 2.5)
    }

    private func point(
        x: Double,
        y: Double,
        size: CGSize,
        xMin: Double,
        xMax: Double,
        yMin: Double,
        yMax: Double
    ) -> CGPoint {
        CGPoint(
            x: size.width * CGFloat((x - xMin) / max(0.000_001, xMax - xMin)),
            y: size.height * CGFloat(1 - (y - yMin) / max(0.000_001, yMax - yMin))
        )
    }

    private func primaryValue(_ point: LoudnessMasterMeasurementPoint) -> Double {
        absoluteSPL ? (point.estimatedSPL ?? point.microphoneLevelDBFS) : point.microphoneLevelDBFS
    }

    private func adjustedValue(_ point: LoudnessMasterMeasurementPoint) -> Double {
        absoluteSPL
            ? (point.estimatedSPL ?? point.microphoneLevelDBFS) + point.isoCorrectionDB
            : point.isoAdjustedLevelDBFS
    }
}
