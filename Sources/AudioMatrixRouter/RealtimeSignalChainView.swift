import AudioMatrixCore
import SwiftUI

/// All telemetry comes from the existing 0.5-second UI snapshot. Reading the
/// small gain ledger is side-effect free; never use a reconciling hot-swap
/// getter from a View body or inspect the FIR coefficient buffers here.
struct RealtimeSignalChainView: View {
    @ObservedObject var store: RouterStore
    @ObservedObject private var runtime: RouterRuntimeUIStore
    @Environment(\.appLanguage) private var appLanguage
    @State private var selectedOutput = -1
    @State private var showExplanations = false

    init(store: RouterStore) {
        self.store = store
        runtime = store.runtimeUI
    }

    private var output: Int? {
        store.routedOutputIndices.contains(selectedOutput)
            ? selectedOutput : store.routedOutputIndices.first
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack { selection; Spacer(); Toggle(L("展開全部解說", "Expand All Explanations", language: appLanguage), isOn: $showExplanations).toggleStyle(.checkbox) }
                    VStack(alignment: .leading) { selection; Toggle(L("展開全部解說", "Expand All Explanations", language: appLanguage), isOn: $showExplanations).toggleStyle(.checkbox) }
                }
                Text(L(
                    "每層先看「輸入 → 如何處理 → 送往／結果」，再看共同計算。這是依目前設定的運算示意，不是逐 sample 重播；標示 DSP／Tap 的值才是引擎回報。詳細參數可逐層展開，或勾選「展開全部解說」。",
                    "Read each stage as Input → Processing → Output / Result, followed by the combined formula. This illustrates the active configuration rather than replaying samples; only values labeled DSP or Tap come from engine telemetry. Expand individual stages or check Expand All Explanations for full details.",
                    language: appLanguage
                ))
                    .flowFont(16).foregroundStyle(.secondary)
                SignalChainPeakStrip(peaks: peaks)
                Text(L(
                    "青色柱：最近診斷視窗的 sample peak（−90…0 dBFS）。橘色數字：超界。—：未取得播放資料。各點不是同一 sample，不宜直接相減當作增益。",
                    "Cyan bar: latest diagnostic window sample peak (−90…0 dBFS). Orange value: over 0 dBFS. —: no playback telemetry. Taps are independent window peaks and should not be subtracted as gain.",
                    language: appLanguage
                ))
                    .flowFont(14).foregroundStyle(.secondary)
                if !store.state.isRunning || store.calibrationAudioActive || runtime.outputDiagnostics == nil {
                    Label(store.calibrationAudioActive
                          ? L("量測流程中：下圖保留播放設定供參考；測試訊號與各量測的旁路策略可能不同，不能當作播放補償已套用。",
                              "Measurement active: playback settings remain visible for reference only; test signals and per-measurement bypass policies differ and do not indicate applied playback correction.",
                              language: appLanguage)
                          : L("\(store.state.label) · 設定示意／等待診斷；尚未確認實際輸出。",
                              "\(store.state.label) · Configuration preview / awaiting diagnostics; live output not yet confirmed.",
                              language: appLanguage),
                          systemImage: "exclamationmark.triangle.fill")
                        .flowFont(16).foregroundStyle(.orange)
                }
                directAppBranches
                SignalChainDiagram(sections: sections, showExplanations: showExplanations)
                SignalChainBlockView(block: .init(id: "programRecording",
                    title: L("同步錄音／分析 · 平行觀測", "Program Recording / Analysis · Parallel Tap", language: appLanguage),
                    symbol: "record.circle",
                    state: store.programRecordingActive
                        ? L("正在錄音 · 播放路徑保持原值", "Recording · Playback Path Unchanged", language: appLanguage)
                        : L("待命 · 工作台按開始才錄音", "Standby · Starts Only on User Action", language: appLanguage),
                    value: L("Final gain／峰值保護後 → 多聲道數位 WAV\n獨立麥克風 AUHAL → 單聲道 WAV\n停止後 → 頻譜、時戳、參數時間軸與係數資產",
                             "Post Final gain / limiter → Multichannel digital WAV\nDedicated mic AUHAL → Mono WAV\nAfter stop → Spectra, timestamps, parameter timeline & coefficient assets",
                             language: appLanguage),
                    explanation: L("主裝置錄 AUHAL client buffer；次裝置錄送入 ring／重採樣前的邏輯輸出。App Direct 獨立圖不收錄。麥克風不送回 Matrix，保留原取樣率。錄音只複製到有限緩衝，不新增播放增益；FFT、寫檔在停止後執行。時戳可選共同時段，不能代表聲學 Delay／Phase 已對齊；頻譜各自歸一，不能直接用 dBFS 差推算 SPL。",
                                   "Primary device records the AUHAL client buffer; secondary devices record logical outputs before ring/ASRC. Isolated App Direct graphs are excluded. Mic audio stays at its native rate and never feeds back into the Matrix. Recording copies into bounded buffers with zero added playback gain; FFT and disk writes run after stop. Timestamps align capture spans only—not acoustic Delay/Phase—and normalized spectra cannot be subtracted for SPL.",
                                   language: appLanguage),
                    tone: store.programRecordingActive ? .active : .information), showExplanation: showExplanations)
                AutomaticCalibrationFlowNote()
                callbackCost
                DisclosureGroup(L("不在這條播放鏈上的功能", "Off-Chain Tools & Control Surfaces", language: appLanguage)) {
                    Text(L(
                        "LFE 帶內量測在開始前固定配平頻帶，分開報告錄音品質、電平建議與頻響形狀。中置測試增量在結果扣回；自動模式保留同一比較頻帶與 SUB 上限，遇到頻響差異或訊噪比限制便停止音量搜尋。這條量測旁路 Bass，不能代替 main／SUB／sum 的交越驗證。套用後只有低頻配對基準進入下方 Final gain。",
                        "LFE In-Band Calibration locks alignment bands before starting and reports capture quality, trim advice, and response shape separately. Center probe boost is subtracted back out; automatic mode holds the same bands and SUB ceiling, stopping if response shape or SNR limits are hit. This measurement bypasses Bass Management and cannot substitute for Main/SUB/Sum crossover verification. Once applied, only the low-frequency alignment baseline enters Final gain below.",
                        language: appLanguage
                    ))
                        .flowFont(14).foregroundStyle(.secondary)
                    Text(L(
                        "Raw ESS／Timing／After 量測、自動 FIR 設計、null 分類、ISO 基準量測、Calibration 頁「頻譜總覽」離線互動 HTML 檢視器與離線 benchmark 是產生設定或檢視證據的工具；只有套用後的處理才進入播放鏈。離線頻譜總覽於背景執行緒唯讀組裝目前 Profile 的 FIR、ESS、粉紅噪音、Bass After 與帶內校準快照，再以系統瀏覽器開啟，不新增播放 DSP 或輪詢。介面語言切換（繁體中文／English (US)）僅影響文字顯示，不新增 DSP 或中斷播放。人工 PEQ 記錄與已封存的靜態 ISO 設計不代表目前正在處理聲音。LAN 與選單列共用 Master、SUB 衰減、ISO、Bass／比較預留、Dolby 與 headroom 策略；只是控制入口，不會再增加一次音訊增益。LAN 狀態讀取不會重新提交 DSP。MCP 頁面可查看模型呼叫的 Before、Timing、After、FIR 設計、輸出校正與低頻管理；沿用原工作台與播放檢查。模型發聲受本輪音量上限限制，長時間工作保存參數、結果與證據身分，LAN 的 MCP 頁面同步顯示。",
                        "Raw ESS/Timing/After capture, automatic FIR design, null classification, ISO reference tests, the Calibration Spectrum Explorer offline HTML viewer, and offline benchmarks generate settings or inspect evidence; only applied corrections enter the playback chain. Spectrum Explorer builds a read-only snapshot of the active profile's FIR, ESS, pink noise, Bass After, and in-band data on a background task and opens in the system browser without adding DSP or polling. Language switching (Traditional Chinese / English (US)) affects display text only and never adds DSP or interrupts audio. Manual PEQ notes and archived static ISO presets do not process live audio. LAN and Menu Bar controls share Master, SUB attenuation, ISO, Bass/comparison reserve, Dolby, and headroom policies without adding duplicate gain; LAN status reads never re-submit DSP. The MCP page mirrors model-driven Workbench jobs, limits, and evidence across the app and LAN.",
                        language: appLanguage
                    ))
                        .flowFont(14).foregroundStyle(.secondary)
                    Text(L(
                        "LAN 電平按需讀取引擎的原子快照，可在 LAN 頁面關閉更新；不使用前景 UI 快取，也不喚醒 App 的高頻畫面更新。LFE／SUB 額外衰減的數值格與開關共用原設定；關閉保留數值。LAN／選單列的 Routing Profile 先選取再套用，取代 Matrix／Safe Sum 並沿用播放檢查，不新增 DSP 層。",
                        "LAN level meters read engine atomic snapshots on demand and can be disabled on the LAN page without waking high-rate UI refreshes. LFE/SUB safety attenuation fields and switches share the same stored setting and retain values when disabled. LAN and Menu Bar Routing Profiles select-then-apply over Matrix/Safe Sum using standard playback checks without adding a DSP layer.",
                        language: appLanguage
                    ))
                        .flowFont(14).foregroundStyle(.secondary)
                }
            }.padding(6)
        } label: {
            Label(L("Realtime signal chain · 完整播放路徑", "Realtime Signal Chain · Complete Playback Path", language: appLanguage),
                  systemImage: "point.3.connected.trianglepath.dotted")
                .flowFont(18, weight: .semibold)
        }
    }

    private var directAppBranches: some View {
        let routes = store.configuration.appRoutes.filter { $0.mode == .direct && $0.isEnabled }
        return DisclosureGroup(L("平行路徑 · App 直接輸出（\(routes.count) 個設定；不經下方主 Matrix 鏈）",
                                 "Parallel Path · App Direct Output (\(routes.count) configured; bypasses main Matrix chain below)",
                                 language: appLanguage)) {
            if routes.isEmpty {
                Text(L("目前沒有啟用的 App 直接輸出設定。", "No enabled App Direct output routes.", language: appLanguage))
                    .flowFont(14).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 245), spacing: 10)], alignment: .leading) {
                    ForEach(routes) { route in
                        let status = runtime.appRouteStatuses[route.bundleID]
                        let sep = L("、", ", ", language: appLanguage)
                        let names = route.outputDeviceUIDs.map { uid in
                            store.catalog.devices.first(where: { $0.uid == uid })?.name ?? L("裝置未連線", "Device Offline", language: appLanguage)
                        }.joined(separator: sep)
                        SignalChainBlockView(block: .init(id: route.bundleID,
                            title: route.displayName, symbol: "app.connected.to.app.below.fill",
                            state: status?.message ?? L("等待 App 路由回報", "Awaiting App route telemetry", language: appLanguage),
                            value: L("App tap → ring／ASRC → stereo 路由 \(db(route.gainTrimDB)) → \(names.isEmpty ? "未指定輸出" : names)",
                                     "App tap → ring/ASRC → stereo route \(db(route.gainTrimDB)) → \(names.isEmpty ? "No output assigned" : names)",
                                     language: appLanguage),
                            explanation: L("這是獨立 App Direct router；不通過下方主 Matrix 的 Bass、Timing、DRC、Loudness 或 Router Master。此處沒有它的逐級 peak tap，不使用主引擎的診斷冒充。直接路由狀態可能在主 Router 停止時仍獨立更新。",
                                           "Independent App Direct router; bypasses the main Matrix Bass, Timing, DRC, Loudness, and Router Master stages below. It has no per-stage peak taps and never borrows main engine telemetry. Direct route status may update even while the main Router is stopped.",
                                           language: appLanguage),
                            tone: status?.isRunning == true ? .active : .pending), showExplanation: showExplanations)
                    }
                }
            }
        }.flowFont(16)
    }

    private var callbackCost: some View {
        DisclosureGroup(L("實際 callback 分段耗時（全域）", "Live Callback Stage Timing (Global)", language: appLanguage)) {
            if store.state.isRunning, let d = runtime.outputDiagnostics {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(format: L("最近 callback %.1f µs · deadline 使用率 %.1f%%",
                                          "Last callback %.1f µs · deadline usage %.1f%%",
                                          language: appLanguage),
                                Double(d.lastCallbackNanoseconds) / 1000, Double(d.lastDeadlineUtilizationPPM) / 10000))
                    Text(String(format: "Input %.1f · Matrix + Bass + Timing %.1f · FIR + Loudness + Final gain %.1f µs",
                                Double(d.lastInputStageNanoseconds) / 1000, Double(d.lastMatrixStageNanoseconds) / 1000, Double(d.lastFIRStageNanoseconds) / 1000))
                    Text(String(format: "Primary copy %.1f · Secondary ring %.1f · Shadow %.1f µs",
                                Double(d.lastPrimaryCopyStageNanoseconds) / 1000, Double(d.lastSecondaryStageNanoseconds) / 1000, Double(d.lastShadowStageNanoseconds) / 1000))
                    Text(L("這是最近一次 callback 的分組耗時，不是 P99 benchmark；FIR 欄位實際包含 Loudness 與 output gain，不能當作 FIR 單獨成本。",
                           "Grouped timing from the most recent callback, not a P99 benchmark; the FIR stage includes Loudness and output gain and does not represent standalone FIR cost.",
                           language: appLanguage))
                }.flowFont(14, monospaced: true).foregroundStyle(.secondary).textSelection(.enabled)
            } else {
                Text(L("Router 未運作或尚無診斷。", "Router stopped or no diagnostics yet.", language: appLanguage))
                    .flowFont(14).foregroundStyle(.secondary)
            }
        }
    }

    private var peaks: [SignalChainPeak] {
        let diagnostic = output.flatMap { runtime.outputTrimDiagnostics.indices.contains($0) ? runtime.outputTrimDiagnostics[$0] : nil }
        let valid = store.state.isRunning && !store.calibrationAudioActive
            && runtime.outputDiagnostics != nil && (diagnostic?.callbackIndex ?? 0) > 0
        return [
            .init(id: "raw", title: "① Raw Matrix", decibels: valid ? diagnostic?.rawMatrixPeakDecibels : nil),
            .init(id: "timing", title: L("② Bass／Timing · 限幅前", "② Bass/Timing · Pre-Clip", language: appLanguage), decibels: valid ? diagnostic?.correctedMatrixPeakDecibels : nil),
            .init(id: "fir", title: "③ FIR + Loudness", decibels: valid ? diagnostic?.postFIRPeakDecibels : nil),
            .init(id: "trim", title: L("④ Final gain／保護後", "④ Post Final Gain / Limiter", language: appLanguage), decibels: valid ? diagnostic?.postTrimPeakDecibels : nil),
            .init(id: "hardware", title: "⑤ AUHAL buffer", decibels: valid ? diagnostic?.hardwareBufferPeakDecibels : nil)
        ]
    }

    private var selection: some View {
        HStack {
            Text(L("追蹤輸出", "Tracked Output", language: appLanguage)).flowFont(17, weight: .bold)
            Picker(L("追蹤輸出", "Tracked Output", language: appLanguage), selection: Binding(get: { output ?? -1 }, set: { selectedOutput = $0 })) {
                if store.routedOutputIndices.isEmpty { Text(L("無 routing", "Unrouted", language: appLanguage)).tag(-1) }
                ForEach(store.routedOutputIndices, id: \.self) { index in
                    Text(outputTitle(index)).tag(index)
                }
            }.labelsHidden().frame(maxWidth: 280)
        }
    }

    private func outputTitle(_ index: Int) -> String {
        let role = store.playbackCorrection(forOutput: index)?.role.shortLabel ?? L("未指定", "Unassigned", language: appLanguage)
        return "OUT \(index + 1) · \(role)"
    }

    private var sections: [SignalChainSection] {
        let lang = appLanguage
        let sep = L("、", ", ", language: lang)
        let o = output
        let correction = o.flatMap { store.playbackCorrection(forOutput: $0) }
        let ledger = o.flatMap { store.gainLedger(forOutput: $0) }
        let d = o.flatMap { runtime.outputTrimDiagnostics.indices.contains($0) ? runtime.outputTrimDiagnostics[$0] : nil }
        let running = store.state.isRunning && !store.calibrationAudioActive && runtime.outputDiagnostics != nil
        let measured = running && (d?.callbackIndex ?? 0) > 0
        let fir = runtime.playbackFIRDiagnostics
        let swap = runtime.playbackFIRHotSwapDiagnostics
        let loud = runtime.loudnessDiagnostics
        let bass = store.bassManagementSettings
        let lf = correction?.role.isLowFrequency == true
        let sub = o != nil && o == store.bassGainManagedSubOutputIndex
        let endpoints = store.bassOutputEndpoints
        let main = bass.mains.first { item in
            guard let o, endpoints.indices.contains(o) else { return false }
            return item.endpoint == endpoints[o]
        }
        let bassHere = bass.requiresPlaybackStage && (sub || main != nil)
        let profile = store.playbackCalibrationEnabled && correction != nil
        // Inspect only the selected configuration row. The cached headroom
        // sum can include a synthetic SUB reservation and is not the matrix
        // coefficient sum; do not present that budget as signal arithmetic.
        let configuredInputs = o.map { out in
            (0..<store.configuration.matrixInputCount).filter { input in
                let index = out * store.configuration.matrixInputCount + input
                return store.configuration.matrixGains.indices.contains(index)
                    && store.configuration.matrixGains[index] != 0
            }
        } ?? []
        let inputCount = configuredInputs.count
        let matrixSum = configuredInputs.reduce(0.0) { sum, input in
            sum + Double(abs(store.configuration.matrixGains[(o ?? 0) * store.configuration.matrixInputCount + input]))
        }
        let loudState = LoudnessQuickControlState.resolve(configuration: store.loudnessRuntimeConfiguration,
            running: store.state.isRunning, measuring: store.calibrationAudioActive,
            routedOutputCount: store.routedOutputIndices.count, phase: store.loudnessRuntimeApplyPhase,
            diagnostics: loud, afterCommandBlock: store.loudnessRuntimeCommandBlockCount)
        let activeBank = ledger?.firReferences.first { $0.state == "active" }
        let bankList = ledger?.firReferences.map {
            "\($0.state) · \($0.bankID.uuidString.prefix(8)) · pre-trim \(db($0.preTrimDB)) / dry \(db($0.dryReferenceDB))"
        }.joined(separator: "\n") ?? L("目前沒有可用的逐聲道 Bank 帳目。", "No per-channel bank ledger available.", language: lang)

        func status(_ enabled: Bool) -> String {
            if !running {
                return enabled
                    ? L("設定開啟 · 未確認播放", "Enabled · Playback Unconfirmed", language: lang)
                    : L("設定關閉", "Disabled", language: lang)
            }
            return enabled
                ? L("播放設定開啟", "Active in Playback", language: lang)
                : L("旁路／不適用", "Bypassed / N/A", language: lang)
        }
        func tone(_ enabled: Bool) -> SignalChainBlock.Tone {
            enabled ? (running ? .active : .pending) : .bypass
        }
        func block(_ id: String, _ title: String, _ symbol: String, _ enabled: Bool,
                   _ value: String, _ explanation: String) -> SignalChainBlock {
            .init(id: id, title: title, symbol: symbol, state: status(enabled), value: value,
                  explanation: explanation, tone: tone(enabled))
        }
        func tap(_ title: String, _ value: Double?) -> String {
            guard measured, let value else { return L("\(title)：無即時資料", "\(title): no live data", language: lang) }
            return L("\(title)：\(peak(value))", "\(title): \(peak(value))", language: lang)
        }

        let sourceNames = runtime.inputDiagnostics.map { $0.name }.joined(separator: sep)
        let rates = runtime.inputDiagnostics.map {
            "\($0.name): \(Int($0.sourceSampleRate)) → \(Int($0.engineSampleRate)) Hz · ring \($0.availableFrameCount)/\($0.ringCapacityFrameCount)"
        }.joined(separator: "\n")
        let capturePeak = runtime.inputDiagnostics.map(\.capturedPeakDecibels).max()
        let enginePeak = runtime.inputDiagnostics.map(\.enginePeakDecibels).max()
        let sourceObservation = running
            ? L("全域輸入最大峰值 · Captured \(peak(capturePeak)) → Engine \(peak(enginePeak))；來源獨立明細見下方表格。",
                "Global max input peak · Captured \(peak(capturePeak)) → Engine \(peak(enginePeak)); see per-source breakdown in the table below.",
                language: lang)
            : L("輸入量測點：Captured（裝置送入）→ Engine（ring／ASRC 後）；未運作時不沿用舊峰值。",
                "Input taps: Captured (from device) → Engine (post ring/ASRC); stale peaks are not carried over when stopped.",
                language: lang)
        let sourceIssues = runtime.inputDiagnostics.reduce(UInt64(0)) {
            $0 + $1.droppedFrameCount + $1.underrunCount + $1.capturedOverRangeCount
                + $1.engineOverRangeCount + $1.capturedNonFiniteCount + $1.engineNonFiniteCount
        }
        let hardware = runtime.outputDiagnostics
        let limitMode = measured ? d?.lfeProtectionMode ?? 0 : 0
        let integratedBass = d?.integratedBassHeadroom == true && running
        let integratedDesign = bass.integratedHeadroom
        let bassPeakEstimate = ledger?.integratedBassPeakBound.map { db(20 * log10($0)) } ?? "—"
        let timingBoundary = integratedBass
            ? L("浮點通過 → DRC FIR", "Float Pass-Through → DRC FIR", language: lang)
            : L("±1 硬限幅 → DRC FIR", "±1 Hard Clip → DRC FIR", language: lang)
        let finalProtectionTitle = integratedBass
            ? L("整合預留 · 輸出峰值保護", "Integrated Headroom · Output Peak Limiter", language: lang)
            : L("LFE Peak limiter／Gate", "LFE Peak Limiter / Gate", language: lang)
        var result: [SignalChainSection] = [
            .init(id: "input",
                  title: L("來源 → 緩衝與取樣率轉換", "Sources → Buffering & Sample Rate Conversion", language: lang),
                  connection: L("硬體／BlackHole／App tap → 各來源 ring buffer／ASRC → Matrix 輸入",
                                "Hardware / BlackHole / App tap → per-source ring buffer / ASRC → Matrix inputs", language: lang),
                  blocks: [
                block("source", L("來源與 App Capture", "Sources & App Capture", language: lang), "waveform", !runtime.inputDiagnostics.isEmpty,
                      sourceNames.isEmpty ? L("尚無輸入診斷", "No input diagnostics yet", language: lang) : sourceNames,
                      L("全域來源清單。App 的直接輸出路由不一定經過 Matrix；只有送入 Matrix 的 capture 才進入這條鏈。系統／來源音量發生在 Router 之前，不是 Router Master。",
                        "Global input list. App Direct routes may bypass the Matrix; only captures routed to Matrix enter this chain. System/source volume occurs upstream of the Router, not in Router Master.", language: lang)),
                block("asrc", "Ring / ASRC", "arrow.triangle.2.circlepath", !runtime.inputDiagnostics.isEmpty,
                      rates.isEmpty ? L("等待來源取樣率與緩衝資料", "Awaiting source sample rates and buffer state", language: lang) : rates,
                      L("各來源先緩衝並依引擎時鐘讀取；取樣率不同時進行轉換。這裡不做 ISO 補償。完整 drop、underrun 與裝置時鐘資訊在 Input source 表格。",
                        "Each source buffers into a ring and adapts to the engine clock; mismatched rates undergo ASRC. No ISO loudness occurs here. Full drop, underrun, and clock telemetry appear in the Input Source table.", language: lang)),
                .init(id: "inputEvidence",
                      title: L("輸入診斷", "Input Diagnostics", language: lang),
                      symbol: "stethoscope",
                      state: L("全域 · 歷史累計", "Global · Historical Totals", language: lang),
                      value: L("drop／underrun／超界／非有限值事件合計 \(sourceIssues)",
                               "Total drop / underrun / over-range / non-finite events: \(sourceIssues)", language: lang),
                      explanation: L("累計非零代表曾經發生事件，不代表此刻仍在故障；各計數單位不同，合計只供尋找異常，不能當作故障率。0 dBFS 以上浮點輸入不等於已在來源削波，但後續有硬限幅邊界。",
                                     "Non-zero totals indicate past events, not necessarily an active fault; counters use different units and serve as an anomaly indicator rather than a failure rate. Floating-point input above 0 dBFS is not yet clipped at the source, though downstream clip boundaries apply.", language: lang),
                      tone: sourceIssues > 0 ? .warning : .information)
            ], observation: sourceObservation),
            .init(id: "matrix",
                  title: L("Matrix 路由與加總", "Matrix Routing & Summing", language: lang),
                  connection: L("多個輸入 × 交點增益 → 所選輸出的加總；Safe Sum 已反映在交點增益內",
                                "Inputs × crosspoint gains → summed output; Safe Sum normalization is already embedded in crosspoint gains", language: lang),
                  blocks: [
                block("routing", L("Routing／靜音／交點增益", "Routing / Mute / Crosspoints", language: lang), "square.grid.3x3", inputCount > 0,
                      L("\(inputCount) 條來源 · Σ|gain| \(String(format: "%.3f", matrixSum))",
                        "\(inputCount) source(s) · Σ|gain| \(String(format: "%.3f", matrixSum))", language: lang),
                      L("所選輸出來源：\(o.map { store.matrixActiveInputLabels(forOutput: $0).joined(separator: "、") } ?? "無")。交點增益平滑切換；Bass 管理的 SUB 也能從主聲道分支取得低頻，即使它沒有直接 Matrix 輸入。",
                        "Sources feeding this output: \(o.map { store.matrixActiveInputLabels(forOutput: $0).joined(separator: ", ") } ?? "none"). Crosspoint gains ramp smoothly; a Bass-managed SUB also receives redirected lows from mains even without direct Matrix inputs.", language: lang)),
                block("safeSum", "Safe Sum", "shield.lefthalf.filled", store.configuration.safeSumEnabled,
                      store.configuration.safeSumEnabled
                          ? L("路由係數已正規化", "Crosspoint coefficients normalized", language: lang)
                          : L("依使用者交點增益相加", "Summed with raw user crosspoint gains", language: lang),
                      L("這是修改 Matrix 係數的規則，不是下游另乘一次衰減，也不是動態壓縮。它不能消除輸入本身超過 0 dBFS、濾波峰值或後續增益。",
                        "Normalizes Matrix coefficients directly—not a separate downstream trim or compressor. It cannot prevent over-0 dBFS inputs, filter ringing peaks, or downstream boost.", language: lang)),
                .init(id: "measurement",
                      title: L("校準／ESS 注入入口", "Calibration / ESS Injection Point", language: lang),
                      symbol: "mic",
                      state: store.calibrationAudioActive
                          ? L("量測控制中", "Measurement Active", language: lang)
                          : L("播放時未使用", "Inactive During Playback", language: lang),
                      value: L("直出測試在 Timing 前；Bass 合流在分頻前注入",
                               "Direct sweeps inject before Timing; Bass summation injects before crossovers", language: lang),
                      explanation: L(
                        "量測種類決定要保留或旁路哪些處理。全頻 Level 採 500–2000 Hz 頻帶粉紅噪音（低頻 40–80 Hz），並以重疊 Hann 子視窗中位數抗瞬態干擾；全頻 FIR After 驗證可選擇補償 Bank Pre-Trim 測試電平（上限 −18 dBFS、不超過 Before 實際喇叭驅動、LFE 不補，解卷積自動扣回數位增量）；LFE 帶內校準輪播中置與 LFE 的粉紅噪音，量測時保留 FIR A／B，旁路低頻合流、等響度與 Dolby 格式增益。Bass main／SUB／sum 依各自有效交越頻帶評估 SNR，手動量測可選略過 50／60 Hz 單一市電頻點（不影響播放或自動校準），離線 ESS 寬頻估算、交越相位建議與動態頻譜總覽皆不新增播放 DSP。",
                        "Each measurement mode sets its own bypass policy. Level calibration uses 500–2,000 Hz pink noise (40–80 Hz for LF) with overlapping Hann sub-window medians for transient immunity. Full-range FIR After optionally compensates Bank Pre-Trim drive (capped at −18 dBFS, speaker drive ≤ Before, LFE unchanged, excitation gain removed by deconvolution). LFE In-Band alternates Center and LFE pink noise while keeping FIR A/B and bypassing Bass, ISO Loudness, and Dolby gain. Bass Main/SUB/Sum evaluates passband SNR with optional manual 50/60 Hz hum-bin exclusion; offline ESS level estimation, crossover optimization, and Spectrum Explorer add no playback DSP.",
                        language: lang
                      ),
                      tone: store.calibrationAudioActive ? .warning : .bypass)
            ], observation: tap(L("Tap 1 · Raw Matrix（Bass 分頻前）", "Tap 1 · Raw Matrix (Pre-Bass)", language: lang), d?.rawMatrixPeakDecibels)),
            .init(id: "bass",
                  title: L("Bass Management · 分支與合流／比較", "Bass Management · Branch, Sum & Comparison", language: lang),
                  connection: bass.enabled
                      ? L("主聲道 ┬ 高通 → 原輸出　└ 低通 → Σ SUB ← LFE 低通／格式增益；合流後各自走 Timing",
                          "Mains ┬ HP → original output  └ LP → Σ SUB ← LFE LP / format gain; then each enters Timing", language: lang)
                      : bass.comparisonLevelMatch
                          ? L("比較旁路：全頻原路由，沿用目前 headroom 策略", "Comparison bypass: full-range direct routing retaining current headroom policy", language: lang)
                          : L("完全旁路：不分頻，也不保留 Bass 預留", "Full bypass: no crossover and no Bass reserve", language: lang),
                  blocks: [
                block("hp", L("主聲道高通 HP", "Main High-Pass (HP)", language: lang), "line.3.horizontal.decrease", bass.enabled && main != nil,
                      main.map { "\(Int($0.crossoverHz)) Hz · \(bass.highPassOrder.title)" }
                          ?? (sub ? L("SUB 接收低頻合流", "SUB receives summed lows", language: lang) : L("此輸出未加入分頻", "Not assigned to crossover", language: lang)),
                      integratedDesign
                          ? L("每個受管理的主聲道獨立分頻。高通和轉送低通都保留分頻器的原始增益。",
                              "Each managed main crosses over independently; both HP and redirected LP preserve unity filter gain.", language: lang)
                          : L("每個受管理的主聲道獨立選擇分頻點。高通留在原主聲道，高通和低通共用該主聲道的固定預留。",
                              "Each managed main has its own crossover frequency; HP stays on the main and shares its fixed reserve with the redirected LP.", language: lang)),
                block("lp", L("主聲道低通 → SUB", "Main Low-Pass → SUB", language: lang), "arrow.triangle.branch", bass.enabled && bassHere,
                      L("\(bass.lowPassOrder.title) · 轉送 \(db(bass.redirectedGainDB))\n\(bass.mains.count) 個設定主聲道 → \(store.bassManagedSubOutputIndex.map { "OUT \($0 + 1)" } ?? "未指定 SUB")",
                        "\(bass.lowPassOrder.title) · Redirect \(db(bass.redirectedGainDB))\n\(bass.mains.count) main(s) → \(store.bassManagedSubOutputIndex.map { "OUT \($0 + 1)" } ?? "No SUB assigned")", language: lang),
                      L("各主聲道低通使用自己的分頻點。轉送的是分頻前的主聲道訊號，之後在 SUB 合流並使用 SUB 自己的 Timing／FIR。LR2 高低通組合會依引擎規則處理轉送極性。",
                        "Each main's LP uses its own crossover frequency. Pre-crossover signals redirect to SUB and pass through SUB's own Timing/FIR. LR2 pairs invert redirected polarity per engine topology.", language: lang)),
                block("lfeMix", L("全域 LFE 支路／合流前 Dolby", "Global LFE Branch / Pre-Sum Dolby", language: lang), "plus.circle", bass.enabled && bass.routeLFE,
                      L("LFE \(Int(bass.lfeCutoffHz)) Hz · 基礎 \(db(bass.lfeGainDB))\nDolby 格式增益 \(store.dolbyLFEBoostRequested && bass.routeLFE ? "+10.0" : "+0.0") dB（設定）",
                        "LFE \(Int(bass.lfeCutoffHz)) Hz · Base \(db(bass.lfeGainDB))\nDolby format gain \(store.dolbyLFEBoostRequested && bass.routeLFE ? "+10.0" : "+0.0") dB (config)", language: lang),
                      L("Bass 啟用時，Dolby +10 只加到原始 LFE 支路，再與轉送低頻合流；不會對整個 SUB 再加 +10。關閉 LFE 支路時仍可播放轉送的主聲道低頻。",
                        "When Bass Management is enabled, Dolby +10 dB applies only to the discrete LFE branch prior to summing—never to the entire mixed SUB. Disabling the LFE branch still plays redirected main bass.", language: lang)),
                block("bassReserve",
                      integratedDesign ? L("整合預留", "Integrated Headroom", language: lang) : L("濾波／合流預留", "Filter / Sum Reserve", language: lang),
                      "sum", bassHere,
                      integratedBass
                          ? L("固定預扣 0 dB\nMatrix＋Bass 峰值估算 \(bassPeakEstimate)",
                              "Fixed reserve 0 dB\nMatrix + Bass peak bound \(bassPeakEstimate)", language: lang)
                          : L("所選輸出 Bass stage：\(running ? ledger?.bassPreTrimDB.map(db) ?? "無帳目" : "等待運作")",
                              "Selected output Bass stage: \(running ? ledger?.bassPreTrimDB.map(db) ?? "no ledger" : "awaiting start")", language: lang),
                      integratedDesign
                          ? L("分流和合流保留浮點音訊。峰值估算提供給 DRC／ISO 預算。實際峰值保護在輸出音量之後。\n\(store.bassManagementStatus)",
                              "Splitting and summing remain in floating point. The peak bound informs DRC/ISO headroom budgets; actual peak limiting occurs after Final gain.\n\(store.bassManagementStatus)", language: lang)
                          : L("主聲道預留濾波峰值，SUB 另預留全部支路合流及 Dolby 空間。\n\(store.bassManagementStatus)",
                              "Mains reserve filter peak headroom; SUB reserves summed branch and Dolby headroom.\n\(store.bassManagementStatus)", language: lang)),
                block("bassComparison", L("比較音量對齊", "Comparison Level Match", language: lang), "equal", bass.comparisonLevelMatch,
                      bass.comparisonLevelMatch
                          ? (bass.enabled
                             ? L("已勾選 · 分頻開", "Enabled · Crossover On", language: lang)
                             : L("已勾選 · 分頻關，沿用目前策略", "Enabled · Crossover Off (Policy Retained)", language: lang))
                          : L("未勾選 · 分頻關閉時完整旁路", "Off · Full Bypass When Disabled", language: lang),
                      L("Dry 主聲道保持全頻，SUB 只接收自己的 Matrix row。有 LFE 支路時，保留其 LFE gain／Dolby。若實際峰值不同，輸出峰值保護可能在不同時間介入。",
                        "Dry mains stay full-range and SUB receives only its Matrix row (retaining LFE gain/Dolby if routed). Output peak limiting may engage differently if actual signal peaks differ.", language: lang))
            ], observation: L("Bass 各分支沒有獨立峰值 tap；下一個峰值已包含 Bass 與 Timing，不能把差值全歸因於 Bass。",
                              "Individual Bass branches have no dedicated peak taps; the next tap includes both Bass and Timing, so differences cannot be attributed solely to Bass.", language: lang)),
            .init(id: "timing",
                  title: L("輸出 Timing／Phase", "Output Timing / Phase", language: lang),
                  connection: L("Polarity → 分數 Delay → 一階 All-pass → \(timingBoundary)",
                                "Polarity → Fractional Delay → 1st-Order All-pass → \(timingBoundary)", language: lang),
                  blocks: [
                block("polarity", "Polarity", "plusminus", profile && correction?.invertPolarity == true,
                      correction?.invertPolarity == true
                          ? L("設定反相 × −1", "Inverted × −1", language: lang)
                          : L("設定正常 × +1", "Normal × +1", language: lang),
                      L("獨立於 FIR 的播放極性控制。Profile 旁路時不套用。量測 impulse 正負號本身不能證明需要反相；應以共同參考／After 證據判斷。",
                        "Playback polarity independent of FIR; bypassed when Profile correction is off. Impulse sign alone does not prove polarity inversion—use common-reference / After evidence.", language: lang)),
                block("delay", "Delay", "clock.arrow.circlepath", profile && (correction?.delayMilliseconds ?? 0) > 0,
                      String(format: L("設定 %.3f ms", "Configured %.3f ms", language: lang), correction?.delayMilliseconds ?? 0),
                      L("這是手動或校正後保存的播放補償，不是錄音 arrival，也不包含 FIR／裝置延遲。採分數延遲與平滑切換；設定非零不等於已通過聲學對齊驗證。",
                        "Saved playback delay compensation—not measured arrival time and excluding FIR/device latency. Uses fractional delay with smooth ramping; non-zero delay does not imply verified acoustic alignment.", language: lang)),
                block("phase", "All-pass Phase", "waveform.path", profile && correction?.phaseEnabled == true,
                      String(format: L("設定 %.1f° lag @ %.0f Hz", "Configured %.1f° lag @ %.0f Hz", language: lang),
                             correction?.phaseLagDegrees ?? 0, correction?.phaseReferenceFrequencyHz ?? 1000),
                      L("一階 all-pass 調整頻率相關相位；標示角度只在參考頻率成立，不是全頻固定角度。與 Delay、Polarity 串接；DRC FIR 的相位響應另在下一層。",
                        "1st-order all-pass adjusts frequency-dependent phase; the target lag applies at the reference frequency, not broadband. Cascades with Delay and Polarity; DRC FIR phase sits in the next stage.", language: lang)),
                .init(id: "matrixClip",
                      title: integratedBass ? L("Timing 浮點邊界", "Timing Float Safety Bound", language: lang) : L("Timing 後硬限幅", "Post-Timing Hard Clip", language: lang),
                      symbol: "exclamationmark.shield",
                      state: running ? L("作用中", "Active", language: lang) : L("等待運作", "Awaiting Start", language: lang),
                      value: integratedBass
                          ? L("歷史 Matrix 超過 0 dBFS \(d?.matrixOverRangeCount ?? 0)\n浮點邊界異常 \(d?.timingOverRangeCount ?? 0)",
                              "Historical Matrix > 0 dBFS: \(d?.matrixOverRangeCount ?? 0)\nFloat bound faults: \(d?.timingOverRangeCount ?? 0)", language: lang)
                          : L("±1（0 dBFS）\n歷史 Matrix 超界 \(d?.matrixOverRangeCount ?? 0) · Timing 超界 \(d?.timingOverRangeCount ?? 0)",
                              "±1 (0 dBFS)\nHistorical Matrix over: \(d?.matrixOverRangeCount ?? 0) · Timing over: \(d?.timingOverRangeCount ?? 0)", language: lang),
                      explanation: integratedBass
                          ? L("受管理的輸出可以帶著超過 0 dBFS 的有限值通過 Timing 和 FIR。內部絕對值界線 ±1024 處理異常，實體輸出使用下游峰值保護。",
                              "Managed outputs pass finite values > 0 dBFS through Timing and FIR. An internal ±1024 safety rail guards against faults while physical outputs rely on the downstream peak limiter.", language: lang)
                          : L("引擎在此截斷超過 ±1 的訊號。來源太大或 Matrix 加總太大時，應在此之前處理。",
                              "Engine hard-clips signals exceeding ±1 here. Hot sources or high Matrix sums must be reduced upstream.", language: lang),
                      tone: (d?.timingOverRangeCount ?? 0) > 0 ? .warning : .information)
            ], observation: tap(L("Tap 2 · Bass／Timing 後、硬限幅前", "Tap 2 · Post-Bass/Timing, Pre-Clip", language: lang), d?.correctedMatrixPeakDecibels)),
            .init(id: "fir",
                  title: L("DRC FIR／延遲匹配 Dry／Bank 切換", "DRC FIR / Latency-Matched Dry / Bank Swap", language: lang),
                  connection: L("同一輸入 →〔FIR + bank pre-trim〕或〔延遲匹配 Dry + 比較電位〕→ Wet/Dry 混合；Bank 換版採平行淡化",
                                "Same input → [FIR + bank pre-trim] or [latency-matched Dry + match trim] → Wet/Dry blend; bank swaps crossfade in parallel", language: lang),
                  blocks: [
                block("firFilter", "DRC FIR + pre-trim", "waveform.path.ecg", fir.installed && activeBank != nil,
                      L("\(fir.laneCount) lanes（全域）· 延遲 \(fir.latencySamples) samples\n所選 lane pre-trim \(activeBank.map { db($0.preTrimDB) } ?? "無帳目")\nBank \(activeBank.map { String($0.bankID.uuidString.prefix(8)) } ?? "—")",
                        "\(fir.laneCount) lanes (global) · Latency \(fir.latencySamples) samples\nLane pre-trim \(activeBank.map { db($0.preTrimDB) } ?? "no ledger")\nBank \(activeBank.map { String($0.bankID.uuidString.prefix(8)) } ?? "—")", language: lang),
                      L("目前最小相位 DRC 濾波及其 headroom trim 由 bank 擁有，只執行一次。Bank 含的相位不是跨喇叭 Delay／All-pass 自動校準。所選輸出沒有 lane 帳目時，不推測它有 FIR。\n\(bankList)",
                        "Minimum-phase DRC convolution and its headroom pre-trim are owned and executed once by the bank. FIR phase does not auto-calibrate cross-speaker Delay/All-pass. If an output has no lane ledger, FIR presence is not assumed.\n\(bankList)", language: lang)),
                .init(id: "wetDry",
                      title: L("Wet／Dry 與 A/B 比較", "Wet/Dry & A/B Comparison", language: lang),
                      symbol: "arrow.left.arrow.right",
                      state: fir.installed
                          ? (running ? L("DSP mix 回報（全域）", "DSP Mix Telemetry (Global)", language: lang) : L("等待播放確認", "Awaiting Playback Confirmation", language: lang))
                          : L("未安裝 FIR", "No FIR Installed", language: lang),
                      value: String(format: L("Wet %.0f%% → %.0f%%\nDry 比較電位 %@", "Wet %.0f%% → %.0f%%\nDry match trim %@", language: lang),
                                    fir.currentWetMix * 100, fir.targetWetMix * 100, activeBank.map { db($0.dryReferenceDB) } ?? L("無帳目", "no ledger", language: lang)),
                      explanation: L("100% Wet 是目前 FIR bank，0% Wet 是延遲匹配 Dry（無 DRC FIR）。Dry 仍可能有 Loudness、Timing 與 Bass 處理。A＝主要 FIR，B 可為 Dry 或對照 FIR；僅憑內部 slot 或 Wet 值不能識別使用者的 A/B 選項，這裡以實際 mix 和 bank ID 為準。比較電位不與 wet pre-trim 相加。",
                                     "100% Wet is the active FIR bank; 0% Wet is latency-matched Dry (no DRC FIR, though Bass, Timing, and Loudness may still be active). Internal slot or mix alone does not imply user A/B identity—rely on live mix and bank ID. Dry match trim is not summed with wet pre-trim.", language: lang),
                      tone: fir.installed ? .information : .bypass),
                .init(id: "swap",
                      title: L("Bank 預熱／Crossfade／Rollback", "Bank Warmup / Crossfade / Rollback", language: lang),
                      symbol: "square.stack.3d.up",
                      state: L("全域 · \(swap.state.label)", "Global · \(swap.state.label)", language: lang),
                      value: L("內部 slot \(swap.activeSlot) · gen \(swap.generation)\n預熱 \(swap.warmupFramesRemaining) / 淡化 \(swap.crossfadeFramesRemaining) frames\nRollback \(swap.rollbackBankAvailable ? "可用" : "無")",
                               "Internal slot \(swap.activeSlot) · gen \(swap.generation)\nWarmup \(swap.warmupFramesRemaining) / Crossfade \(swap.crossfadeFramesRemaining) frames\nRollback \(swap.rollbackBankAvailable ? "Available" : "None")", language: lang),
                      explanation: L("新舊 bank 平行處理後交叉淡化，不是兩個 FIR 串接。內部 slot 0/1 會輪替，不能當作使用者 A/B 名稱。Rollback 保留前一版供回復。\n\(bankList)",
                                     "Old and new banks run in parallel during crossfades rather than cascading in series. Internal slots 0/1 rotate and do not correspond to user A/B labels. Rollback retains the prior bank for instant recovery.\n\(bankList)", language: lang),
                      tone: swap.state == .stable ? .information : (fir.installed ? .pending : .bypass)),
                .init(id: "firGuard",
                      title: L("FIR 保護／Auto Dry", "FIR Protection / Auto Dry", language: lang),
                      symbol: "shield",
                      state: L("全域 · 歷史累計", "Global · Historical Totals", language: lang),
                      value: L("Auto Dry \(fir.automaticDryFallbackCount) · 保護 \(fir.protectionFallbackCount)\n超界 \(fir.overloadSampleCount) · 非有限 \(fir.nonFiniteSampleCount)",
                               "Auto Dry \(fir.automaticDryFallbackCount) · Protection \(fir.protectionFallbackCount)\nOverload \(fir.overloadSampleCount) · Non-finite \(fir.nonFiniteSampleCount)", language: lang),
                      explanation: L("兩個 Bank 對受管理的整合聲道使用同一浮點邊界，其他聲道使用既有滿刻度界線。超出各自界線或遇到非有限值時仍可退到 Dry。計數是全域歷史值，實體輸出保護見最後一層。",
                                     "Both banks share the floating-point rail for integrated managed channels and full-scale limits for standard channels; exceeding bounds or hitting NaN/Inf falls back to Dry. Counters are global history; physical output protection is in the final stage.", language: lang),
                      tone: fir.automaticDryFallbackCount + fir.nonFiniteSampleCount > 0 ? .warning : .information)
            ]),
            .init(id: "loudness",
                  title: "Dynamic Loudness · ISO 226",
                  connection: L("DRC／Dry 輸出 → FIR 或 SOS 等響度補償 → Final gain；兩種後端為替代路徑",
                                "DRC/Dry output → FIR or SOS equal-loudness compensation → Final gain; both backends are alternate paths", language: lang),
                  blocks: [
                .init(id: "iso",
                      title: L("ISO 226 動態等響度", "ISO 226 Dynamic Loudness", language: lang),
                      symbol: "ear",
                      state: loudState.label,
                      value: L("\(loud.backendTitle) · 全域啟用 \(loud.enabledChannelCount) ch\n轉換剩餘 \(loud.transitionFramesRemaining) frames",
                               "\(loud.backendTitle) · \(loud.enabledChannelCount) ch active (global)\nTransition remaining: \(loud.transitionFramesRemaining) frames", language: lang),
                      explanation: L("依 Router Master 與響度基準重新計算補償。作用狀態同 Loudness 頁面；更新失敗時可能保留舊曲線。此處的 ch 數是全域診斷，不是所選輸出的 FIR tap 數。\n\(store.loudnessRuntimeStatus)",
                                     "Recomputes compensation from Router Master and reference phon. Active state matches the Loudness page; update errors may retain the prior curve. Channel count is global telemetry, not per-output tap count.\n\(store.loudnessRuntimeStatus)", language: lang),
                      tone: loudState.needsAttention ? .warning : (loudState == .active ? .active : .information)),
                block("backend", L("FIR／SOS 後端", "FIR / SOS Backend", language: lang), "cpu", store.loudnessRuntimeConfiguration.enabled,
                      L("設定 \(store.loudnessRuntimeConfiguration.backend.shortTitle)\n\(running ? "DSP \(loud.firTapCount) taps / \(loud.sosSectionCount) sections" : "DSP 未啟動")",
                        "Config \(store.loudnessRuntimeConfiguration.backend.shortTitle)\n\(running ? "DSP \(loud.firTapCount) taps / \(loud.sosSectionCount) sections" : "DSP stopped")", language: lang),
                      L("FIR 使用 Accelerate vDSP convolution，SOS 使用 Accelerate biquad。切換期間保留必要的舊／新路徑；不會把兩種後端連續套兩次。這裡沒有獨立每後端 CPU 量測，benchmark 請到 Loudness。",
                        "FIR uses Accelerate vDSP convolution; SOS uses Accelerate biquad. Backend transitions keep only the active crossfade pair and never cascade both backends. See Loudness for CPU benchmarks.", language: lang)),
                block("isoLF", L("LFE／SUB 曲線與預算", "LFE/SUB Curve & Budget", language: lang), "slider.horizontal.3", lf && store.loudnessRuntimeConfiguration.enabled,
                      lf ? L("\(store.loudnessRuntimeConfiguration.lfeMode.title)\n峰值預算 \(ledger.map { db($0.loudnessPeakBudgetDB) } ?? "無帳目")",
                             "\(store.loudnessRuntimeConfiguration.lfeMode.title)\nPeak budget \(ledger.map { db($0.loudnessPeakBudgetDB) } ?? "no ledger")", language: lang)
                         : L("此輸出使用一般聲道策略", "Uses standard full-range policy", language: lang),
                      L("低頻輸出可採 LFE 頻段 ISO 或獨立低頻補償。峰值預算是安全估算，不是另一個音量衰減或實際量到的增益；切換中採仍存活路徑的較大預算。",
                        "Low-frequency outputs use either band-limited LFE ISO or dedicated LF compensation. Peak budget is a design safety estimate—not an extra trim or measured boost—taking the max across active transition paths.", language: lang))
            ], observation: tap(L("Tap 3 · DRC FIR + Loudness 後／Final gain 前", "Tap 3 · Post-FIR+Loudness / Pre-Final Gain", language: lang), d?.postFIRPeakDecibels)),
            .init(id: "trim",
                  title: L("合成一次 Final output gain", "Combined Final Output Gain (Applied Once)", language: lang),
                  connection: L("校準 + 夜間 + SUB 保護 → 限制範圍 → 加 Master 再限制 → 加低頻配對與合格 Dolby → 一次平滑增益",
                                "Cal + Night + SUB Safety → clamp → + Master → clamp → + LF Alignment + eligible Dolby → single smooth gain", language: lang),
                  blocks: [
                block("master", L("Router Master／夜間", "Router Master / Night", language: lang), "slider.horizontal.3", o != nil,
                      L("Master \(ledger.map { db($0.masterDB) } ?? "無帳目")\n夜間 \(db(store.nightAttenuationDB))",
                        "Master \(ledger.map { db($0.masterDB) } ?? "no ledger")\nNight \(db(store.nightAttenuationDB))", language: lang),
                      L("Master 是此處的一個增益來源。介面的有效 Master 另反映 FIR pre-trim，但這裡不再重扣 FIR。下方卡片共同組成一次 final gain，不是多個串接處理。",
                        "Master contributes once here. Effective Master displayed in the UI includes FIR pre-trim, which is not subtracted again here. All cards in this stage compose a single final gain multiplier.", language: lang)),
                block("cal", L("聲道校準 Trim", "Channel Calibration Trim", language: lang), "speaker.wave.2", profile,
                      ledger.map { db($0.calibrationDB) } ?? L("無播放帳目", "No playback ledger", language: lang),
                      L("每輸出獨立的 Level trim（來自 500–2000 Hz 粉紅噪音配平或手動／離線估算確認寫入）；與前面的 Timing 共用 Profile 開關。FIR 設計 headroom 不寫入這個校準值。SPL 量測值不是 dBFS。",
                        "Per-output level trim (from 500–2,000 Hz pink-noise matching or confirmed manual/offline estimate); shares the Profile enable toggle with Timing. FIR headroom is never written here; SPL is not dBFS.", language: lang)),
                block("lowLevel", L("LFE／SUB 電平配對", "LFE/SUB Level Alignment", language: lang), "equal", ledger?.lowFrequencyAlignmentDB != nil,
                      ledger?.lowFrequencyAlignmentDB.map { db($0) } ?? L("未套用", "Not Applied", language: lang),
                      L("工作台支援 40–80 Hz 粉紅噪音配對或固定頻帶的中置／LFE 帶內校準。錄音合格、電平可套用及頻響一致分開判定；本量測旁路 Bass，交越合流與離線 Delay／極性建議另於 Bass After 處理並須重測驗證。中置測試增量在結果扣回，SUB 受本輪上限約束。套用後，基準衰減在原 −48 dB 限幅之後計入 Final。獨立 .1 的 Dolby 增益另計一次。DRC 使用 Final 餘裕，FIR 前段峰值保護另計。",
                        "Supports 40–80 Hz pink-noise pairing or fixed-band C/LFE in-band alignment. Capture quality, trim applicability, and response flatness are gated independently; this bypasses Bass Management (crossover summation and Delay/Polarity optimization are verified separately via Bass After). Center probe boost is subtracted back out and SUB respects the session ceiling. Applied alignment enters Final gain after the −48 dB clamp; discrete .1 Dolby gain adds once separately.", language: lang)),
                block("subSafety", L("LFE／SUB 額外衰減", "LFE/SUB Safety Attenuation", language: lang), "shield.lefthalf.filled", lf && store.lowFrequencySafetyEnabled,
                      ledger.map { db($0.subSafetyDB) } ?? L("無播放帳目", "No playback ledger", language: lang),
                      L("使用者可選的固定額外衰減；關閉保留設定，該層貢獻為 0 dB。此功能與下一層的 LFE 峰值 limiter／overload gate 不同。",
                        "Optional user-configured fixed attenuation; retains its value when toggled off (contributing 0 dB). Distinct from the downstream LFE peak limiter/overload gate.", language: lang)),
                block("dolby", "Dolby LFE +10", "plus.circle", store.dolbyLFEBoostActive,
                      sub && bass.requiresPlaybackStage
                          ? L("由 Bass LFE／比較支路執行一次\nFinal Dolby：+0.0 dB",
                              "Applied once in Bass LFE / comparison branch\nFinal Dolby: +0.0 dB", language: lang)
                          : L("所選輸出 Final Dolby：\(ledger.map { db($0.dolbyDB) } ?? "無帳目")",
                              "Selected output Final Dolby: \(ledger.map { db($0.dolbyDB) } ?? "no ledger")", language: lang),
                      L("一般獨立 LFE 在 final gain 加 +10；Bass 管理的 SUB 則只在合流前對 LFE 支路加一次。不是每個聲道都加 +10。\(store.dolbyLFEHeadroomMode.title)。\(store.dolbyLFEProtectionStatus)",
                        "Discrete standalone LFE adds +10 dB in Final gain; a Bass-managed SUB applies it once to the LFE branch before summing—never to all channels. \(store.dolbyLFEHeadroomMode.title). \(store.dolbyLFEProtectionStatus)", language: lang)),
                .init(id: "atomic",
                      title: L("Atomic snapshot／平滑增益", "Atomic Snapshot / Smooth Gain", language: lang),
                      symbol: "square.stack",
                      state: measured ? L("DSP 現值 → 目標", "DSP Current → Target", language: lang) : L("等待輸出診斷", "Awaiting Output Diagnostics", language: lang),
                      value: measured ? "\(db(d?.currentDecibels ?? 0)) → \(db(d?.targetDecibels ?? 0))\ngen \(d?.snapshotGeneration ?? 0)" : "—",
                      explanation: L("完整輸出增益快照原子提交，並平滑 ramp 到目標；不是先歸 unity 再改值。Final 目標已套用允許範圍 clamp，不能只把 UI 數字相加便當作實際增益。最後來源：\(runtime.outputTrimSubmissionCause)。",
                                     "Complete output gain snapshots commit atomically and ramp smoothly to target without resetting to unity. Final targets include floor/ceiling clamping, so summing raw UI numbers does not equal live gain. Last cause: \(runtime.outputTrimSubmissionCause).", language: lang),
                      tone: measured ? .information : .pending)
            ]),
            .init(id: "output",
                  title: L("峰值保護 → 硬體輸出／監測分支", "Peak Protection → Hardware Output & Monitoring", language: lang),
                  connection: L("Final gain → 輸出峰值保護 → 主裝置 AUHAL buffer／次裝置 ring → 實體輸出",
                                "Final gain → output peak protection → primary AUHAL buffer / secondary ring → physical outputs", language: lang),
                  blocks: [
                .init(id: "lfeProtect", title: finalProtectionTitle, symbol: "shield.checkered",
                      state: measured
                          ? (limitMode == 0 ? L("所選輸出未使用", "Inactive on Selected Output", language: lang)
                             : limitMode == 2 ? L("Limiter 模式", "Limiter Mode", language: lang)
                             : L("Overload gate 模式", "Overload Gate Mode", language: lang))
                          : L("未確認", "Unconfirmed", language: lang),
                      value: L("目前減量 \(measured ? (abs(Double(d?.lfeReductionDB ?? 0)) > 0.005 ? String(format: "−%.2f dB", abs(Double(d?.lfeReductionDB ?? 0))) : "0.00 dB") : "—")\n累計限制 \(d?.lfeLimitedSampleCount ?? 0) 個樣本／阻斷 \(d?.lfeGatedBlockCount ?? 0) 個區塊",
                               "Current reduction: \(measured ? (abs(Double(d?.lfeReductionDB ?? 0)) > 0.005 ? String(format: "−%.2f dB", abs(Double(d?.lfeReductionDB ?? 0))) : "0.00 dB") : "—")\nLimited \(d?.lfeLimitedSampleCount ?? 0) sample(s) / Gated \(d?.lfeGatedBlockCount ?? 0) block(s)", language: lang),
                      explanation: integratedBass
                          ? L("在校準與 Router Master 之後，過大的樣本會觸發所選輸出的 limiter。減量會在短時間內漸退。這裡檢查取樣峰值，實際交越平衡可用 Bass 合流複核。",
                              "After calibration and Router Master, excessive samples engage the output limiter and release smoothly. Checks sample peaks; verify acoustic crossover balance with Bass After.", language: lang)
                          : L("Limiter 模式在過大峰值時降低振幅。Strict gate 在非預期超界時阻斷該 LFE block。兩者都在 final gain 後作用。",
                              "Limiter mode attenuates excessive peaks; strict gate mutes an unexpected over-range LFE block. Both act after Final gain.", language: lang),
                      tone: (d?.lfeGatedBlockCount ?? 0) > 0 || (measured && (d?.lfeReductionDB ?? 0) > 0.01) ? .warning : .information),
                .init(id: "hardware",
                      title: L("AUHAL／裝置送出", "AUHAL / Hardware Output", language: lang),
                      symbol: "speaker.wave.2.fill",
                      state: running ? L("引擎回報 · 非聲學量測", "Engine Telemetry · Not Acoustic", language: lang) : L("未運作", "Stopped", language: lang),
                      value: L("全域 callbacks \(hardware?.callbackCount ?? 0)\n累計 deadline miss \(hardware?.deadlineMissCount ?? 0) / overload \(hardware?.processorOverloadCount ?? 0)",
                               "Global callbacks: \(hardware?.callbackCount ?? 0)\nDeadline misses: \(hardware?.deadlineMissCount ?? 0) / overloads: \(hardware?.processorOverloadCount ?? 0)", language: lang),
                      explanation: L("主裝置直接複製；次裝置經輸出 ring 讀取。這裡只能確認送到 client buffer 的數位訊號，不能觀測 DAC、擴大機、喇叭或實際聽音位置聲壓。",
                                     "Primary device copies directly; secondary devices read via output rings. Confirms digital samples delivered to the client buffer only—cannot observe DACs, amps, speakers, or acoustic SPL.", language: lang),
                      tone: (hardware?.deadlineMissCount ?? 0) > 0 || (hardware?.processorOverloadCount ?? 0) > 0 ? .warning : .information),
                .init(id: "monitor",
                      title: L("旁路觀測：捕捉／Shadow probe", "Sidechain Monitoring: Capture / Shadow Probe", language: lang),
                      symbol: "binoculars",
                      state: L("監測分支 · 不回送主鏈", "Observer Tap · Never Feeds Main Chain", language: lang),
                      value: L("設定 buffer \(store.configuration.bufferFrameSize) · 實際回呼 \(hardware.flatMap { $0.lastFrameCount > 0 ? String($0.lastFrameCount) : nil } ?? "—") frames\n\(store.incidentCaptureStatus)\n全域 shadow 耗時 \(hardware.map { String(format: "%.1f µs", Double($0.lastShadowStageNanoseconds) / 1000) } ?? "—")",
                               "Requested buffer \(store.configuration.bufferFrameSize) · Observed callback \(hardware.flatMap { $0.lastFrameCount > 0 ? String($0.lastFrameCount) : nil } ?? "—") frames\n\(store.incidentCaptureStatus)\nGlobal shadow time \(hardware.map { String(format: "%.1f µs", Double($0.lastShadowStageNanoseconds) / 1000) } ?? "—")", language: lang),
                      explanation: L("事件捕捉比較來源與輸出；Shadow Probe 使用主輸出實際回呼大小驗證 FIR 播放效能，結果不加入音訊。FIR partition 是卷積分段大小，在 Calibration 的 FIR Bank 詳情可查。這些是觀測分支，不是額外的音效。",
                                     "Incident capture compares source and output; Shadow Probe benchmarks FIR playback at the live callback size without injecting audio. FIR partition size is shown in Calibration → FIR Bank details. Observer taps only—not audio effects.", language: lang),
                      tone: .information)
            ], observation: tap(L("Tap 4 · Final gain／LFE 保護後", "Tap 4 · Post Final Gain / Limiter", language: lang), d?.postTrimPeakDecibels)
                + "  →  " + tap("Tap 5 · AUHAL buffer", d?.hardwareBufferPeakDecibels))
        ]
        let outputName = o.map(outputTitle) ?? L("尚無輸出", "No Output", language: lang)
        let coefficients: String = o.map { out in
            let inputs = configuredInputs
            let terms = inputs.prefix(6).map { input -> String in
                let offset = out * store.configuration.matrixInputCount + input
                let gain = store.configuration.matrixGains.indices.contains(offset)
                    ? store.configuration.matrixGains[offset] : 0
                return String(format: "IN %d × %+.4f", input + 1, gain)
            }.joined(separator: "\n+ ")
            return terms.isEmpty
                ? L("無直接來源（SUB 可另收低頻轉送）", "No direct inputs (SUB may still receive redirected bass)", language: lang)
                : terms + (inputs.count > 6 ? L("\n+ 其餘 \(inputs.count - 6) 條；來源見功能卡", "\n+ \(inputs.count - 6) more (see Routing card)", language: lang) : "")
        } ?? L("尚無輸出", "No Output", language: lang)
        let bassRoute = store.bassManagedSubOutputIndex.map { "OUT \($0 + 1) SUB" } ?? L("未指定 SUB", "No SUB assigned", language: lang)
        let mainFrequencies = bass.mains.prefix(12).map { item in
            let name = endpoints.firstIndex(of: item.endpoint).map { "OUT \($0 + 1)" } ?? L("未連線", "Offline", language: lang)
            return "\(name) \(String(format: "%.1f", item.crossoverHz)) Hz"
        }.joined(separator: " · ") + (bass.mains.count > 12 ? L(" · 其餘 \(bass.mains.count - 12) 個見 Bass 頁面", " · +\(bass.mains.count - 12) more on Bass page", language: lang) : "")
        let wet = min(1, max(0, fir.currentWetMix))
        let config = store.loudnessRuntimeConfiguration
        let effectiveMaster = store.effectiveRouterMasterDB
        let basePhon = min(config.referencePhon, max(20, config.referencePhon + effectiveMaster))
        let bassOffset = ledger?.bassPreTrimDB ?? 0
        let channelPhon = max(20, basePhon + bassOffset)
        let trimFormula = ledger.map { l in
            L(
                "(1) 靜態基底 = clamp(校準 \(db(l.calibrationDB)) + 夜間 \(db(l.nightDB)) + SUB 保護 \(db(l.subSafetyDB)), −48…0 dB)\n(2) 主音量合併 = clamp(靜態基底 + Master \(db(l.masterDB)), −48…0 dB)\n(3) Final = 主音量合併 + 低頻配對 \(db(l.lowFrequencyAlignmentDB ?? 0)) + 本輸出 Dolby \(db(l.dolbyDB))",
                "(1) Static base = clamp(Cal \(db(l.calibrationDB)) + Night \(db(l.nightDB)) + SUB Safety \(db(l.subSafetyDB)), −48…0 dB)\n(2) Master merge = clamp(Static base + Master \(db(l.masterDB)), −48…0 dB)\n(3) Final = Master merge + LF Align \(db(l.lowFrequencyAlignmentDB ?? 0)) + Output Dolby \(db(l.dolbyDB))",
                language: lang
            )
        } ?? L("Final = clamp(clamp(校準 + 夜間 + SUB 保護, −48…0 dB) + Master, −48…0 dB) + 低頻配對 + 合格 Dolby",
               "Final = clamp(clamp(Cal + Night + SUB Safety, −48…0 dB) + Master, −48…0 dB) + LF Align + Eligible Dolby", language: lang)
        let calculations: [String: SignalChainCalculation] = [
            "input": .init(paths: [
                .init(id: "capture",
                      input: L("各來源的樣本\n\(sourceNames.isEmpty ? "尚無來源" : sourceNames)",
                               "Per-source samples\n\(sourceNames.isEmpty ? "No sources" : sourceNames)", language: lang),
                      operation: L("先存入 ring buffer\n不同時鐘／取樣率由來源橋接與 ASRC 處理",
                                   "Buffer in ring\nBridge mismatched clocks / sample rates via ASRC", language: lang),
                      output: L("統一成 \(Int(store.configuration.sampleRate)) Hz 引擎樣本\n送入各自的 Matrix IN",
                                "Unified \(Int(store.configuration.sampleRate)) Hz engine samples\nFed to Matrix IN lanes", language: lang))
            ], formula: L("各來源獨立：Captured → 緩衝／轉換 → Engine；此處不把來源互相相加。",
                          "Per-source independent: Captured → Ring/ASRC → Engine; no sources are mixed here.", language: lang),
                result: sourceObservation,
                note: L("只有下一層 Matrix 才決定哪些來源混到一起。ASRC 不等於等響度，也不會替你調整 Router Master。",
                        "Mixing happens strictly in the Matrix stage below. ASRC is neither Loudness nor Router Master.", language: lang)),
            "matrix": .init(paths: [
                .init(id: "mix",
                      input: coefficients,
                      operation: L("每條輸入乘自己的交點係數 g\n再對同一輸出逐 sample 相加 Σ",
                                   "Multiply each input by its crosspoint coefficient g\nSum sample-by-sample Σ per output", language: lang),
                      output: L("\(outputName) 的 Raw Matrix\n\(tap("峰值", d?.rawMatrixPeakDecibels))",
                                "\(outputName) Raw Matrix\n\(tap("Peak", d?.rawMatrixPeakDecibels))", language: lang))
            ], formula: L("y[n] = x₁[n] × g₁ + x₂[n] × g₂ + …\n目前係數絕對值合計 Σ|g| = \(String(format: "%.4f", matrixSum))",
                          "y[n] = x₁[n] × g₁ + x₂[n] × g₂ + …\nAbsolute coefficient sum Σ|g| = \(String(format: "%.4f", matrixSum))", language: lang),
                result: store.configuration.safeSumEnabled
                    ? L("Safe Sum 已反映在上列係數；不另乘第二次正規化增益。", "Safe Sum is already baked into the coefficients above; no second normalization gain is applied.", language: lang)
                    : L("Safe Sum 關閉；使用上列設定係數。", "Safe Sum is off; using raw configured coefficients above.", language: lang),
                note: L("顯示的是控制目標係數，切換時 DSP 會平滑過渡。相加的是帶正負號的線性樣本，不是 dBFS 數字；Σ|g| 是上界資料，不是實際音量。",
                        "Shows target control coefficients (ramped smoothly in DSP). Summing operates on signed linear samples, not dBFS; Σ|g| is a worst-case bound, not actual loudness.", language: lang)),
            "bass": .init(paths: bass.enabled ? [
                .init(id: "high",
                      input: L("受管理的主聲道\n\(mainFrequencies.isEmpty ? "未選主聲道" : mainFrequencies)",
                               "Managed mains\n\(mainFrequencies.isEmpty ? "No mains selected" : mainFrequencies)", language: lang),
                      operation: integratedDesign
                          ? L("各自高通 HP", "Per-main High-Pass (HP)", language: lang)
                          : L("各自高通 HP × 該主聲道預留", "Per-main HP × Main Reserve", language: lang),
                      output: L("保留中高頻\n回到原主聲道 → Timing", "Mid/High band\nReturns to main → Timing", language: lang)),
                .init(id: "low",
                      input: L("同一批主聲道的分流", "Parallel split from same mains", language: lang),
                      operation: (integratedDesign
                                  ? L("各自低通 LP", "Per-main Low-Pass (LP)", language: lang)
                                  : L("各自低通 LP × 主聲道預留", "Per-main LP × Main Reserve", language: lang))
                          + L("\n× 轉送增益 \(db(bass.redirectedGainDB))\nLR2／LR2 時轉送極性翻轉",
                              "\n× Redirect gain \(db(bass.redirectedGainDB))\nPolarity inverted for LR2/LR2", language: lang),
                      output: L("低頻分支 Σ\n送入 SUB 合流點", "Low branch Σ\nFeeds SUB summing node", language: lang)),
                .init(id: "lfe",
                      input: L("獨立 LFE 內容", "Discrete LFE signal", language: lang),
                      operation: bass.routeLFE
                          ? L("低通 \(Int(bass.lfeCutoffHz)) Hz\n× LFE \(db(bass.lfeGainDB))\n× Dolby \(store.dolbyLFEBoostRequested ? "+10" : "+0") dB（設定）",
                              "LP \(Int(bass.lfeCutoffHz)) Hz\n× LFE \(db(bass.lfeGainDB))\n× Dolby \(store.dolbyLFEBoostRequested ? "+10" : "+0") dB (config)", language: lang)
                          : L("LFE 支路停用 → 0", "LFE branch muted → 0", language: lang),
                      output: L("LFE 分支\n送入同一 SUB 合流點", "LFE branch\nFeeds same SUB summing node", language: lang)),
                .init(id: "sum",
                      input: L("低頻分支 Σ + LFE 分支", "Redirected lows Σ + LFE branch", language: lang),
                      operation: integratedDesign
                          ? L("逐 sample 浮點相加", "Sample-by-sample float sum", language: lang)
                          : L("先逐 sample 相加\n再乘 SUB 合流預留一次", "Sum samples first\nMultiply by SUB sum reserve once", language: lang),
                      output: L("\(bassRoute)\n→ SUB 自己的 Timing／FIR", "\(bassRoute)\n→ SUB's own Timing / FIR", language: lang))
            ] : bass.comparisonLevelMatch ? [
                .init(id: "compareMain",
                      input: L("已選主聲道的 Raw Matrix", "Selected mains' Raw Matrix", language: lang),
                      operation: integratedDesign
                          ? L("保持全頻，不固定預扣", "Full-range pass-through (0 dB fixed reserve)", language: lang)
                          : L("保持全頻，只乘同一主聲道預留", "Full-range × matching main reserve", language: lang),
                      output: L("全頻 → 原主聲道 Timing", "Full-range → main Timing", language: lang)),
                .init(id: "compareSub",
                      input: L("SUB 的直接 Matrix row\n不加入任何主聲道低頻", "Direct SUB Matrix row\nNo redirected main bass", language: lang),
                      operation: (integratedDesign
                                  ? L("原始 SUB row", "Raw SUB row", language: lang)
                                  : L("SUB row × SUB 預留", "SUB row × SUB reserve", language: lang))
                          + (bass.routeLFE ? " × LFE gain × Dolby" : ""),
                      output: L("SUB 自己的 Timing／FIR", "SUB's own Timing / FIR", language: lang))
            ] : [.init(id: "bypass",
                       input: "Raw Matrix",
                       operation: L("Bass 關閉\n不分流、不合流", "Bass Off\nNo split or sum", language: lang),
                       output: L("原樣送往各輸出 Timing", "Unchanged → per-output Timing", language: lang))],
                formula: bass.enabled ? (integratedDesign
                    ? L("主聲道 = HP(x)\nSUB = Σ (LP(xᵢ) × 轉送增益 × 極性) + LP(LFE) × LFE 增益 × Dolby",
                        "Main = HP(x)\nSUB = Σ (LP(xᵢ) × RedirectGain × Polarity) + LP(LFE) × LFEGain × Dolby", language: lang)
                    : L("主聲道 = HP(x) × 主聲道預留\nSUB = [Σ (LP(xᵢ) × 主聲道預留ᵢ × 轉送增益 × 極性) + LP(LFE) × LFE 增益 × Dolby] × SUB 預留",
                        "Main = HP(x) × MainReserve\nSUB = [Σ (LP(xᵢ) × MainReserveᵢ × RedirectGain × Polarity) + LP(LFE) × LFEGain × Dolby] × SUBReserve", language: lang))
                    : bass.comparisonLevelMatch
                        ? (integratedDesign
                           ? L("主聲道 = x\nSUB = 原 row", "Main = x\nSUB = raw row", language: lang)
                           : L("主聲道 = x × 同一主聲道預留；未選聲道 = x\nSUB = 原 row × 同一 SUB 預留",
                               "Main = x × MainReserve; unselected = x\nSUB = raw row × SUBReserve", language: lang))
                            + (bass.routeLFE ? " × LFE gain × Dolby" : "")
                        : L("各輸出 = 原 Matrix row（Bass 無處理）", "Each output = raw Matrix row (Bass bypassed)", language: lang),
                result: integratedBass
                    ? L("所選 \(outputName) · 固定預扣 0 dB · Matrix＋Bass 峰值估算 \(bassPeakEstimate)",
                        "Selected \(outputName) · Fixed reserve 0 dB · Matrix+Bass peak bound \(bassPeakEstimate)", language: lang)
                    : L("所選 \(outputName) · Bass 預留 \(running ? ledger?.bassPreTrimDB.map(db) ?? "無帳目" : "等待播放")",
                        "Selected \(outputName) · Bass reserve \(running ? ledger?.bassPreTrimDB.map(db) ?? "no ledger" : "awaiting start")", language: lang),
                note: L("公式中的 × 都是線性增益；dB 先轉成 10^(dB/20)。主聲道低頻與 LFE 是不同支路，Dolby 不加到整個合流 SUB。分支峰值目前未單獨量測。",
                        "All × factors are linear gains (10^(dB/20)). Redirected main bass and LFE are separate branches—Dolby never boosts the entire summed SUB. Branch peaks are not individually tapped.", language: lang)),
            "timing": .init(paths: [
                .init(id: "timing",
                      input: L("Matrix／Bass 輸出", "Matrix / Bass Output", language: lang),
                      operation: profile
                          ? L("① Polarity × \(correction?.invertPolarity == true ? "−1" : "+1")\n② Delay \(String(format: "%.3f", correction?.delayMilliseconds ?? 0)) ms\n③ All-pass \(correction?.phaseEnabled == true ? "開" : "旁路")",
                              "① Polarity × \(correction?.invertPolarity == true ? "−1" : "+1")\n② Delay \(String(format: "%.3f", correction?.delayMilliseconds ?? 0)) ms\n③ All-pass \(correction?.phaseEnabled == true ? "On" : "Bypass")", language: lang)
                          : L("Profile 旁路\nPolarity 正常／Delay 0／All-pass 關", "Profile Bypassed\nNormal Polarity / 0 ms Delay / All-pass Off", language: lang),
                      output: L("Tap 2（保護前）\n\(timingBoundary)", "Tap 2 (Pre-Clip)\n\(timingBoundary)", language: lang))
            ], formula: L("Polarity 翻轉符號；Delay 平移時間；All-pass 改變頻率相關相位。\n同一頻率 f 的理論相位：φ = 極性角 − 360° × f × Delay秒 + All-pass相位(f)",
                          "Polarity flips sign; Delay shifts time; All-pass shifts phase vs frequency.\nPhase at frequency f: φ = polarityAngle − 360° × f × delaySec + allPassPhase(f)", language: lang),
                result: tap(L("Bass／Timing 後、保護前", "Post-Bass/Timing, Pre-Clip", language: lang), d?.correctedMatrixPeakDecibels),
                note: L("相位可在同一頻率相加；不同 tap 的峰值不能相加。分數 Delay 的插值也可能影響幅頻。保存設定不代表已經完成聲學對齊，硬限幅後也無法靠下游音量恢復波形。",
                        "Phases add at the same frequency; peaks from different taps do not. Fractional delay interpolation can slightly affect high-frequency magnitude. Saved values do not imply verified acoustic alignment, and downstream attenuation cannot undo upstream hard clipping.", language: lang)),
            "fir": .init(paths: fir.installed ? [
                .init(id: "wet",
                      input: L("同一份 Timing 後樣本", "Same Post-Timing Samples", language: lang),
                      operation: L("DRC FIR 卷積\n包含該 lane 的 pre-trim \(activeBank.map { db($0.preTrimDB) } ?? "未知")",
                                   "DRC FIR convolution\nIncludes lane pre-trim \(activeBank.map { db($0.preTrimDB) } ?? "unknown")", language: lang),
                      output: L("Wet 分支 × w", "Wet branch × w", language: lang)),
                .init(id: "dry",
                      input: L("同一份 Timing 後樣本", "Same Post-Timing Samples", language: lang),
                      operation: L("匹配 FIR 路徑延遲\nDry 比較電位 \(activeBank.map { db($0.dryReferenceDB) } ?? "未知")",
                                   "Match FIR path latency\nDry match trim \(activeBank.map { db($0.dryReferenceDB) } ?? "unknown")", language: lang),
                      output: L("Dry 分支 × (1 − w)", "Dry branch × (1 − w)", language: lang)),
                .init(id: "blend",
                      input: L("Wet 分支 + Dry 分支", "Wet branch + Dry branch", language: lang),
                      operation: L("依 Wet 比例混合\n換 Bank 時另做新／舊 Bank 交叉淡化",
                                   "Blend by Wet ratio\nBank swaps crossfade old/new banks in parallel", language: lang),
                      output: L("單一路徑 → Loudness", "Single path → Loudness", language: lang))
            ] : [.init(id: "noBank",
                       input: L("Timing 後樣本", "Post-Timing Samples", language: lang),
                       operation: L("無已安裝 Bank\n不套用 DRC FIR", "No Bank Installed\nDRC FIR Bypassed", language: lang),
                       output: L("Loudness 輸入", "Loudness Input", language: lang))],
                formula: L("每個 Bank：y = w × Wet + (1 − w) × Dry\n穩定條件下：w = \(String(format: "%.3f", wet))；Dry 權重 = \(String(format: "%.3f", 1 - wet))（全域回報）",
                           "Per bank: y = w × Wet + (1 − w) × Dry\nSteady state: w = \(String(format: "%.3f", wet)); Dry weight = \(String(format: "%.3f", 1 - wet)) (global telemetry)", language: lang),
                result: L("目前 \(swap.state.label)；pre-trim 與 Dry 電位屬於替代分支，不能相加再扣一次。",
                          "State: \(swap.state.label); wet pre-trim and Dry match trim belong to alternate paths and are never summed.", language: lang),
                note: L("上式說明混合，不重播目前音訊。交叉淡化中的各 Bank 可能有不同內部狀態；沒有 lane 帳目時不推測它有修正。內部 slot 不代表使用者 A/B。",
                        "Illustrates blending rather than replaying audio. Banks in crossfade may differ internally; lanes without a ledger are not assumed corrected. Internal slots do not represent user A/B identity.", language: lang)),
            "loudness": .init(paths: [
                .init(id: "design",
                      input: L("Master／FIR 電位參考\nISO 基準與聲道角色", "Master / FIR level ref\nISO phon & channel role", language: lang),
                      operation: L("求相對等響度差\n→ 依補償上限／headroom 限制\n→ 設計 FIR 或 SOS",
                                   "Compute ISO equal-loudness delta\n→ Cap by boost / headroom budget\n→ Synthesize FIR or SOS", language: lang),
                      output: L("控制路徑：提交新濾波器\n不在此把 Master 再乘一次", "Control path: commits new filter\nDoes not re-apply Master gain here", language: lang)),
                .init(id: "audio",
                      input: L("上一層的音訊樣本", "Audio from FIR/Dry stage", language: lang),
                      operation: L("使用已接受的 FIR 或 SOS\n切換時平滑過渡；停用時旁路",
                                   "Apply active FIR or SOS filter\nSmooth transitions; bypassed when off", language: lang),
                      output: L("Tap 3：FIR + Loudness 後\n\(loudState.label)", "Tap 3: Post-FIR + Loudness\n\(loudState.label)", language: lang))
            ], formula: L("補償方向：較低聆聽電位相對參考電位的 ISO 曲線差，依參考頻率正規化。\n一般聲道與 LFE／SUB 分別使用對應策略；FIR 與 SOS 不串接相加。",
                          "Compensation equals the ISO contour delta between listening level and reference phon, normalized at the reference frequency.\nFull-range and LFE/SUB use separate policies; FIR and SOS never cascade.", language: lang),
                result: ledger == nil
                    ? L("沒有有效播放帳目；不推測所選聲道的設計目標。", "No active playback ledger; channel design target is not guessed.", language: lang)
                    : L("目前設定推導：基準 \(String(format: "%.1f", config.referencePhon)) phon + 有效 Master \(db(effectiveMaster))\n→ 限制為 20…基準 = \(String(format: "%.1f", basePhon)) phon\n→ 加 Bass 偏移 \(db(bassOffset))，至少 20 = \(String(format: "%.1f", channelPhon)) phon\n峰值預算 \(ledger.map { db($0.loudnessPeakBudgetDB) } ?? "無帳目")",
                        "Derived from config: Ref \(String(format: "%.1f", config.referencePhon)) phon + Eff. Master \(db(effectiveMaster))\n→ clamped [20, ref] = \(String(format: "%.1f", basePhon)) phon\n→ + Bass offset \(db(bassOffset)), min 20 = \(String(format: "%.1f", channelPhon)) phon\nPeak budget \(ledger.map { db($0.loudnessPeakBudgetDB) } ?? "no ledger")", language: lang),
                note: integratedBass
                    ? L("各路的可用 boost 從 Final 衰減扣除 Matrix＋Bass 峰值估算。此路估算 \(bassPeakEstimate)，只供設計；實際峰值保護在 Final 之後。",
                        "Available boost subtracts the Matrix+Bass peak bound from Final attenuation. This lane's bound (\(bassPeakEstimate)) is for design only; actual peak protection acts after Final gain.", language: lang)
                    : L("以上為目前設定推導的設計電位。有效 Master 已反映 FIR 電位。曲線受補償上限、角色與 headroom 限制。",
                        "Design level derived from current settings; effective Master already reflects FIR pre-trim. Curves are constrained by max boost, channel role, and headroom.", language: lang)),
            "trim": .init(paths: [
                .init(id: "gain",
                      input: L("FIR + Loudness 音訊\n本層增益因子：Master、Cal、Night、SUB、低頻配對、Dolby",
                               "FIR + Loudness audio\nFactors: Master, Cal, Night, SUB, LF Align, Dolby", language: lang),
                      operation: L("dB 因子按下方順序合成\n限制範圍 → 原子提交\n轉線性倍率後平滑套用一次",
                                   "Combine dB terms in order below\nClamp → atomic commit\nConvert to linear gain & ramp once", language: lang),
                      output: ledger.map {
                          L("Final 目標 \(db($0.finalOutputTrimDB))\n線性倍率 × \(String(format: "%.6g", pow(10, $0.finalOutputTrimDB / 20)))",
                            "Final target \(db($0.finalOutputTrimDB))\nLinear gain × \(String(format: "%.6g", pow(10, $0.finalOutputTrimDB / 20)))", language: lang)
                      } ?? L("尚無播放增益帳目", "No playback gain ledger", language: lang))
            ], formula: trimFormula,
                result: measured
                    ? L("DSP 現值 \(db(d?.currentDecibels ?? 0)) → 目標 \(db(d?.targetDecibels ?? 0))",
                        "DSP current \(db(d?.currentDecibels ?? 0)) → target \(db(d?.targetDecibels ?? 0))", language: lang)
                    : L("等待 DSP 回報；設定推導不等於目前已輸出。", "Awaiting DSP telemetry; derived target does not imply active output.", language: lang),
                note: L("clamp 表示把數值限制在該範圍。Master 使用帳目中受上限約束的值。FIR pre-trim、Dry 比較電位與 Bass 預留已在前面執行，不列入這次加總；合流 SUB 的 Dolby 也已在 LFE 支路處理。",
                        "clamp restricts values to the stated range. Master uses the ceiling-clamped ledger value. FIR pre-trim, Dry match trim, and Bass reserves ran upstream and are excluded here; summed-SUB Dolby ran on the LFE branch.", language: lang)),
            "output": .init(paths: [
                .init(id: "protect",
                      input: L("套過 Final gain 的樣本", "Samples after Final gain", language: lang),
                      operation: limitMode == 2
                          ? L("\(integratedBass ? "整合預留" : "LFE") limiter：超界時乘 ≤1 的保護包絡",
                              "\(integratedBass ? "Integrated" : "LFE") limiter: applies ≤1 envelope on over-range", language: lang)
                          : limitMode == 1
                              ? L("LFE gate：異常超界／非有限值時整個 block 歸零", "LFE gate: mutes block on unexpected over-range / non-finite", language: lang)
                              : L("此輸出未確認啟用峰值保護", "Peak protection inactive / unconfirmed on this output", language: lang),
                      output: L("Tap 4：保護後的樣本", "Tap 4: Post-protection samples", language: lang)),
                .init(id: "copy",
                      input: L("同一份保護後樣本", "Same post-protection samples", language: lang),
                      operation: L("主裝置直接複製\n次裝置經輸出 ring 交接", "Primary copies directly\nSecondary hands off via output ring", language: lang),
                      output: L("Tap 5：AUHAL client buffer\n→ DAC／喇叭（不在數位量測範圍）",
                                "Tap 5: AUHAL client buffer\n→ DAC / speaker (beyond digital telemetry)", language: lang))
            ], formula: L("Limiter：y[n] = x[n] × envelope[n]（0…1）\nGate：正常 block 保留；觸發時 block = 0。\n正常輸出複製不再加一次 Master 或 FIR 增益。",
                          "Limiter: y[n] = x[n] × envelope[n] (0…1)\nGate: normal blocks pass; triggered block = 0.\nOutput copy never adds Master or FIR gain again.", language: lang),
                result: tap(L("Final gain／保護後", "Post Final Gain / Limiter", language: lang), d?.postTrimPeakDecibels)
                    + " → " + tap(L("硬體 buffer", "Hardware Buffer", language: lang), d?.hardwareBufferPeakDecibels),
                note: L("事件捕捉與 Shadow probe 讀取分支資料，不把結果回加音訊。各 tap 是獨立視窗極值，數字不同不直接代表新增增益。",
                        "Incident capture and Shadow Probe read sidechain copies without altering audio. Tap peaks come from independent windows and differences do not imply extra gain.", language: lang))
        ]
        for index in result.indices { result[index].calculation = calculations[result[index].id] }
        return result
    }

    private func db(_ value: Double) -> String {
        value.isFinite ? String(format: "%+.2f dB", value) : "−∞ dB"
    }
    private func peak(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value == -.infinity { return "−∞ dBFS" }
        return value.isFinite ? String(format: "%.1f dBFS", value) : L("非有限值", "Non-Finite", language: appLanguage)
    }
}
