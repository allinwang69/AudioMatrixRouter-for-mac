import AudioMatrixCore
import SwiftUI

struct BassManagementView: View {
    @ObservedObject var router: RouterStore
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @Environment(\.appLanguage) private var appLanguage
    @State private var selectedMainSessionID: MeasurementSessionID?
    @State private var selectedSubSessionID: MeasurementSessionID?
    @State private var verificationReport: BassManagementVerificationReport?
    @State private var playbackDraft = BassManagementPlaybackSettings()
    @State private var loadedPlayback = false
    @AppStorage("bassManagementEnabled") private var enabled = false
    @AppStorage("bassManagementCrossoverHz") private var crossoverFrequencyHz = 80.0
    @AppStorage("bassManagementMainOrder") private var mainOrderRaw = BassManagementCrossoverOrder.linkwitzRiley4.rawValue
    @AppStorage("bassManagementSubOrder") private var subOrderRaw = BassManagementCrossoverOrder.linkwitzRiley4.rawValue
    @AppStorage("bassManagementRedirectMainBass") private var redirectMainBass = false
    @AppStorage("bassManagementRouteLFE") private var routeLFE = true
    @AppStorage("bassManagementSubGainDB") private var subGainDB = 0.0
    @AppStorage("bassManagementLFEGainDB") private var lfeGainDB = 0.0
    @AppStorage("bassManagementSubDelayMS") private var subDelayMilliseconds = 0.0
    @AppStorage("bassManagementSubPolarityInverted") private var subPolarityInverted = false

    private var configuration: BassManagementConfiguration {
        .init(
            enabled: enabled,
            crossoverFrequencyHz: crossoverFrequencyHz,
            mainHighPassOrder: BassManagementCrossoverOrder(rawValue: mainOrderRaw)
                ?? .linkwitzRiley4,
            subLowPassOrder: BassManagementCrossoverOrder(rawValue: subOrderRaw)
                ?? .linkwitzRiley4,
            redirectMainBassToSubwoofer: redirectMainBass,
            routeLFEToPhysicalSubwoofer: routeLFE,
            subGainDB: subGainDB,
            lfeGainDB: lfeGainDB,
            subDelayMilliseconds: subDelayMilliseconds,
            subPolarityInverted: subPolarityInverted
        ).normalized
    }

    private var response: [BassManagementResponsePoint] {
        BassManagementDesigner.response(configuration: configuration)
    }

    private var lowFrequencyOutputs: [String] {
        router.loudnessOutputRoles.enumerated().compactMap { index, role in
            guard role.isLowFrequency else { return nil }
            return "OUT \(index + 1) · \(role.shortLabel)"
        }
    }

