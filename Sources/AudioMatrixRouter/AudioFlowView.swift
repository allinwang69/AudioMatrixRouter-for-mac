import AudioMatrixCore
import AppKit
import SwiftUI

struct AudioFlowView: View {
    @AppStorage("audioFlowTextScale") private var savedTextScale = 1.0
    @ObservedObject var store: RouterStore
    @ObservedObject private var runtimeUI: RouterRuntimeUIStore
    @Environment(\.appLanguage) private var appLanguage

    init(store: RouterStore) {
        self.store = store
        runtimeUI = store.runtimeUI
    }

    private var flowScale: CGFloat {
        savedTextScale.isFinite ? CGFloat(min(1.25, max(1, savedTextScale))) : 1
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                HStack {
                    Text(L("閱讀字級", "Reading Text Size", language: appLanguage)).flowFont(16, weight: .semibold)
                    Picker(L("閱讀字級", "Reading Text Size", language: appLanguage), selection: $savedTextScale) {
                        Text(L("標準 · 16", "Standard · 16", language: appLanguage)).tag(1.0)
                        Text(L("大 · 18", "Large · 18", language: appLanguage)).tag(1.125)
                        Text(L("特大 · 20", "Extra Large · 20", language: appLanguage)).tag(1.25)
                    }.pickerStyle(.segmented).frame(maxWidth: 420)
                    Spacer()
                }
                .help(L("只調整 Audio Flow 閱讀字級並記住選擇，不改變聲音。說明文字至少 14 pt，所有處理卡與圖解會跟著放大。",
                        "Adjusts Audio Flow reading text size only and remembers your choice without affecting audio. Explanations stay at least 14 pt and all cards scale together.",
                        language: appLanguage))
                RealtimeSignalChainView(store: store)
                safetyControls
                gainOwnership
                DisclosureGroup(L("逐聲道 Headroom 帳目", "Per-Channel Headroom Ledger", language: appLanguage)) {
                    ForEach(store.routedOutputIndices, id: \.self) { output in
                        GainLedgerPanel(router: store, output: output, useAudioFlowTypography: true)
                    }
                }
                noiseIncidentCapture
                inputSourceTable
                outputTable
                eventLog
            }
            .padding(20)
        }
        .environment(\.audioFlowScale, flowScale)
        .font(.system(size: 16 * flowScale))
        .navigationTitle("Audio Flow / Blocks")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Audio Flow / Blocks")
                    .flowFont(24, weight: .bold)
                Text(L("沿實際 DSP 順序查看每個功能、分支與量測點；選取輸出可追蹤它的增益與補償。",
                       "Inspect each DSP stage, branch, and telemetry tap in execution order; choose an output to track its gain and compensation.",
                       language: appLanguage))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("複製 Debug Snapshot", "Copy Debug Snapshot", language: appLanguage)) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(debugSnapshot, forType: .string)
            }
            Label(store.state.label, systemImage: store.state.isRunning ? "waveform" : "stop.circle")
                .foregroundStyle(store.state.isRunning ? .green : .secondary)
        }
    }

    private var noiseIncidentCapture: some View {
        GroupBox(L("隨機雜音事件捕捉", "Glitch / Noise Incident Capture", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("持續保留最近 10 秒：左聲道是選定來源經 ring／ASRC 後、進 Matrix 前；右聲道優先取自 final trim 寫入 primary AUHAL client buffer 後（非 primary endpoint 才退回 post-trim）。保存時會一併產生同名分析檔。",
                       "Continuously buffers the latest 10 seconds: Left records the selected source post ring/ASRC (pre-Matrix); Right prefers post-final-trim written into the primary AUHAL client buffer (falling back to post-trim for non-primary endpoints). Saving also writes a matching analysis report.",
                       language: appLanguage))
                    .flowFont(16)
                    .foregroundStyle(.secondary)
                Text(L("判讀採保守三層：固定增益＝數位路徑未新增雜訊；透明單一路徑的非預期差異＝Router 路徑需查；多輸入、delay／phase、FIR、loudness 或錄製中設定改變＝證據不足，不會誤報程式錯誤。",
                       "Uses conservative three-tier verdict: constant gain = clean digital path; unexpected divergence on a transparent single path = investigate Router path; multi-input, delay/phase, FIR, loudness, or mid-capture setting changes = inconclusive (avoids false bug reports).",
                       language: appLanguage))
                    .flowFont(14)
                    .foregroundStyle(.secondary)
                HStack {
                    Button(L("開始捕捉", "Arm Capture", language: appLanguage)) { store.armLowFrequencyNoiseCapture() }
                        .disabled(!store.state.isRunning || store.calibrationAudioActive)
                    Button(L("聽到雜音：標記並保存", "Heard Glitch: Mark & Save", language: appLanguage)) { store.markAudioFlowIncident() }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(!store.state.isRunning)
                    if let url = store.latestIncidentCaptureURL {
                        Button(L("在 Finder 顯示", "Reveal in Finder", language: appLanguage)) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                    Spacer()
                }
                Text(store.incidentCaptureStatus)
                    .flowFont(14, monospaced: true)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text(L("請在播放前先開始捕捉；聽到雜音時不要碰 BlackHole 音量，直接標記，才能保留問題狀態。",
                       "Arm capture before playback; if you hear a glitch, mark immediately without touching BlackHole volume so the problem state is preserved.",
                       language: appLanguage))
                    .flowFont(14)
                    .foregroundStyle(.orange)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private var safetyControls: some View {
        GroupBox(L("即時安全衰減", "Live Safety Attenuation", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 14) {
                AudioFlowMasterRow(store: store)
                if let source = nonUnityBlackHoleSource {
                    Label(
                        String(
                            format: L("%@ 目前仍由系統音量控制（%.1f%%）。先把 Router Master 降到安全值，再將 BlackHole 設為 100%%；Router 不會自動改寫裝置音量。",
                                      "%@ is still attenuated by system volume (%.1f%%). Lower Router Master to a safe level first, then set BlackHole to 100%%; the Router never alters device volume automatically.",
                                      language: appLanguage),
                            source.name,
                            source.volume * 100
                        ),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .flowFont(17, weight: .bold)
                    .foregroundStyle(store.masterAttenuationDB < 0 ? .orange : .red)
                }
                Divider()
                attenuationRow(
                    title: L("夜間全域", "Global Night Trim", language: appLanguage),
                    explanation: L("永遠套用到所有輸出；不改寫校準量測值。",
                                   "Always applies to all outputs without altering calibration trims.", language: appLanguage),
                    value: store.nightAttenuationDB,
                    range: -36...0,
                    setter: store.setNightAttenuationDB
                )
                Divider()
                Toggle(L("啟用 LFE / SUB 額外保護", "Enable LFE / SUB Safety Attenuation", language: appLanguage), isOn: Binding(
                    get: { store.lowFrequencySafetyEnabled },
                    set: { store.setLowFrequencySafetyEnabled($0) }
                ))
                .toggleStyle(.switch)
                attenuationRow(
                    title: L("LFE / SUB 額外保護（設定值）", "LFE / SUB Safety Trim (Configured)", language: appLanguage),
                    explanation: store.lowFrequencySafetyEnabled
                        ? L("只套用到角色為 LFE 或 SUB 的輸出；目前作用中。",
                            "Applies only to LFE or SUB outputs; currently active.", language: appLanguage)
                        : L("只套用到角色為 LFE 或 SUB 的輸出；目前停用，設定值會保留。",
                            "Applies only to LFE or SUB outputs; currently disabled (value retained).", language: appLanguage),
                    value: store.lowFrequencySafetyAttenuationDB,
                    range: -48...0,
                    setter: store.setLowFrequencySafetyAttenuationDB
                )
                if !lowFrequencyMatrixSumRisks.isEmpty {
                    let sep = L("、", ", ", language: appLanguage)
                    Label(
                        L("LFE／SUB 有多條同時啟用的 Matrix 路徑：\(lowFrequencyMatrixSumRisks.joined(separator: sep))。來源一旦同時送訊號可能突增；請先隔離成單一來源測試。",
                          "Multiple active Matrix routes feed LFE/SUB: \(lowFrequencyMatrixSumRisks.joined(separator: sep)). Simultaneous inputs can spike output; isolate to one source first.",
                          language: appLanguage),
                        systemImage: "exclamationmark.octagon.fill"
                    )
                    .flowFont(17, weight: .bold)
                    .foregroundStyle(.red)
                }
                if store.lowFrequencySafetyEnabled && store.lowFrequencySafetyAttenuationDB > -6 {
                    Label(
                        L("LFE / SUB 保護目前只剩很小的額外衰減；0 dB 不會降低突發低頻輸出。",
                          "LFE / SUB safety attenuation is very small; 0 dB provides no extra protection against sudden bass transients.",
                          language: appLanguage),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .flowFont(17, weight: .bold)
                    .foregroundStyle(.red)
                }
                HStack {
                    Button(L("SUB 緊急衰減到 -48 dB", "Emergency SUB Mute (−48 dB)", language: appLanguage), role: .destructive) {
                        store.emergencyAttenuateLowFrequency()
                    }
                    Text(store.playbackCalibrationEnabled
                         ? L("校準與安全層已併入完整 atomic output snapshot。",
                             "Calibration and safety layers are merged into the atomic output snapshot.", language: appLanguage)
                         : (store.lowFrequencySafetyEnabled
                            ? L("Playback calibration 已旁路；Master／夜間／SUB 安全層仍保持作用。",
                                "Playback calibration bypassed; Master, Night, and SUB safety remain active.", language: appLanguage)
                            : L("Playback calibration 已旁路；Master／夜間作用中，SUB 額外保護目前停用。",
                                "Playback calibration bypassed; Master and Night active, SUB safety disabled.", language: appLanguage)))
                        .foregroundStyle(.green)
                }
                .flowFont(16)
            }
            .padding(.vertical, 4)
        }
    }

    private func attenuationRow(
        title: String,
        explanation: String,
        value: Double,
        range: ClosedRange<Double>,
        setter: @escaping (Double) -> Void,
        commit: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).flowFont(18, weight: .semibold)
                Text(explanation).flowFont(14).foregroundStyle(.secondary)
            }
            .frame(width: 250 * flowScale, alignment: .leading)
            Slider(
                value: Binding(get: { value }, set: setter),
                in: range,
                step: 1,
                onEditingChanged: { editing in
                    if !editing { commit?() }
                }
            )
            Text(String(format: "%+.0f dB", value))
                .monospacedDigit()
                .frame(width: 126 * flowScale, alignment: .trailing)
        }
    }

    private var nonUnityBlackHoleSource: (name: String, volume: Float)? {
        runtimeUI.deviceControlDiagnostics.lazy.compactMap { device in
            guard device.selectedAsInput,
                  device.name.localizedCaseInsensitiveContains("BlackHole"),
                  let volume = device.virtualMainOutputVolume ?? device.mainOutputVolume,
                  volume < 0.999 else { return nil }
            return (device.name, volume)
        }.first
    }

    /// P1 ownership evidence is intentionally display-only. Each number is
    /// labelled by the layer that owns it so a level relationship cannot be
    /// mistaken for a hidden content-following normalizer.
    private var gainOwnership: some View {
        GroupBox(L("Gain ownership / 增益所有權", "Gain Ownership", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 8) {
                ownershipLine(
                    title: "BlackHole / source",
                    value: sourceLevelDescription,
                    detail: L("來源裝置音量由 macOS／來源 App 所有；Router 不會自動改寫。",
                              "Owned by macOS and source apps; Router never modifies source device volume.", language: appLanguage),
                    color: nonUnityBlackHoleSource == nil ? .green : .orange
                )
                ownershipLine(
                    title: "Router Master",
                    value: String(format: "%+.1f dB", store.masterAttenuationDB),
                    detail: L("使用者主音量；套用到所有 physical outputs。",
                              "User master volume; applies to all physical outputs.", language: appLanguage),
                    color: .blue
                )
                ownershipLine(
                    title: "Output trim contract",
                    value: outputTrimContractValue,
                    detail: L("最後提交：\(runtimeUI.outputTrimSubmissionCause)。只核對 realtime target；20 ms 防爆音 ramp 中的 current gain 不會被誤判。",
                              "Last commit: \(runtimeUI.outputTrimSubmissionCause). Verifies realtime target only; 20 ms click-free ramps are not flagged.", language: appLanguage),
                    color: outputTrimContractColor
                )
                ownershipLine(
                    title: "FIR pre-trim",
                    value: String(format: "%+.1f dB", store.firHeadroomAttenuationDB),
                    detail: store.firHeadroomAttenuationDB < -0.01
                        ? L("由目前 FIR headroom 固定衰減；不是內容追蹤音量。",
                            "Fixed attenuation from current FIR headroom; not content-dependent leveling.", language: appLanguage)
                        : L("目前沒有作用中的 FIR headroom 衰減。",
                            "No active FIR headroom attenuation.", language: appLanguage),
                    color: .purple
                )
                ownershipLine(
                    title: "Dolby LFE alignment",
                    value: store.dolbyLFEBoostActive
                        ? String(format: L("開 · LFE +%.1f dB · %@（Master 上限 %+.1f dB）",
                                           "On · LFE +%.1f dB · %@ (Master cap %+.1f dB)", language: appLanguage),
                                 DolbyLFEGainPolicy.alignmentDB, store.dolbyLFEHeadroomMode.title, store.masterUpperLimitDB)
                        : L("關 · 0.0 dB", "Off · 0.0 dB", language: appLanguage),
                    detail: L("格式對齊層；只對合格的專屬 LFE routing 生效，不再於背後追加全域 common reserve。",
                              "Format alignment layer; applies strictly to eligible discrete LFE routing without hidden global reserves.", language: appLanguage),
                    color: store.dolbyLFEBoostActive ? .orange : .secondary
                )
                ownershipLine(
                    title: "LFE / SUB safety",
                    value: store.lowFrequencySafetyEnabled
                        ? String(format: "%+.1f dB", store.effectiveLowFrequencySafetyAttenuationDB)
                        : L("停用 · 0.0 dB", "Disabled · 0.0 dB", language: appLanguage),
                    detail: L("額外保護層目前可停用；不會默默提高低頻觸發電平。",
                              "Optional extra safety layer; toggling it never silently raises low-frequency drive.", language: appLanguage),
                    color: store.lowFrequencySafetyEnabled ? .orange : .secondary
                )
                ownershipLine(
                    title: "SPL / calibration",
                    value: store.playbackCalibrationEnabled
                        ? L("每輸出獨立校準", "Per-Output Calibration", language: appLanguage)
                        : L("旁路", "Bypassed", language: appLanguage),
                    detail: L("量測／校準資料不等於 Router Master；實際 trim 會在輸出表逐聲道顯示。",
                              "Calibration data is independent of Router Master; active trims appear per output below.", language: appLanguage),
                    color: store.playbackCalibrationEnabled ? .green : .secondary
                )
            }
            .padding(.vertical, 4)
        }
    }

    private func ownershipLine(
        title: String,
        value: String,
        detail: String,
        color: Color
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .flowFont(16, weight: .semibold)
                .frame(width: 170 * flowScale, alignment: .leading)
            Text(value)
                .flowFont(16, weight: .semibold).monospacedDigit()
                .foregroundStyle(color)
                .frame(minWidth: 230 * flowScale, alignment: .leading)
            Text(detail)
                .flowFont(14)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var sourceLevelDescription: String {
        let sources = runtimeUI.deviceControlDiagnostics.filter {
            $0.selectedAsInput && $0.name.localizedCaseInsensitiveContains("BlackHole")
        }
        guard !sources.isEmpty else { return L("未偵測到 BlackHole input", "No BlackHole input detected", language: appLanguage) }
        return sources.map { device in
            guard let volume = device.virtualMainOutputVolume ?? device.mainOutputVolume else {
                return L("裝置音量 n/a", "Device vol n/a", language: appLanguage)
            }
            return String(format: "%.1f%%", volume * 100)
        }.joined(separator: " / ")
    }

    private var outputTrimContractValue: String {
        let audit = runtimeUI.outputTrimContractAudit
        switch audit.state {
        case .inactive:
            return store.calibrationAudioActive ? L("PAUSED · 校準 graph", "PAUSED · Calibration Graph", language: appLanguage) : "INACTIVE"
        case .waiting:
            return L("WAIT · 等待 realtime diagnostics", "WAIT · Awaiting realtime diagnostics", language: appLanguage)
        case .passed:
            return String(
                format: "PASS · %d/%d ch · gen %llu · max Δ %.3f dB",
                audit.observedOutputCount,
                audit.expectedOutputCount,
                audit.snapshotGeneration,
                audit.maximumAbsoluteErrorDecibels
            )
        case .failed:
            let sep = L("、", ", ", language: appLanguage)
            let outputs = audit.mismatches.prefix(4)
                .map { "OUT \($0.outputIndex + 1)" }
                .joined(separator: sep)
            let suffix = outputs.isEmpty ? "" : " · \(outputs)"
            return String(
                format: "FAIL · %@ · max Δ %.3f dB%@",
                outputTrimContractIssueTitle(audit.issue),
                audit.maximumAbsoluteErrorDecibels,
                suffix
            )
        }
    }

    private var outputTrimContractColor: Color {
        switch runtimeUI.outputTrimContractAudit.state {
        case .passed: return .green
        case .failed: return .red
        case .waiting: return .orange
        case .inactive: return .secondary
        }
    }

    private func outputTrimContractIssueTitle(_ issue: OutputTrimContractIssue) -> String {
        switch issue {
        case .none: return L("無", "None", language: appLanguage)
        case .diagnosticsUnavailable: return L("尚無 DSP 診斷", "No DSP diagnostics", language: appLanguage)
        case .channelCountMismatch: return L("聲道數不一致", "Channel count mismatch", language: appLanguage)
        case .invalidExpectedTarget: return L("預期 target 無效", "Invalid expected target", language: appLanguage)
        case .invalidRuntimeTarget: return L("DSP target 無效", "Invalid DSP target", language: appLanguage)
        case .inconsistentGeneration: return L("snapshot generation 不一致", "Snapshot generation mismatch", language: appLanguage)
        case .targetMismatch: return L("target 不一致", "Target mismatch", language: appLanguage)
        }
    }

    private var lowFrequencyMatrixSumRisks: [String] {
        store.routedOutputIndices.compactMap { output in
            guard store.playbackCorrection(forOutput: output)?.role.isLowFrequency == true else {
                return nil
            }
            let count = store.matrixActiveInputCount(forOutput: output)
            let sum = store.matrixAbsoluteGainSum(forOutput: output)
            guard count > 1 || sum > 1.001 else { return nil }
            let worstCase = 20 * log10(max(sum, 0.000_001))
            let sources = store.matrixActiveInputLabels(forOutput: output)
                .joined(separator: " + ")
            return String(
                format: "OUT %d · %@ · Σ|gain| %.2f (%+.1f dB)",
                output + 1,
                sources,
                sum,
                worstCase
            )
        }
    }

    private var outputTable: some View {
        GroupBox(L("有 routing 的輸出", "Routed Outputs", language: appLanguage)) {
            ScrollView(.horizontal) {
              VStack(spacing: 0) {
                HStack {
                    Text(L("Held peak 自 \(store.audioFlowPeakResetDate.formatted(date: .omitted, time: .standard)) 起保留最大值。",
                           "Held peaks retain maximum since \(store.audioFlowPeakResetDate.formatted(date: .omitted, time: .standard)).",
                           language: appLanguage))
                        .flowFont(14).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("重設 Held Peaks", "Reset Held Peaks", language: appLanguage)) { store.resetAudioFlowHeldPeaks() }
                }
                .padding(.bottom, 6)
                outputHeader
                Divider()
                if store.routedOutputIndices.isEmpty {
                    Text(L("目前沒有 Matrix routing。", "No active Matrix routing.", language: appLanguage))
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    ForEach(store.routedOutputIndices, id: \.self) { output in
                        outputRow(output)
                        if output != store.routedOutputIndices.last { Divider() }
                    }
                }
              }
              .frame(minWidth: 2_000 * flowScale)
            }
        }
    }

    private var inputSourceTable: some View {
        GroupBox(L("Input source／device state", "Input Source / Device State", language: appLanguage)) {
          ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Captured 是裝置送進 App 前的 callback buffer；Engine 是 ring／ASRC 後交給 Matrix 的訊號。",
                       "Captured is the incoming device callback buffer; Engine is the signal delivered to Matrix after ring/ASRC.",
                       language: appLanguage))
                    .flowFont(14)
                    .foregroundStyle(.secondary)
                ForEach(runtimeUI.inputDiagnostics) { input in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(input.name).fontWeight(.semibold)
                            Text(String(format: "%.0f → %.0f Hz", input.sourceSampleRate, input.engineSampleRate))
                                .flowFont(14).foregroundStyle(.secondary)
                        }
                        .frame(width: 220 * flowScale, alignment: .leading)
                        metric("Captured", peakText(input.capturedPeakDecibels))
                        metric("Engine", peakText(input.enginePeakDecibels))
                        metric("Captured held", peakText(input.capturedHeldPeakDecibels))
                        metric("Engine held", peakText(input.engineHeldPeakDecibels))
                        metric("Ring", "\(input.availableFrameCount)/\(input.ringCapacityFrameCount)")
                        let violations = input.capturedOverRangeCount + input.capturedNonFiniteCount
                            + input.engineOverRangeCount + input.engineNonFiniteCount
                            + input.droppedFrameCount + input.underrunCount
                        Label(
                            violations == 0
                                ? L("正常", "OK", language: appLanguage)
                                : L("輸入異常 \(violations)", "Input Fault \(violations)", language: appLanguage),
                            systemImage: violations == 0 ? "checkmark.circle.fill" : "exclamationmark.octagon.fill"
                        )
                        .foregroundStyle(violations == 0 ? .green : .red)
                        .frame(width: 155 * flowScale, alignment: .trailing)
                    }
                    .flowFont(16)
                }
                Divider()
                ForEach(runtimeUI.deviceControlDiagnostics) { device in
                    HStack(spacing: 12) {
                        Text(device.name).fontWeight(.semibold)
                            .frame(width: 220 * flowScale, alignment: .leading)
                        Text(deviceRole(device)).frame(width: 120 * flowScale, alignment: .leading)
                        Text(device.isDefaultOutput ? "Default output" : L("非 Default", "Non-Default", language: appLanguage))
                            .frame(width: 100 * flowScale, alignment: .leading)
                        Text("virtual vol \(scalarText(device.virtualMainOutputVolume))")
                            .monospacedDigit().frame(width: 155 * flowScale, alignment: .leading)
                        Text("main vol \(scalarText(device.mainOutputVolume))")
                            .monospacedDigit().frame(width: 120 * flowScale, alignment: .leading)
                        Text("mute \(optionalBoolText(device.mainOutputMuted))")
                            .frame(width: 80 * flowScale, alignment: .leading)
                        Text("rate \(rateText(device.nominalSampleRate)) / actual \(rateText(device.actualSampleRate))")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    .flowFont(14)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
          }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(title).flowFont(14).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
        .frame(width: 145 * flowScale, alignment: .trailing)
    }

    private func deviceRole(_ value: AudioDeviceControlRuntimeDiagnostics) -> String {
        if value.selectedAsInput && value.selectedAsOutput { return "Input + Output" }
        return value.selectedAsInput ? "Input" : "Output"
    }

    private func scalarText(_ value: Float?) -> String {
        value.map { String(format: "%.4f", $0) } ?? "n/a"
    }

    private func optionalBoolText(_ value: Bool?) -> String {
        value.map { $0 ? "on" : "off" } ?? "n/a"
    }

    private func rateText(_ value: Double?) -> String {
        value.map { String(format: "%.0f", $0) } ?? "n/a"
    }

    private var outputHeader: some View {
        HStack(spacing: 8) {
            Text("Output / role").frame(maxWidth: .infinity, alignment: .leading)
            Text("Raw Matrix").frame(width: 118 * flowScale, alignment: .trailing)
            Text("Timing/Phase").frame(width: 122 * flowScale, alignment: .trailing)
            Text("FIR / Loudness").frame(width: 118 * flowScale, alignment: .trailing)
                .help(L("此 tap 位於 DRC FIR 與 Dynamic Loudness 之後、final output gain 之前；不是 FIR 單獨的輸出。",
                        "This tap sits after DRC FIR and Dynamic Loudness, before Final output gain—it is not standalone FIR output.",
                        language: appLanguage))
            Text("Σ|Matrix gain|").frame(width: 140 * flowScale, alignment: .trailing)
            Text("Cal").frame(width: 84 * flowScale, alignment: .trailing)
            Text("Master").frame(width: 84 * flowScale, alignment: .trailing)
            Text("Night").frame(width: 84 * flowScale, alignment: .trailing)
            Text("SUB safe").frame(width: 90 * flowScale, alignment: .trailing)
            Text("DSP now → target").frame(width: 195 * flowScale, alignment: .trailing)
            Text("Post peak").frame(width: 118 * flowScale, alignment: .trailing)
            Text("AUHAL buffer").frame(width: 126 * flowScale, alignment: .trailing)
            Text("Held peak").frame(width: 118 * flowScale, alignment: .trailing)
            Text("Block status").frame(width: 140 * flowScale, alignment: .trailing)
        }
        .flowFont(14, weight: .semibold)
        .foregroundStyle(.secondary)
        .padding(.vertical, 7)
    }

    private func outputRow(_ output: Int) -> some View {
        let correction = store.playbackCorrection(forOutput: output)
        let diagnostic = runtimeUI.outputTrimDiagnostics.indices.contains(output)
            ? runtimeUI.outputTrimDiagnostics[output]
            : nil
        let isLow = correction?.role.isLowFrequency == true
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("OUT \(output + 1) · \(correction?.role.shortLabel ?? L("未指定", "Unassigned", language: appLanguage))")
                    .fontWeight(isLow ? .bold : .regular)
                    .foregroundStyle(isLow ? .orange : .primary)
                Text(store.outputLabels.indices.contains(output) ? store.outputLabels[output] : L("未綁定", "Unbound", language: appLanguage))
                    .flowFont(14).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(peakText(diagnostic?.rawMatrixPeakDecibels))
                .monospacedDigit().frame(width: 118 * flowScale, alignment: .trailing)
            Text(peakText(diagnostic?.correctedMatrixPeakDecibels))
                .monospacedDigit().frame(width: 122 * flowScale, alignment: .trailing)
            Text(peakText(diagnostic?.postFIRPeakDecibels))
                .monospacedDigit().frame(width: 118 * flowScale, alignment: .trailing)
            Text(matrixGainRiskText(output))
                .monospacedDigit()
                .foregroundStyle(store.matrixAbsoluteGainSum(forOutput: output) > 1.001 ? .orange : .secondary)
                .frame(width: 140 * flowScale, alignment: .trailing)
            valueDB(
                store.playbackCalibrationEnabled
                    ? correction.map { Double($0.levelTrimDB) }
                    : 0
            ).frame(width: 84 * flowScale, alignment: .trailing)
            valueDB(store.masterAttenuationDB).frame(width: 84 * flowScale, alignment: .trailing)
            valueDB(store.nightAttenuationDB).frame(width: 84 * flowScale, alignment: .trailing)
            valueDB(isLow ? store.effectiveLowFrequencySafetyAttenuationDB : 0)
                .frame(width: 90 * flowScale, alignment: .trailing)
            Text(trimTransition(diagnostic))
                .monospacedDigit().frame(width: 195 * flowScale, alignment: .trailing)
            Text(peakText(diagnostic?.postTrimPeakDecibels))
                .monospacedDigit()
                .foregroundStyle((diagnostic?.postTrimPeakDecibels ?? -.infinity) > -3 ? .red : .primary)
                .frame(width: 118 * flowScale, alignment: .trailing)
            Text(peakText(diagnostic?.hardwareBufferPeakDecibels))
                .monospacedDigit()
                .foregroundStyle((diagnostic?.hardwareBufferPeakDecibels ?? -.infinity) > -3 ? .red : .primary)
                .frame(width: 126 * flowScale, alignment: .trailing)
            Text(peakText(diagnostic?.postTrimHeldPeakDecibels))
                .monospacedDigit()
                .foregroundStyle((diagnostic?.postTrimHeldPeakDecibels ?? -.infinity) > -3 ? .red : .primary)
                .frame(width: 118 * flowScale, alignment: .trailing)
            Label(blockStatus(diagnostic), systemImage: blockStatusIcon(diagnostic))
                .labelStyle(.titleAndIcon)
                .foregroundStyle(blockStatusColor(diagnostic))
                .frame(width: 140 * flowScale, alignment: .trailing)
        }
        .flowFont(16)
        .padding(.vertical, 7)
        .background(isLow ? Color.orange.opacity(0.06) : Color.clear)
    }

    private func valueDB(_ value: Double?) -> Text {
        Text(value.map { String(format: "%+.1f", $0) } ?? "—").monospacedDigit()
    }

    private func valueDB(linear: Double) -> Text {
        Text(peakText(linear > 0 ? 20 * log10(linear) : -.infinity)).monospacedDigit()
    }

    private func trimTransition(_ value: OutputLevelTrimRuntimeDiagnostics?) -> String {
        guard let value else { return "—" }
        return String(format: "%+.1f → %+.1f", value.currentDecibels, value.targetDecibels)
    }

    private func peakText(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "−∞ dBFS" }
        return String(format: "%.1f dBFS", value)
    }

    private var eventLog: some View {
        GroupBox(L("事件記錄（最近 100 筆）", "Event Log (Latest 100)", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 6) {
                if store.audioFlowEvents.isEmpty {
                    Text(L("尚無控制層事件。", "No control-plane events yet.", language: appLanguage)).foregroundStyle(.secondary)
                }
                ForEach(store.audioFlowEvents.prefix(20)) { event in
                    HStack(alignment: .firstTextBaseline) {
                        Text(event.date, style: .time).monospacedDigit().foregroundStyle(.secondary)
                        Image(systemName: eventIcon(event.severity))
                            .foregroundStyle(eventColor(event.severity))
                        Text(event.message).textSelection(.enabled)
                    }
                    .flowFont(14)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }


    private func eventIcon(_ severity: AudioFlowEvent.Severity) -> String {
        switch severity {
        case .info: return "info.circle"
        case .warning: return "exclamationmark.triangle"
        case .safety: return "shield.lefthalf.filled"
        }
    }

    private func eventColor(_ severity: AudioFlowEvent.Severity) -> Color {
        switch severity {
        case .info: return .blue
        case .warning: return .orange
        case .safety: return .red
        }
    }

    private var debugSnapshot: String {
        let outputLines = store.routedOutputIndices.map { output in
            let correction = store.playbackCorrection(forOutput: output)
            let diagnostic = runtimeUI.outputTrimDiagnostics.indices.contains(output)
                ? runtimeUI.outputTrimDiagnostics[output]
                : nil
            return [
                "OUT\(output + 1)",
                "role=\(correction?.role.shortLabel ?? "unassigned")",
                String(format: "calStored=%+.1f", Double(correction?.levelTrimDB ?? 0)),
                String(
                    format: "calApplied=%+.1f",
                    store.playbackCalibrationEnabled ? Double(correction?.levelTrimDB ?? 0) : 0
                ),
                String(format: "effective=%+.1f", store.effectiveOutputTrimDB(forOutput: output) ?? 0),
                "gainLedger=\(store.gainLedger(forOutput: output)?.summary ?? "unavailable")",
                "rawMatrix=\(peakText(diagnostic?.rawMatrixPeakDecibels))",
                "timingPhase=\(peakText(diagnostic?.correctedMatrixPeakDecibels))",
                "postFIR=\(peakText(diagnostic?.postFIRPeakDecibels))",
                "matrixInputs=\(store.matrixActiveInputCount(forOutput: output))",
                "matrixInputLabels=\(store.matrixActiveInputLabels(forOutput: output).joined(separator: "|"))",
                String(format: "matrixAbsGainSum=%.3f", store.matrixAbsoluteGainSum(forOutput: output)),
                "currentTrim=\(gainText(diagnostic?.currentDecibels))",
                "targetTrim=\(gainText(diagnostic?.targetDecibels))",
                "post=\(peakText(diagnostic?.postTrimPeakDecibels))",
                "auhal=\(peakText(diagnostic?.hardwareBufferPeakDecibels))",
                "held=\(peakText(diagnostic?.postTrimHeldPeakDecibels))",
                "auhalHeld=\(peakText(diagnostic?.hardwareBufferHeldPeakDecibels))",
                "violations=matrix:\(diagnostic?.matrixOverRangeCount ?? 0),timing:\(diagnostic?.timingOverRangeCount ?? 0),firBypass:\(diagnostic?.firBypassMismatchCount ?? 0),trim:\(diagnostic?.trimViolationCount ?? 0),hardwareCopy:\(diagnostic?.hardwareCopyMismatchCount ?? 0),hardwareOver:\(diagnostic?.hardwareOverRangeCount ?? 0),hardwareNonFinite:\(diagnostic?.hardwareNonFiniteCount ?? 0),outputUnderrun:\(diagnostic?.outputUnderrunCount ?? 0),outputDropFrames:\(diagnostic?.outputDroppedFrameCount ?? 0)",
                "generation=\(diagnostic?.snapshotGeneration ?? 0)"
            ].joined(separator: " ")
        }
        let fir = runtimeUI.playbackFIRDiagnostics
        let hotSwap = runtimeUI.playbackFIRHotSwapDiagnostics
        let hotSwapBankB = String(format: "%.4f", hotSwap.bankBMix)
        let hardware = runtimeUI.outputDiagnostics
        let inputLines = runtimeUI.inputDiagnostics.map {
            "input \($0.name) rate=\($0.sourceSampleRate)->\($0.engineSampleRate) captured=\(peakText($0.capturedPeakDecibels)) engine=\(peakText($0.enginePeakDecibels)) capturedHeld=\(peakText($0.capturedHeldPeakDecibels)) engineHeld=\(peakText($0.engineHeldPeakDecibels)) callbacks=\($0.callbackCount) nonSilent=\($0.nonSilentCallbackCount) drop=\($0.droppedFrameCount) underrun=\($0.underrunCount) available=\($0.availableFrameCount)/\($0.ringCapacityFrameCount) renderStatus=\($0.lastRenderStatus) converterStatus=\($0.lastConverterStatus) violations=capturedOver:\($0.capturedOverRangeCount),capturedNonFinite:\($0.capturedNonFiniteCount),engineOver:\($0.engineOverRangeCount),engineNonFinite:\($0.engineNonFiniteCount)"
        }
        let deviceLines = runtimeUI.deviceControlDiagnostics.map {
            "device \($0.name) uid=\($0.uid) role=\(deviceRole($0)) defaultOutput=\($0.isDefaultOutput) nominalRate=\(rateText($0.nominalSampleRate)) actualRate=\(rateText($0.actualSampleRate)) virtualMainVolume=\(scalarText($0.virtualMainOutputVolume)) mainVolume=\(scalarText($0.mainOutputVolume)) muted=\(optionalBoolText($0.mainOutputMuted))"
        }
        let eventLines = store.audioFlowEvents.prefix(20).map {
            "event \($0.date.formatted(date: .omitted, time: .standard)) \($0.message)"
        }
        let masterTrim = store.masterTrimRuntimeDiagnostics
        let trimContract = runtimeUI.outputTrimContractAudit
        let trimContractMismatches = trimContract.mismatches.prefix(8).map {
            String(
                format: "OUT%d:%+.3f/%+.3f(Δ%.3f)",
                $0.outputIndex + 1,
                $0.expectedDecibels,
                $0.observedDecibels,
                $0.absoluteErrorDecibels
            )
        }.joined(separator: ",")
        let bundleVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "unknown"
        let bundleBuild = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion"
        ) as? String ?? "unknown"
        return ([
            "Audio Matrix Router \(bundleVersion) build\(bundleBuild) debug snapshot",
            "state=\(store.state.label)",
            "incident=\(store.incidentCaptureStatus) file=\(store.latestIncidentCaptureURL?.path ?? "none")",
            String(
                format: "master=%+.1f effectiveMaster=%+.1f firHeadroom=%+.1f night=%+.1f lfeSafety=%+.1f(%@)",
                store.masterAttenuationDB,
                store.effectiveRouterMasterDB,
                store.firHeadroomAttenuationDB,
                store.nightAttenuationDB,
                store.effectiveLowFrequencySafetyAttenuationDB,
                store.lowFrequencySafetyEnabled ? "on" : "off"
            ),
            "masterTrim requests=\(masterTrim.changedRequestCount) flushes=\(masterTrim.flushCount) submissions=\(masterTrim.snapshotSubmissionCount) unchanged=\(masterTrim.unchangedSnapshotCount) published=\(masterTrim.publishedNotificationCount) suppressed=\(masterTrim.suppressedNotificationCount) pending=\(masterTrim.isPending) editing=\(masterTrim.isEditing) lastFlush=\(String(format: "%.2f", masterTrim.lastFlushLatencyMilliseconds))ms maxFlush=\(String(format: "%.2f", masterTrim.maximumFlushLatencyMilliseconds))ms work=\(String(format: "%.2f", masterTrim.lastFlushWorkMilliseconds))ms maxWork=\(String(format: "%.2f", masterTrim.maximumFlushWorkMilliseconds))ms uiSuppressed=meter:\(masterTrim.suppressedMeterRefreshCount),status:\(masterTrim.suppressedStatusRefreshCount)",
            "dolbyLFE active=\(store.dolbyLFEBoostActive) policy=\(store.dolbyLFEHeadroomMode.rawValue) masterUpper=\(store.masterUpperLimitDB) commonReserve=0 status=\(store.dolbyLFEProtectionStatus)",
            "outputPeakProtection " + runtimeUI.outputTrimDiagnostics.enumerated().filter { $0.element.lfeProtectionMode != 0 || $0.element.lfeLimitedSampleCount > 0 || $0.element.lfeGatedBlockCount > 0 }.map {
                "OUT\($0.offset + 1):integratedBass=\($0.element.integratedBassHeadroom),mode=\($0.element.lfeProtectionMode),limited=\($0.element.lfeLimitedSampleCount),gated=\($0.element.lfeGatedBlockCount),reduction=\($0.element.lfeReductionDB)dB"
            }.joined(separator: " "),
            "outputTrimContract state=\(trimContract.state.rawValue) issue=\(trimContract.issue.rawValue) cause=\(runtimeUI.outputTrimSubmissionCause) expected=\(trimContract.expectedOutputCount) observed=\(trimContract.observedOutputCount) generation=\(trimContract.snapshotGeneration) tolerance=\(String(format: "%.3f", trimContract.toleranceDecibels))dB maxError=\(String(format: "%.3f", trimContract.maximumAbsoluteErrorDecibels))dB mismatches=\(trimContractMismatches.isEmpty ? "none" : trimContractMismatches)",
            "fir installed=\(fir.installed) wet=\(fir.currentWetMix)->\(fir.targetWetMix) fallback=\(fir.automaticDryFallbackCount) protectionFallback=\(fir.protectionFallbackCount) overload=\(fir.overloadSampleCount) interSampleOverload=\(fir.estimatedInterSampleOverloadCount) nonFinite=\(fir.nonFiniteSampleCount)",
            "matrixHeadroomProtection generation=\(store.controller.matrixHeadroomProtectionGeneration) detail=\(store.controller.matrixHeadroomProtectionMessage ?? "none")",
            "firHotSwap state=\(hotSwap.state.rawValue) activeSlot=\(hotSwap.activeSlot) candidate=\(hotSwap.candidateInstalled) rollback=\(hotSwap.rollbackBankAvailable) warm=\(hotSwap.warmupFramesRemaining) fade=\(hotSwap.crossfadeFramesRemaining) bankB=\(hotSwapBankB) generation=\(hotSwap.generation) completed=\(hotSwap.completedSwapCount) canceled=\(hotSwap.canceledSwapCount) failed=\(hotSwap.failedSwapCount)",
            "hardware requestedBuffer=\(store.configuration.bufferFrameSize) observedFrames=\(hardware?.lastFrameCount ?? 0) callbacks=\(hardware?.callbackCount ?? 0) deadlineMiss=\(hardware?.deadlineMissCount ?? 0) overload=\(hardware?.processorOverloadCount ?? 0)"
        ] + deviceLines + inputLines + outputLines + eventLines).joined(separator: "\n")
    }

    private func gainText(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "−∞ dB" }
        return String(format: "%+.1f dB", value)
    }

    private func blockStatus(_ value: OutputLevelTrimRuntimeDiagnostics?) -> String {
        guard let value else { return L("無資料", "No Data", language: appLanguage) }
        if value.lfeGatedBlockCount > 0 {
            return value.integratedBassHeadroom
                ? L("輸出保護阻斷", "Output Gate", language: appLanguage)
                : L("LFE 保護阻斷", "LFE Gate", language: appLanguage)
        }
        if value.lfeProtectionMode == 2 && value.lfeReductionDB > 0.01 {
            return value.integratedBassHeadroom
                ? L("輸出限制介入", "Output Limiting", language: appLanguage)
                : L("LFE 限制介入", "LFE Limiting", language: appLanguage)
        }
        if !value.integratedBassHeadroom && value.matrixOverRangeCount > 0 { return "Matrix clip" }
        if value.timingOverRangeCount > 0 {
            return value.integratedBassHeadroom
                ? L("浮點邊界異常", "Float Bound", language: appLanguage)
                : "Timing clip"
        }
        if value.firBypassMismatchCount > 0 { return "FIR mismatch" }
        if value.trimViolationCount > 0 { return "Trim gain" }
        if value.hardwareCopyMismatchCount > 0 { return "AUHAL mismatch" }
        if value.hardwareOverRangeCount > 0 { return "AUHAL clip" }
        if value.hardwareNonFiniteCount > 0 { return "AUHAL NaN" }
        if value.outputUnderrunCount > 0 { return "Output underrun" }
        if value.outputDroppedFrameCount > 0 { return "Output overflow" }
        return L("正常", "OK", language: appLanguage)
    }

    private func blockStatusIcon(_ value: OutputLevelTrimRuntimeDiagnostics?) -> String {
        guard let value else { return "minus.circle" }
        if value.hasBlockViolation || value.lfeGatedBlockCount > 0 { return "exclamationmark.octagon.fill" }
        if value.lfeProtectionMode == 2 && value.lfeReductionDB > 0.01 { return "exclamationmark.triangle.fill" }
        return "checkmark.circle.fill"
    }

    private func blockStatusColor(_ value: OutputLevelTrimRuntimeDiagnostics?) -> Color {
        guard let value else { return .secondary }
        if value.hasBlockViolation || value.lfeGatedBlockCount > 0 { return .red }
        if value.lfeProtectionMode == 2 && value.lfeReductionDB > 0.01 { return .orange }
        return .green
    }

    private func matrixGainRiskText(_ output: Int) -> String {
        let sum = store.matrixAbsoluteGainSum(forOutput: output)
        let worstCaseDB = sum > 0 ? 20 * log10(sum) : -.infinity
        return worstCaseDB.isFinite
            ? String(format: "%.2f (%+.1f dB)", sum, worstCaseDB)
            : "0.00"
    }
}