    private var analyzedSessions: [MeasurementProvenance] {
        calibration.workspace.measurementSessions
            .filter { session in
                guard let report = calibration.rawESSReanalysisReports[session.id] else {
                    return false
                }
                return report.spatialMagnitudeResponse.count >= 2
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private var mainMeasurementSessions: [MeasurementProvenance] {
        analyzedSessions.filter { session in
            guard let role = speaker(for: session)?.role else { return false }
            return role != .unassigned && !role.isLowFrequency
        }
    }

    private var subMeasurementSessions: [MeasurementProvenance] {
        analyzedSessions.filter { session in
            guard let role = speaker(for: session)?.role else { return false }
            return role == .subwoofer
        }
    }

    private var selectedMainSession: MeasurementProvenance? {
        guard let selectedMainSessionID else { return nil }
        return analyzedSessions.first { $0.id == selectedMainSessionID }
    }

    private var selectedSubSession: MeasurementProvenance? {
        guard let selectedSubSessionID else { return nil }
        return analyzedSessions.first { $0.id == selectedSubSessionID }
    }

    private var selectedAdmissionReasons: [String] {
        guard let main = selectedMainSession, let sub = selectedSubSession else { return [] }
        let mainReport = calibration.rawESSReanalysisReports[main.id]
        let subReport = calibration.rawESSReanalysisReports[sub.id]
        let positionKind = calibration.workspace.measurementPositions.first {
            $0.id == main.measurementPositionID
        }?.kind
        return BassManagementAdmission.rejectionReasons(
            main: main,
            sub: sub,
            mainRole: speaker(for: main)?.role ?? .unassigned,
            subRole: speaker(for: sub)?.role ?? .unassigned,
            positionKind: positionKind,
            mainRawPassed: mainReport?.passed == true,
            subRawPassed: subReport?.passed == true,
            mainTimingPhaseEligible: mainReport?.timingPhaseEligible == true,
            subTimingPhaseEligible: subReport?.timingPhaseEligible == true
        )
    }

    private func speaker(for session: MeasurementProvenance) -> PhysicalSpeaker? {
        calibration.workspace.physicalSpeakers.first { $0.id == session.physicalSpeakerID }
    }

    private func sessionLabel(_ session: MeasurementProvenance) -> String {
        let speakerName = speaker(for: session)?.name ?? session.physicalSpeakerID.rawValue
        let role = speaker(for: session)?.role?.shortLabel ?? "?"
        let status = calibration.rawESSReanalysisReports[session.id]?.passed == true
            ? "raw PASS"
            : "raw"
        return "\(role) · \(speakerName) · \(status) · \(session.createdAt.formatted(date: .abbreviated, time: .shortened))"
    }

    private func selectDefaultSessions() {
        if selectedMainSessionID == nil
            || !mainMeasurementSessions.contains(where: { $0.id == selectedMainSessionID }) {
            selectedMainSessionID = mainMeasurementSessions.first?.id
        }
        if selectedSubSessionID == nil
            || !subMeasurementSessions.contains(where: { $0.id == selectedSubSessionID }) {
            selectedSubSessionID = subMeasurementSessions.first?.id
        }
    }

    private func runSummedResponseVerification() {
        guard let mainSession = selectedMainSession,
              let subSession = selectedSubSession,
              let mainReport = calibration.rawESSReanalysisReports[mainSession.id],
              let subReport = calibration.rawESSReanalysisReports[subSession.id] else {
            verificationReport = .unavailable(
                crossoverFrequencyHz: configuration.crossoverFrequencyHz,
                summary: L("尚未選定有效的主聲道與 SUB session。",
                           "No valid main channel and SUB sessions selected.",
                           language: appLanguage),
                warning: L("請先從兩個選單各選一份已完成 raw ESS reanalysis 的 session。",
                           "Select one completed raw ESS reanalysis session from each menu first.",
                           language: appLanguage)
            )
            return
        }
        let rejectionReasons = selectedAdmissionReasons
        guard rejectionReasons.isEmpty else {
            verificationReport = .unavailable(
                crossoverFrequencyHz: configuration.crossoverFrequencyHz,
                summary: L("量測資料未通過主聲道／physical SUB 相位比較准入。",
                           "Measurement data failed admission for main / physical SUB phase comparison.",
                           language: appLanguage),
                warning: rejectionReasons.joined(separator: " ")
            )
            return
        }
        verificationReport = BassManagementVerifier.analyze(
            configuration: configuration,
            mainResponse: mainReport.spatialMagnitudeResponse,
            subResponse: subReport.spatialMagnitudeResponse
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                playbackPanel
                GroupBox(L("交越聲學驗證（量測工作台）",
                           "Crossover Acoustic Verification (Measurement Workbench)",
                           language: appLanguage)) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("直接使用已套用的分頻點與目前 FIR／輸出校正；每組量主聲道高通、轉送 SUB、實際合流各兩次。結果同組保存，可逐聲道、逐項補量。",
                               "Uses the applied crossovers and current FIR / output corrections; measures main high-pass, redirected SUB, and summed acoustic output twice each per group. Results are saved together and can be retaken per channel or component.",
                               language: appLanguage))
                        Button(L("前往 Bass 合流量測（此按鈕不發聲）",
                                 "Open Bass Summed Measurement (silent)",
                                 language: appLanguage)) {
                            calibration.openMeasurementWorkbench(.bassAfter)
                        }.buttonStyle(.borderedProminent)
                            .disabled(calibration.isAnyCalibrationActive || !router.bassManagementSettings.enabled)
                        if playbackDraft != router.bassManagementSettings {
                            Text(L("上方還有未套用編輯；量測只驗證已套用設定，不會自動套用草稿。",
                                   "Unapplied edits above; measurement verifies only applied settings and will not auto-apply drafts.",
                                   language: appLanguage)).foregroundStyle(.orange)
                        }
                        Text(L("先在工作台確認條件，再按開始。只查看或切換頁面不會發聲；不會自動加大測試音。",
                               "Review conditions in the Workbench before starting. Viewing or switching tabs produces no sound and never raises test level automatically.",
                               language: appLanguage))
                            .font(.interfaceCaption).foregroundStyle(.secondary)
                    }.padding(8)
                }
                DisclosureGroup(L("離線設計／舊量測比較（不直接套用播放）",
                                  "Offline Design / Legacy Measurement Comparison (not applied to playback)",
                                  language: appLanguage)) {
                    ownershipPanel
                    controlsPanel
                    verificationPanel
                    responsePanel
                }
                safetyPanel
            }
            .padding(20)
            .frame(maxWidth: 1_360, alignment: .leading)
        }
        .onAppear {
            selectDefaultSessions()
            if !loadedPlayback { playbackDraft = router.bassManagementSettings; loadedPlayback = true }
        }
        .onChange(of: calibration.rawESSReanalysisReports.count) { _, _ in
            selectDefaultSessions()
            verificationReport = nil
        }
        .onChange(of: configuration) { _, _ in verificationReport = nil }
        .onChange(of: router.bassManagementSettings) { previous, current in
            if playbackDraft == previous {
                playbackDraft = current
            } else {
                // Follow the quick toggle without losing a locally edited
                // crossover draft or silently re-enabling Bass on Apply.
                if playbackDraft.enabled == previous.enabled { playbackDraft.enabled = current.enabled }
                if playbackDraft.comparisonLevelMatch == previous.comparisonLevelMatch {
                    playbackDraft.comparisonLevelMatch = current.comparisonLevelMatch
                }
            }
        }
        .onChange(of: selectedMainSessionID) { _, _ in verificationReport = nil }
        .onChange(of: selectedSubSessionID) { _, _ in verificationReport = nil }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "waveform.path.ecg")
                .font(.interfaceTitle2)
                .foregroundStyle(.cyan)
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Bass Management／低頻管理", "Bass Management", language: appLanguage))
                    .font(.interfaceTitle2.weight(.semibold))
                Text(L("選擇實體 SUB，逐聲道設定分頻點；套用後由 SUB 播放各聲道的低頻。",
                       "Select a physical SUB and set per-channel crossovers; once applied, redirected low frequencies play through the SUB.",
                       language: appLanguage))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Label(
                router.bassManagementSettings.requiresPlaybackStage && router.controller.state.isRunning
                    ? (router.bassManagementSettings.enabled
                        ? L("分頻已接入 · 待聲學驗證", "Crossover Active · Needs Acoustic Verification", language: appLanguage)
                        : L("比較預留作用中 · 分頻關", "Comparison Reserve Active · Crossover Off", language: appLanguage))
                    : L("未接入播放", "Not Active in Playback", language: appLanguage),
                systemImage: "speaker.wave.2.fill"
            )
            .font(.interfaceCallout.weight(.semibold))
            .foregroundStyle(.orange)
        }
    }

    private var endpoints: [CalibrationEndpointID] { router.bassOutputEndpoints }
    private var mainIndices: [Int] {
        endpoints.indices.filter { index in
            guard let role = router.playbackCorrection(forOutput: index)?.role else { return false }
            return role != .unassigned && !role.isLowFrequency
        }
    }
    private var subIndices: [Int] {
        endpoints.indices.filter { router.playbackCorrection(forOutput: $0)?.role.isLowFrequency == true }
    }
    private func outputTitle(_ index: Int) -> String {
        let name = router.outputLabels.indices.contains(index) ? router.outputLabels[index] : "OUT \(index + 1)"
        let role = router.playbackCorrection(forOutput: index)?.role.shortLabel ?? "?"
        return "OUT \(index + 1) · \(role) · \(name)"
    }
    private func mainIncluded(_ index: Int) -> Binding<Bool> {
        let endpoint = endpoints[index]
        return Binding(get: { playbackDraft.mains.contains { $0.endpoint == endpoint } }, set: { selected in
            playbackDraft.mains.removeAll { $0.endpoint == endpoint }
            if selected { playbackDraft.mains.append(.init(endpoint: endpoint, crossoverHz: crossoverFrequencyHz)) }
        })
    }
    private func mainFrequency(_ endpoint: CalibrationEndpointID) -> Binding<Double> {
        Binding(get: { playbackDraft.mains.first { $0.endpoint == endpoint }?.crossoverHz ?? crossoverFrequencyHz },
            set: { value in
                if let i = playbackDraft.mains.firstIndex(where: { $0.endpoint == endpoint }) { playbackDraft.mains[i].crossoverHz = value }
            })
    }

    private var playbackPanel: some View {
        GroupBox(L("播放設定 · 一顆 SUB／個別主聲道分頻",
                   "Playback Settings · Single SUB / Per-Main Crossovers",
                   language: appLanguage)) {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(L("啟用 Bass Management（按下套用才生效）",
                         "Enable Bass Management (takes effect on Apply)",
                         language: appLanguage),
                       isOn: $playbackDraft.enabled)
                Picker(L("Headroom 策略", "Headroom Policy", language: appLanguage), selection: $playbackDraft.integratedHeadroom) {
                    Text(L("保守預留", "Conservative Reserve", language: appLanguage)).tag(false)
                    Text(L("整合預留", "Integrated Headroom", language: appLanguage)).tag(true)
                }
                .help(L("整合預留移除各主聲道及 SUB 的固定預扣。各路套用校準和 Master 後才保護峰值。切換可能變大聲，可先降低 Master。",
                        "Integrated Headroom removes fixed pre-attenuation on mains and SUB, applying peak protection after calibration and Master. Switching may increase loudness—lower Master first.",
                        language: appLanguage))
                if playbackDraft.integratedHeadroom {
                    Text(L("套用後主聲道和 SUB 都可能變大聲。先調低 Router Master，再用平常音量確認交越與低頻比例。",
                           "Mains and SUB may play louder after applying. Lower Router Master first, then verify crossover and bass balance at normal listening level.",
                           language: appLanguage))
                        .font(.interfaceCaption).foregroundStyle(.orange)
                }
                GroupBox(L("比較聆聽 · 使用已套用的分頻設定",
                           "Comparison Listening · Uses Applied Crossover Settings",
                           language: appLanguage)) {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(L("比較音量對齊：關閉分頻時沿用目前策略（立即套用）",
                                 "Comparison Level Match: Keep Current Policy When Crossover Off (immediate)",
                                 language: appLanguage),
                               isOn: Binding(
                                   get: { router.bassManagementSettings.comparisonLevelMatch },
                                   set: { router.setBassComparisonLevelMatch($0) }
                               )).toggleStyle(.checkbox)
                            .disabled(router.bassManagementSettings.subEndpoint == nil)
                            .help(L("比較乾路保留目前的 headroom 策略及 LFE gain／Dolby，並讓主聲道維持全頻。保守模式沿用固定預留，整合模式沿用各輸出的最終峰值保護。",
                                    "The comparison dry path retains the current headroom policy and LFE gain/Dolby while running mains full-range. Conservative mode keeps fixed reserve; Integrated mode keeps per-output final peak protection.",
                                    language: appLanguage))
                        if router.bassManagementSettings.comparisonLevelMatch {
                            Toggle(
                                router.bassManagementSettings.enabled
                                    ? L("目前分頻：開（Bass Management）", "Current Crossover: On (Bass Management)", language: appLanguage)
                                    : L("目前分頻：關（只有比較預留）", "Current Crossover: Off (Comparison Reserve Only)", language: appLanguage),
                                isOn: Binding(
                                    get: { router.bassManagementSettings.enabled },
                                    set: { router.setBassManagementEnabled($0) }
                                )
                            ).toggleStyle(.switch)
                            Text(L("此開關立即比較已保存的設定，不套用下方草稿；播放中切換會短暫重啟引擎。",
                                   "This toggle immediately compares saved settings without applying draft edits below; toggling during playback briefly restarts the engine.",
                                   language: appLanguage))
                                .font(.interfaceCaption).foregroundStyle(.secondary)
                        }
                        Text(L("對齊的是固定數位增益，不是實測 SPL／LUFS：分頻、喇叭與房間響應仍會改變聽感。未選主聲道不受影響；沒有直接 LFE 的 SUB 在關閉轉送後可能無聲。",
                               "Matches fixed digital gain rather than measured SPL/LUFS: crossover, speaker, and room response still affect perceived loudness. Unselected mains are unaffected; a SUB with no direct LFE feed may go silent when redirection is off.",
                               language: appLanguage))
                            .font(.interfaceCaption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                Picker(L("實體 SUB 輸出", "Physical SUB Output", language: appLanguage), selection: $playbackDraft.subEndpoint) {
                    Text(L("請選擇 LFE／SUB 角色輸出", "Select an LFE / SUB role output", language: appLanguage))
                        .tag(Optional<CalibrationEndpointID>.none)
                    ForEach(subIndices, id: \.self) { index in
                        Text(outputTitle(index)).tag(Optional(endpoints[index]))
                    }
                }.frame(maxWidth: 740)
                    .help(L("實體 SUB 可以是目前標記為 LFE 的 Out 4。其 Matrix row 只保留獨立 LFE 內容；主聲道低頻由這裡另行轉送，避免重複相加。",
                            "The physical SUB can be an output tagged as LFE (e.g. Out 4). Its Matrix row should carry only discrete LFE content; redirected main bass is summed here separately to avoid double-summing.",
                            language: appLanguage))
                if subIndices.isEmpty {
                    Text(L("先在『輸出校正』指派 LFE／SUB 角色，這裡才會列出可選輸出。",
                           "Assign an LFE / SUB role in Output Correction first to list eligible outputs here.",
                           language: appLanguage)).foregroundStyle(.orange)
                }
                HStack {
                    BassFrequencyInput(title: L("新增／批次分頻點", "New / Batch Crossover", language: appLanguage),
                                       value: $crossoverFrequencyHz)
                    Button(L("套到已選主聲道", "Apply to Selected Mains", language: appLanguage)) {
                        for index in playbackDraft.mains.indices { playbackDraft.mains[index].crossoverHz = crossoverFrequencyHz }
                    }
                }
                HStack {
                    Button(L("選全部 routed 主聲道", "Select All Routed Mains", language: appLanguage)) {
                        playbackDraft.mains = mainIndices.filter { router.routedOutputIndices.contains($0) }.prefix(32).map {
                            .init(endpoint: endpoints[$0], crossoverHz: crossoverFrequencyHz)
                        }
                    }
                    Button(L("取消全部", "Clear All", language: appLanguage)) { playbackDraft.mains = [] }
                    Text(L("勾選＝主聲道高通＋低頻送 SUB；未勾選保持全頻。",
                           "Checked = main high-pass + low frequencies sent to SUB; unchecked stays full-range.",
                           language: appLanguage)).font(.interfaceCaption).foregroundStyle(.secondary)
                }
                ForEach(mainIndices, id: \.self) { index in
                    HStack {
                        Toggle(outputTitle(index), isOn: mainIncluded(index)).frame(maxWidth: 520, alignment: .leading)
                        if playbackDraft.mains.contains(where: { $0.endpoint == endpoints[index] }) {
                            BassFrequencyInput(title: L("分頻", "Crossover", language: appLanguage),
                                               value: mainFrequency(endpoints[index]))
                            if router.controller.state.isRunning && router.bassManagementSettings.requiresPlaybackStage {
                                Group {
                                    if router.bassManagementSettings.integratedHeadroom {
                                        Text(L("最終峰值保護", "Final Peak Protection", language: appLanguage))
                                    } else {
                                        Text(String(
                                            format: L("目前預留 %.1f dB", "Current Reserve %.1f dB", language: appLanguage),
                                            router.controller.matrixDSP.bassTrimDB(output: index)
                                        ))
                                    }
                                }
                                    .font(.interfaceCaption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if playbackDraft.mains.count > 32 {
                    Text(L("最多 32 個轉送主聲道。", "Maximum 32 redirected main channels.", language: appLanguage))
                        .foregroundStyle(.red)
                }
                HStack {
                    Picker(L("主聲道高通", "Main High-Pass", language: appLanguage), selection: $playbackDraft.highPassOrder) {
                        ForEach(BassManagementCrossoverOrder.allCases) { Text($0.title).tag($0) }
                    }
                    Picker(L("轉送低頻／LFE 低通", "Redirected Bass / LFE Low-Pass", language: appLanguage),
                           selection: $playbackDraft.lowPassOrder) {
                        ForEach(BassManagementCrossoverOrder.allCases) { Text($0.title).tag($0) }
                    }
                }.frame(maxWidth: 780)
                Toggle(L("保留 SUB Matrix row 的 LFE 內容", "Keep LFE Content on SUB Matrix Row", language: appLanguage),
                       isOn: $playbackDraft.routeLFE)
                BassFrequencyInput(title: L("LFE 低通截止（獨立）", "LFE Low-Pass Cutoff (Independent)", language: appLanguage),
                                   value: $playbackDraft.lfeCutoffHz)
                    .help(L("LFE 內容有自己的截止頻率，預設 120 Hz；不跟隨每顆主聲道的 crossover。外部解碼器若已做低頻管理，請先確認未重複分頻。",
                            "LFE content uses its own cutoff frequency (default 120 Hz) independent of per-main crossovers. If an external decoder already performs bass management, verify crossovers are not applied twice.",
                            language: appLanguage))
                parameterSlider(L("轉送低頻", "Redirected Bass", language: appLanguage),
                                value: $playbackDraft.redirectedGainDB, range: -24...12, suffix: "dB")
                parameterSlider("LFE gain", value: $playbackDraft.lfeGainDB, range: -24...12, suffix: "dB")
                Text(L("Dolby +10 dB 只加在 LFE 支路。若合流後的輸出峰值過高，整合模式會在 SUB 輸出介入，Audio Flow 會顯示實際減量。",
                       "Dolby +10 dB applies only to the LFE branch. If summed peaks exceed headroom, Integrated mode engages on the SUB output and Audio Flow reports live gain reduction.",
                       language: appLanguage))
                    .font(.interfaceCaption).foregroundStyle(.secondary)
                HStack {
                    Button(L("套用播放設定", "Apply Playback Settings", language: appLanguage)) {
                        router.applyBassManagement(playbackDraft)
                    }.buttonStyle(.borderedProminent)
                        .disabled(playbackDraft.mains.count > 32)
                    Button(L("停用並保留分頻設定", "Disable & Keep Crossover Settings", language: appLanguage)) {
                        playbackDraft = router.bassManagementSettings; playbackDraft.enabled = false
                        router.applyBassManagement(playbackDraft)
                    }
                    Button(L("復原未套用編輯", "Revert Unapplied Edits", language: appLanguage)) {
                        playbackDraft = router.bassManagementSettings
                    }
                    if playbackDraft != router.bassManagementSettings {
                        Text(L("有未套用變更", "Unapplied Changes", language: appLanguage)).foregroundStyle(.orange)
                    }
                }
                Text(router.bassManagementStatus).font(.interfaceCallout).textSelection(.enabled)
                Text(L("套用會短暫停止並重建 Router。整合模式使用各輸出原有衰減，包含 SUB 電平配對。峰值保護介入時，可從 Audio Flow 查看當前減量。",
                       "Applying briefly stops and rebuilds the Router. Integrated mode uses each output's existing trim, including SUB level matching. When peak protection engages, check Audio Flow for live attenuation.",
                       language: appLanguage))
                    .font(.interfaceCaption).foregroundStyle(.secondary)
                DisclosureGroup(L("播放順序與量測說明", "Playback Order & Measurement Notes", language: appLanguage)) {
                    Text(L("Matrix → 分頻／低頻合流 → 各輸出 Delay／Polarity／All-pass → DRC FIR → Realtime Loudness → Output Trim。SUB 的 Timing 由『輸出校正』單一控制；下方舊預覽的 SUB delay／polarity 只用於離線預測，不會再疊加到播放。",
                           "Matrix → Crossover / Bass Sum → Per-Output Delay / Polarity / All-Pass → DRC FIR → Realtime Loudness → Output Trim. SUB timing is controlled solely in Output Correction; the legacy preview SUB delay/polarity below is offline-only and never stacked onto playback.",
                           language: appLanguage))
                    Text(L("Before／FIR After 是單顆測試。分頻請用『Bass 合流』。自動 Timing／響度基準量測前請先停用 Bass 及比較模式。ISO 會按目前策略計入分頻預留或整合峰值估算。",
                           "Before / FIR After test single speakers. Use Bass Summed for crossover verification. Disable Bass Management and Comparison Mode before Auto Timing or loudness reference measurements. ISO accounts for crossover reserve or integrated peak estimation based on the active policy.",
                           language: appLanguage))
                }.font(.interfaceCaption)
            }.padding(8).disabled(calibration.isAnyCalibrationActive)
        }
    }

    private var ownershipPanel: some View {
        GroupBox(L("訊號所有權", "Signal Ownership", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 12) {
                    Label("LFE content bus (.1)", systemImage: "dot.radiowaves.left.and.right")
                        .foregroundStyle(.orange)
                    Text(routeLFE
                        ? "→ physical SUB"
                        : L("不送往 physical SUB", "Not routed to physical SUB", language: appLanguage))
                        .foregroundStyle(routeLFE ? .green : .secondary)
                    Spacer()
                    Text(L("不等同於 SUB 本身", "Distinct from the physical SUB", language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Label("Main full-range bass", systemImage: "speaker.wave.2.fill")
                        .foregroundStyle(.cyan)
                    Text(redirectMainBass
                        ? "→ crossover → physical SUB"
                        : L("保留在主聲道", "Kept on main channels", language: appLanguage))
                        .foregroundStyle(redirectMainBass ? .green : .secondary)
                    Spacer()
                    Text(L("需要量測後才可接入", "Requires measurement before engaging", language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                if lowFrequencyOutputs.isEmpty {
                    Label(L("目前校準角色沒有標記 LFE／SUB output。",
                            "No LFE / SUB output is currently tagged in calibration roles.",
                            language: appLanguage),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    let zhOutputs = lowFrequencyOutputs.joined(separator: "、")
                    let enOutputs = lowFrequencyOutputs.joined(separator: ", ")
                    Text(L("已識別低頻輸出：\(zhOutputs)", "Detected low-frequency outputs: \(enOutputs)", language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.interfaceCallout)
            .padding(.vertical, 5)
        }
    }

    private var controlsPanel: some View {
        GroupBox(L("Crossover 設計參數", "Crossover Design Parameters", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(L("啟用預覽模型", "Enable Preview Model", language: appLanguage), isOn: $enabled)
                    .toggleStyle(.switch)
                HStack(spacing: 14) {
                    Text("Crossover")
                        .frame(width: 120, alignment: .leading)
                    Slider(value: $crossoverFrequencyHz, in: 40...200, step: 5)
                    Text("\(crossoverFrequencyHz, specifier: "%.0f") Hz")
                        .monospacedDigit()
                        .frame(width: 75, alignment: .trailing)
                }
                HStack(spacing: 18) {
                    Picker(L("主聲道 HP", "Main HP", language: appLanguage), selection: $mainOrderRaw) {
                        ForEach(BassManagementCrossoverOrder.allCases) { order in
                            Text(order.title).tag(order.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                    Picker("SUB LP", selection: $subOrderRaw) {
                        ForEach(BassManagementCrossoverOrder.allCases) { order in
                            Text(order.title).tag(order.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                }
                HStack(spacing: 18) {
                    Toggle(L("主聲道低頻送入 SUB", "Redirect Main Bass to SUB", language: appLanguage), isOn: $redirectMainBass)
                    Toggle(L("LFE 送入 physical SUB", "Route LFE to Physical SUB", language: appLanguage), isOn: $routeLFE)
                }
                HStack(spacing: 14) {
                    parameterSlider(
                        "SUB gain",
                        value: $subGainDB,
                        range: -12...6,
                        suffix: "dB"
                    )
                    parameterSlider(
                        "LFE gain",
                        value: $lfeGainDB,
                        range: -12...6,
                        suffix: "dB"
                    )
                }
                HStack(spacing: 18) {
                    HStack(spacing: 8) {
                        Text("SUB delay")
                        Slider(value: $subDelayMilliseconds, in: 0...50, step: 0.1)
                        Text("\(subDelayMilliseconds, specifier: "%.1f") ms")
                            .monospacedDigit()
                            .frame(width: 70, alignment: .trailing)
                    }
                    Toggle("SUB polarity 180°", isOn: $subPolarityInverted)
                }
            }
            .font(.interfaceCallout)
            .padding(.vertical, 5)
        }
    }

    private func parameterSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        suffix: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .frame(width: 90, alignment: .leading)
            Slider(value: value, in: range, step: 0.5)
            Text("\(value.wrappedValue, specifier: "%+.1f") \(suffix)")
                .monospacedDigit()
            .frame(width: 70, alignment: .trailing)
        }
    }

    private var verificationPanel: some View {
        GroupBox(L("離線 summed-response 驗證", "Offline Summed-Response Verification", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("先選同一個 MLP、麥克風與輸出時鐘下的主聲道與 physical SUB raw session，再檢查 crossover 重疊區的相位、延遲、極性與抵消。獨立量測的相位相加只是預測；接入播放前仍須同時播放的實際 summed sweep。",
                       "Select main and physical SUB raw sessions taken at the same MLP with the same mic and output clock to inspect crossover-band phase, delay, polarity, and cancellation. Combining separate sweeps is predictive only; live summed acoustic sweeps are still required before engaging playback.",
                       language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)

                HStack(alignment: .top, spacing: 14) {
                    sessionPicker(
                        title: L("主聲道 session", "Main Channel Session", language: appLanguage),
                        selection: $selectedMainSessionID,
                        sessions: mainMeasurementSessions,
                        emptyTitle: L("沒有可用的主聲道 session", "No main channel sessions available", language: appLanguage)
                    )
                    sessionPicker(
                        title: "physical SUB session",
                        selection: $selectedSubSessionID,
                        sessions: subMeasurementSessions,
                        emptyTitle: L("沒有可用的 physical SUB session", "No physical SUB sessions available", language: appLanguage)
                    )
                }

                HStack(spacing: 10) {
                    Button {
                        runSummedResponseVerification()
                    } label: {
                        Label(L("建立 summed-response 報告", "Build Summed-Response Report", language: appLanguage),
                              systemImage: "waveform.path.ecg.rectangle")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedMainSession == nil || selectedSubSession == nil)

                    if verificationReport != nil {
                        Button(L("清除報告", "Clear Report", language: appLanguage)) { verificationReport = nil }
                            .buttonStyle(.bordered)
                    }
                    Spacer()
                    Text(L("只用離線 Float64 計算", "Offline Float64 calculation only", language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }

                ForEach(selectedAdmissionReasons, id: \.self) { reason in
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .font(.interfaceCaption)
                        .foregroundStyle(.orange)
                }

                if let verificationReport {
                    verificationResult(verificationReport)
                } else {
                    Label(
                        L("尚未建立報告；這一步不會產生聲音。", "No report built yet; this step produces no audio.", language: appLanguage),
                        systemImage: "info.circle"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 5)
        }
    }

    private func sessionPicker(
        title: String,
        selection: Binding<MeasurementSessionID?>,
        sessions: [MeasurementProvenance],
        emptyTitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.interfaceCaption.weight(.semibold))
                .foregroundStyle(.secondary)
            Picker(title, selection: selection) {
                Text(emptyTitle).tag(nil as MeasurementSessionID?)
                ForEach(sessions) { session in
                    Text(sessionLabel(session)).tag(session.id as MeasurementSessionID?)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func verificationResult(_ report: BassManagementVerificationReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(
                report.isAvailable ? report.summary : L("檢查尚未完成", "Verification Incomplete", language: appLanguage),
                systemImage: report.isAvailable ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
            )
            .font(.interfaceCallout.weight(.semibold))
            .foregroundStyle(report.isAvailable ? .green : .orange)

            if report.isAvailable {
                HStack(spacing: 18) {
                    verificationMetric(
                        "Fc summed",
                        value: report.crossoverCombinedDB.map { String(format: "%+.2f dB", $0) } ?? "—"
                    )
                    verificationMetric(
                        "Fc phase",
                        value: report.crossoverPhaseDifferenceDegrees.map { String(format: "%+.1f°", $0) } ?? "—"
                    )
                    verificationMetric(
                        L("最大抵消", "Max Cancellation", language: appLanguage),
                        value: report.maximumCancellationDB.map { String(format: "%.1f dB", $0) } ?? "—"
                    )
                    if let start = report.overlapStartFrequencyHz,
                       let end = report.overlapEndFrequencyHz {
                        verificationMetric(
                            L("量測重疊", "Measured Overlap", language: appLanguage),
                            value: String(format: "%.0f–%.0f Hz", start, end)
                        )
                    }
                }
                BassManagementVerificationChart(report: report)
                    .frame(height: 260)
            }

            ForEach(report.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.interfaceCaption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(10)
        .background(
            (report.warnings.isEmpty ? Color.green : Color.orange).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 9)
        )
    }

    private func verificationMetric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.interfaceCaption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.interfaceCallout.monospacedDigit().weight(.semibold))
        }
    }

    private var responsePanel: some View {
        GroupBox(L("Magnitude 預覽", "Magnitude Preview", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    legend(.cyan, title: L("主聲道 HP", "Main HP", language: appLanguage))
                    legend(.mint, title: "SUB LP")
                    legend(.orange, title: "LFE → SUB")
                    legend(.white, title: L("主聲道＋SUB 理想 magnitude", "Main + SUB Ideal Magnitude", language: appLanguage))
                    Spacer()
                    Text(L("\(configuration.mainHighPassOrder.title)／\(configuration.subLowPassOrder.title)",
                           "\(configuration.mainHighPassOrder.title) / \(configuration.subLowPassOrder.title)",
                           language: appLanguage))
                        .font(.interfaceCaption.monospaced())
                        .foregroundStyle(.secondary)
                }
                BassManagementResponseChart(points: response)
                    .frame(height: 300)
                Text(L("這是 magnitude-only 的 crossover 預覽；尚未包含 acoustic phase、delay alignment、room response 或 realtime filter。",
                       "Magnitude-only crossover preview; does not include acoustic phase, delay alignment, room response, or realtime filters.",
                       language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
        }
    }

    private func legend(_ color: Color, title: String) -> some View {
        Label(title, systemImage: "line.diagonal")
            .font(.interfaceCaption)
            .foregroundStyle(color)
    }

    private var safetyPanel: some View {
        GroupBox(L("量測與後續", "Verification & Next Steps", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 8) {
                Label(L("播放設定會保存到備份；重新啟動 Router 後依實體 endpoint 重新對應。",
                        "Playback settings are saved in backups and re-mapped by physical endpoint after Router restart.",
                        language: appLanguage), systemImage: "checkmark.shield.fill")
                    .foregroundStyle(.green)
                Label(L("已提供單一 SUB 播放；分頻、延遲、極性與實際合成效果仍需 UMIK／REW 聲學驗證。",
                        "Single-SUB playback is active; crossover, delay, polarity, and summed acoustics still require UMIK/REW verification.",
                        language: appLanguage), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .font(.interfaceCallout)
            .padding(.vertical, 5)
        }
    }
}

struct BassFrequencyInput: View {
    let title: String
    @Binding var value: Double
    @Environment(\.appLanguage) private var appLanguage
    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            TextField("Hz", value: $value, format: .number.precision(.fractionLength(0...1)))
                .frame(width: 72).multilineTextAlignment(.trailing)
            Text("Hz")
            Stepper(L("調整 1 Hz", "Step 1 Hz", language: appLanguage), value: $value, in: 30...200, step: 1).labelsHidden()
            Menu(L("常用頻率", "Presets", language: appLanguage)) {
                ForEach([30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 150, 180, 200], id: \.self) { hz in
                    Button("\(hz) Hz") { value = Double(hz) }
                }
            }.fixedSize()
            if !value.isFinite || !(30...200).contains(value) { Text("30–200 Hz").foregroundStyle(.red) }
        }.help(L("可選常用頻率或直接輸入 30–200 Hz（可含小數）；編輯完成後按『套用播放設定』。",
                 "Choose a preset or enter 30–200 Hz (decimals allowed); click \"Apply Playback Settings\" when done.",
                 language: appLanguage))
    }
}

private struct BassManagementVerificationChart: View {
    let report: BassManagementVerificationReport

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(0.20))
                Canvas { context, size in
                    drawGrid(context: &context, size: size)
                    drawCurve(context: &context, size: size, color: .cyan) { $0.mainPathDB }
                    drawCurve(context: &context, size: size, color: .mint) { $0.subPathDB }
                    drawCurve(context: &context, size: size, color: .orange) { $0.combinedDB }
                    let crossoverX = xPosition(report.crossoverFrequencyHz, width: size.width)
                    var marker = Path()
                    marker.move(to: CGPoint(x: crossoverX, y: 0))
                    marker.addLine(to: CGPoint(x: crossoverX, y: size.height))
                    context.stroke(marker, with: .color(.white.opacity(0.55)), lineWidth: 1)
                }
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 10) {
                    chartLegend(.cyan, "Main HP")
                    chartLegend(.mint, "SUB LP")
                    chartLegend(.orange, "Summed")
                }
                .padding(8)
            }
            .overlay(alignment: .bottomLeading) {
                Text("\(report.overlapStartFrequencyHz.map { String(format: "%.0f", $0) } ?? "—") Hz")
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
            .overlay(alignment: .bottomTrailing) {
                Text("\(report.overlapEndFrequencyHz.map { String(format: "%.0f", $0) } ?? "—") Hz")
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
        }
        .accessibilityLabel("Bass Management offline phase-aware summed response")
    }

    private func chartLegend(_ color: Color, _ title: String) -> some View {
        Label(title, systemImage: "line.diagonal")
            .font(.interfaceCaption2)
            .foregroundStyle(color)
    }

    private func drawGrid(context: inout GraphicsContext, size: CGSize) {
        var path = Path()
        for division in 1..<7 {
            let y = size.height * CGFloat(division) / 7
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
        }
        for frequency in [40.0, 80, 160, 315, 630, 1_250, 2_500, 5_000, 10_000] {
            let x = xPosition(frequency, width: size.width)
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))
        }
        context.stroke(path, with: .color(.white.opacity(0.10)), lineWidth: 1)
        let zeroY = yPosition(0, height: size.height)
        var zero = Path()
        zero.move(to: CGPoint(x: 0, y: zeroY))
        zero.addLine(to: CGPoint(x: size.width, y: zeroY))
        context.stroke(zero, with: .color(.white.opacity(0.30)), lineWidth: 1)
    }

    private func drawCurve(
        context: inout GraphicsContext,
        size: CGSize,
        color: Color,
        value: (BassManagementVerificationPoint) -> Double
    ) {
        guard let first = report.points.first else { return }
        var path = Path()
        path.move(to: CGPoint(
            x: xPosition(first.frequencyHz, width: size.width),
            y: yPosition(value(first), height: size.height)
        ))
        for point in report.points.dropFirst() {
            path.addLine(to: CGPoint(
                x: xPosition(point.frequencyHz, width: size.width),
                y: yPosition(value(point), height: size.height)
            ))
        }
        context.stroke(path, with: .color(color), lineWidth: color == .orange ? 2.5 : 2)
    }

    private func xPosition(_ frequency: Double, width: CGFloat) -> CGFloat {
        let lower = log10(20.0)
        let upper = log10(20_000.0)
        return width * CGFloat((log10(max(20, frequency)) - lower) / (upper - lower))
    }

    private func yPosition(_ decibels: Double, height: CGFloat) -> CGFloat {
        let clamped = min(12, max(-36, decibels))
        return height * CGFloat(1 - (clamped + 36) / 48)
    }
}

private struct BassManagementResponseChart: View {
    let points: [BassManagementResponsePoint]

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(0.20))
                Canvas { context, size in
                    drawGrid(context: &context, size: size)
                    drawCurve(context: &context, size: size, color: .cyan) { $0.mainPathDB }
                    drawCurve(context: &context, size: size, color: .mint) { $0.subPathDB }
                    drawCurve(context: &context, size: size, color: .orange) { $0.lfePathDB }
                    drawCurve(context: &context, size: size, color: .white) { $0.combinedMainSubDB }
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text("20 Hz").font(.interfaceCaption2).foregroundStyle(.secondary).padding(8)
            }
            .overlay(alignment: .bottomTrailing) {
                Text("20 kHz").font(.interfaceCaption2).foregroundStyle(.secondary).padding(8)
            }
            .overlay(alignment: .topLeading) {
                Text("+6 dB").font(.interfaceCaption2).foregroundStyle(.secondary).padding(8)
            }
        }
        .accessibilityLabel("Bass Management crossover magnitude preview")
    }

    private func drawGrid(context: inout GraphicsContext, size: CGSize) {
        var path = Path()
        for division in 1..<7 {
            let y = size.height * CGFloat(division) / 7
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
        }
        for frequency in [40.0, 80, 160, 315, 630, 1_250, 2_500, 5_000, 10_000] {
            let x = xPosition(frequency, width: size.width)
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))
        }
        context.stroke(path, with: .color(.white.opacity(0.10)), lineWidth: 1)
        let zeroY = yPosition(0, height: size.height)
        var zero = Path()
        zero.move(to: CGPoint(x: 0, y: zeroY))
        zero.addLine(to: CGPoint(x: size.width, y: zeroY))
        context.stroke(zero, with: .color(.white.opacity(0.30)), lineWidth: 1)
    }

    private func drawCurve(
        context: inout GraphicsContext,
        size: CGSize,
        color: Color,
        value: (BassManagementResponsePoint) -> Double
    ) {
        guard let first = points.first else { return }
        var path = Path()
        path.move(to: CGPoint(
            x: xPosition(first.frequencyHz, width: size.width),
            y: yPosition(value(first), height: size.height)
        ))
        for point in points.dropFirst() {
            path.addLine(to: CGPoint(
                x: xPosition(point.frequencyHz, width: size.width),
                y: yPosition(value(point), height: size.height)
            ))
        }
        context.stroke(path, with: .color(color), lineWidth: color == .white ? 2 : 2.5)
    }

    private func xPosition(_ frequency: Double, width: CGFloat) -> CGFloat {
        let lower = log10(20.0)
        let upper = log10(20_000.0)
        return width * CGFloat((log10(frequency) - lower) / (upper - lower))
    }

    private func yPosition(_ decibels: Double, height: CGFloat) -> CGFloat {
        let clamped = min(6, max(-120, decibels))
        return height * CGFloat(1 - (clamped + 24) / 30)
    }
}