/// Keeps the Audio Flow page's high-frequency control local.  The rest of
/// the diagnostics page can remain quiet while a Master drag is in progress.
private struct AudioFlowMasterRow: View {
    @Environment(\.audioFlowScale) private var flowScale
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var store: RouterStore
    @ObservedObject private var masterControl: RouterMasterControlState
    @State private var previewDB: Double
    @State private var isEditing = false

    init(store: RouterStore) {
        self.store = store
        _masterControl = ObservedObject(wrappedValue: store.masterControl)
        _previewDB = State(initialValue: store.masterAttenuationDB)
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Router Master").flowFont(18, weight: .semibold)
                Text(L("永遠套用到所有輸出；建議 BlackHole 固定 100%，日常音量改用這裡。",
                       "Always applies to all outputs; keep BlackHole at 100% and use this for daily volume.",
                       language: appLanguage))
                    .flowFont(14)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 250 * flowScale, alignment: .leading)
            Slider(
                value: Binding(
                    get: { min(store.masterUpperLimitDB, max(-48, previewDB)) },
                    set: { value in
                        store.setMasterAttenuationDB(value)
                        previewDB = store.masterAttenuationDB
                    }
                ),
                in: -48...store.masterUpperLimitDB,
                step: 1,
                onEditingChanged: { editing in
                    if editing {
                        previewDB = store.masterAttenuationDB
                        isEditing = true
                        store.beginMasterControlEditing()
                    } else {
                        isEditing = false
                        store.endMasterControlEditing()
                        previewDB = store.masterAttenuationDB
                    }
                }
            )
            .disabled(store.calibrationAudioActive)
            Text(String(format: "%+.0f dB", min(store.masterUpperLimitDB, max(-48, previewDB))))
                .monospacedDigit()
                .frame(width: 126 * flowScale, alignment: .trailing)
        }
        .onReceive(masterControl.objectWillChange) { _ in
            guard !isEditing else { return }
            previewDB = store.masterAttenuationDB
        }
    }
}
