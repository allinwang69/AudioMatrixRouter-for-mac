import AudioMatrixCore
import Foundation
import SwiftUI

private struct OutputCorrectionMeasurementContext {
    var speakerID: PhysicalSpeakerID?
    var candidates: [MeasurementProvenance]
    var selected: MeasurementProvenance?
    var report: RawESSReanalysisReport?
    var profileMismatchReasons: [String]
    var magnitudeEligible: Bool
    var timingEligible: Bool
    var magnitudeEligibleSessionIDs: Set<MeasurementSessionID>
    var timingEligibleSessionIDs: Set<MeasurementSessionID>
    var sourceDescription: String
    var blockingReason: String?
    var canCheckAndImport: Bool
}

struct CalibrationView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var router: RouterStore
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var drcWorkspace: DRCWorkspaceSession
    @ObservedObject private var audioController: AudioRouterController
    /// Tab visibility is passed down explicitly because TabView can keep
    /// sibling pages alive. It lets the DRC lab stop its display-only polling
    /// while the user is on Matrix, Loudness, or Audio Flow.
    let isVisible: Bool
    // Calibration opens on the most common daily task.  The other sections
    // remain available from the same local navigation bar.
    // The main window now unmounts inactive pages to prevent hidden-page
    // layout/Observation growth. Persist the selected workflow so returning to
    // Calibration does not send the user back to the first section.
    @AppStorage("calibrationSelectedSection") private var section: CalibrationSection = .drcLab
    @State private var selectedChannelID: String?
    @State private var confirmDisableLevelAlignment = false
    @State private var removeLevelAlignmentChannelID: String?
    @State private var selectedAssetKind: CalibrationAssetKind = .rewMeasurementText
    @State private var showUnroutedCalibrationChannels = false
    @AppStorage("levelCalibrationStartDelaySeconds") private var calibrationStartDelaySeconds = 10
    @AppStorage("levelCalibrationSignalDBFS") private var calibrationSignalDBFS = -40.0
    @AppStorage("sweepCalibrationStartDelaySeconds") private var sweepStartDelaySeconds = 10
    @AppStorage("sweepCalibrationSignalDBFS") private var sweepSignalDBFS = -30.0
    @AppStorage("sweepCalibrationDurationSeconds") private var sweepDurationSeconds = 2.0
    @State private var sweepReferenceChannelID: String?
    @AppStorage("lowFrequencyCalibrationStartDelaySeconds") private var lowFrequencyStartDelaySeconds = 10
    @AppStorage("lowFrequencyCalibrationLevelDBFS") private var lowFrequencyLevelDBFS = -30.0
    @AppStorage("lowFrequencyCalibrationSweepDBFS") private var lowFrequencySweepDBFS = -30.0
    @State private var lowFrequencyReferenceChannelID: String?
    @State private var profileChangeNotice: String?
    @State private var showMoreCalibrationSections = false
    @State private var timingResetIntent: OutputTimingResetIntent?
    @State private var essImportMessage: String?
    @State private var essImportMessageChannelID: String?
    @State private var essImportUndo: CalibrationChannel?
    @State private var essImportUndoProfileID: UUID?
    @State private var essImportUndoResetTiming = false
    @State private var essImportPending = false
    @State private var isGeneratingSpectrumExplorer = false

    init(
        router: RouterStore,
        calibration: CalibrationWorkspaceStore,
        drcWorkspace: DRCWorkspaceSession,
        isVisible: Bool = true
    ) {
        self.router = router
        self.calibration = calibration
        self.drcWorkspace = drcWorkspace
        self.audioController = router.controller
        self.isVisible = isVisible
    }

    private enum CalibrationSection: String, CaseIterable, Identifiable {
        case setup
        case measurement
        case outputCorrection
        case bassManagement
        case room
        case drcLab

        var id: String { rawValue }
        func title(language: AppLanguage) -> String {
            switch self {
            case .setup: return L("設定與設備", "Setup & Devices", language: language)
            case .measurement: return L("量測工作台", "Measurement Workbench", language: language)
            case .outputCorrection: return L("輸出校正", "Output Correction", language: language)
            case .bassManagement: return L("低頻管理", "Bass Management", language: language)
            case .room: return L("說明／REW", "Guide / REW", language: language)
            case .drcLab: return L("單點 DRC", "Single-Point DRC", language: language)
            }
        }

        var icon: String {
            switch self {
            case .setup: return "checklist"
            case .measurement: return "waveform.and.mic"
            case .outputCorrection: return "slider.horizontal.3"
            case .bassManagement: return "waveform.path.ecg"
            case .room: return "checkmark.shield.fill"
            case .drcLab: return "scope"
            }
        }
    }

    private var commonSections: [CalibrationSection] {
        [.drcLab, .setup, .measurement, .outputCorrection]
    }

    private var extendedSections: [CalibrationSection] {
        [.bassManagement]
    }

    private var moreSections: [CalibrationSection] {
        [.room]
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            profileBar
            Divider()

            calibrationNavigation

            Group {
                switch section {
                case .setup: setupWorkflow
                case .measurement: MeasurementWorkbenchView(calibration: calibration, router: router,
                    setupReady: setupReady, showSetup: { section = .setup },
                    showDRC: { section = .drcLab }, showCorrection: { section = .outputCorrection })
                case .outputCorrection: outputCorrectionEditor
                case .bassManagement: BassManagementView(
                    router: router,
                    calibration: calibration
                )
                case .room: roomWorkflow
                case .drcLab: DRCLabView(
                    calibration: calibration,
                    router: router,
                    firPlaybackSoakMonitor: router.firPlaybackSoakMonitor,
                    workspaceSession: drcWorkspace,
                    isVisible: isVisible && section == .drcLab
                )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            syncEndpoints()
            applyPlaybackCalibration()
            if calibration.workbenchNavigationRequested {
                section = .measurement
                calibration.workbenchNavigationRequested = false
            }
        }
        .onChange(of: calibration.workbenchNavigationID) { _, _ in
            section = .measurement
            calibration.workbenchNavigationRequested = false
        }
        .task(id: outputMeasurementSelectionSignature) {
            guard section == .outputCorrection, let channel = selectedChannel else { return }
            linkExistingMeasurementForOutput(channel)
        }
        .onChange(of: endpointSignature) { _, _ in syncEndpoints() }
        .onChange(of: playbackCorrectionSignature) { _, _ in applyPlaybackCalibration() }
        .onChange(of: selectedChannelID) { _, _ in timingResetIntent = nil }
        .onChange(of: calibration.activeProfile.id) { _, _ in timingResetIntent = nil }
        .confirmationDialog(
            L("停用 Profile 校正？", "Disable Profile Calibration?", language: appLanguage),
            isPresented: $confirmDisableLevelAlignment
        ) {
            Button(L("停用 Profile 校正", "Disable Profile Calibration", language: appLanguage), role: .destructive) {
                calibration.updateActiveProfile { $0.playbackDSPEnabled = false }
            }
        } message: {
            Text(L("這也會旁路低頻配對衰減，可能讓 LFE／SUB 明顯變大聲。",
                   "This will also bypass low-frequency level-matching attenuation, which may make LFE/SUB noticeably louder.",
                   language: appLanguage))
        }
        .confirmationDialog(
            L("移除低頻配對？", "Remove Low-Frequency Alignment?", language: appLanguage),
            isPresented: Binding(
                get: { removeLevelAlignmentChannelID != nil },
                set: { if !$0 { removeLevelAlignmentChannelID = nil } }
            )
        ) {
            Button(L("移除低頻配對", "Remove Low-Frequency Alignment", language: appLanguage), role: .destructive) {
                guard let id = removeLevelAlignmentChannelID, !router.state.isRunning,
                      !calibration.isBackupRestoreBlocked else { return }
                calibration.updateChannel(id: id) {
                    $0.lowFrequencyLevelAlignment = nil
                    $0.lfeInBandAlignment = nil
                }
                removeLevelAlignmentChannelID = nil
            }
        } message: {
            Text(L("移除後，下次播放將只使用 Realtime Trim 等既有設定。重新啟動前請先確認低頻輸出電平。",
                   "After removal, future playback will only use existing settings such as Realtime Trim. Verify low-frequency output levels before restarting.",
                   language: appLanguage))
        }
        .alert("Calibration", isPresented: errorIsPresented) {
            Button(L("好", "OK", language: appLanguage)) { calibration.lastError = nil }
        } message: {
            Text(calibration.lastError ?? L("未知錯誤", "Unknown error", language: appLanguage))
        }
        .alert(L("已切換 Profile", "Profile Switched", language: appLanguage), isPresented: profileChangeNoticeIsPresented) {
            Button(L("好", "OK", language: appLanguage)) { profileChangeNotice = nil }
        } message: {
            Text(profileChangeNotice ?? L("已清除不相容的 DRC 選取。", "Incompatible DRC selections have been cleared.", language: appLanguage))
        }
    }

    private var calibrationNavigation: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                calibrationNavigationGroup(L("常用", "Common", language: appLanguage), sections: commonSections)
                Divider().frame(height: 28)
                calibrationNavigationGroup(L("延伸", "Extended", language: appLanguage), sections: extendedSections)
                Button {
                    showMoreCalibrationSections.toggle()
                } label: {
                    Label(L("更多", "More", language: appLanguage), systemImage: "ellipsis.circle")
                        .font(.interfaceCallout.weight(showMoreCalibrationSections ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            section == .room || showMoreCalibrationSections
                                ? Color.accentColor : Color.primary.opacity(0.055),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .foregroundStyle(
                            section == .room || showMoreCalibrationSections ? Color.white : Color.primary
                        )
                }
                .buttonStyle(.plain)
                if showMoreCalibrationSections {
                    calibrationNavigationGroup(L("更多", "More", language: appLanguage), sections: moreSections)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .disabled(calibration.isAnyCalibrationActive)
    }

    private func calibrationNavigationGroup(
        _ title: String,
        sections: [CalibrationSection]
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.interfaceCaption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(sections) { item in
                Button {
                    section = item
                    switch item {
                    case .drcLab:
                        drcWorkspace.openSinglePointWorkflow()
                    default:
                        break
                    }
                    if item == .room { showMoreCalibrationSections = true }
                } label: {
                    Label(item.title(language: appLanguage), systemImage: item.icon)
                        .font(.interfaceCallout.weight(section == item ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            section == item ? Color.accentColor : Color.primary.opacity(0.055),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .foregroundStyle(section == item ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "tuningfork")
                .font(.interfaceTitle2)
                .foregroundStyle(.cyan)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Calibration／校準", "Calibration", language: appLanguage))
                    .font(.interfaceTitle3.weight(.semibold))
                Text(L("內建 UMIK-1 自動掃頻為主；REW 匯入與所有參數保留作人工覆核／微調。",
                       "Built-in UMIK-1 automated sweeps are primary; REW import and all parameters remain available for manual review and fine-tuning.",
                       language: appLanguage))
                    .font(.interfaceCallout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                openSpectrumExplorer()
            } label: {
                if isGeneratingSpectrumExplorer {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L("產生頻譜…", "Building Spectrum…", language: appLanguage))
                    }
                } else {
                    Label(L("頻譜總覽", "Spectrum Explorer", language: appLanguage), systemImage: "chart.xyaxis.line")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isGeneratingSpectrumExplorer)
            .help(L("即時讀取目前 Profile 的 FIR、Raw ESS、實測粉紅噪音、Bass After 與帶內校準資料，在瀏覽器開啟離線互動式頻譜總覽（純檢視不改變播放）",
                    "Reads live FIR, Raw ESS, measured pink noise, Bass After, and in-band calibration data for the current profile and opens the offline interactive Spectrum Explorer in your browser (read-only; does not affect playback).",
                    language: appLanguage))

            Label(
                calibration.activeProfile.playbackDSPEnabled == true
                    ? L("Output correction DSP 已啟用", "Output Correction DSP Enabled", language: appLanguage)
                    : L("Output correction DSP 已旁路", "Output Correction DSP Bypassed", language: appLanguage),
                systemImage: calibration.activeProfile.playbackDSPEnabled == true
                    ? "checkmark.shield.fill"
                    : "shield.lefthalf.filled"
            )
                .font(.interfaceCaption.weight(.semibold))
                .foregroundStyle(calibration.activeProfile.playbackDSPEnabled == true ? .green : .orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12), in: Capsule())
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 70)
        .background(.bar)
    }

    private func openSpectrumExplorer() {
        guard !isGeneratingSpectrumExplorer else { return }
        isGeneratingSpectrumExplorer = true
        let snapshot = calibration.makeSpectrumReportSnapshot(
            stagedBank: audioController.stagedFIRPlaybackDeployment,
            bassSettings: router.bassManagementSettings
        )
        let templateURL = CalibrationSpectrumReportLauncher.resolveTemplateURL()
        let destinationURL = CalibrationSpectrumReportLauncher.exportedReportURL
        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try CalibrationSpectrumReportLauncher.generateReport(
                        snapshot: snapshot,
                        templateURL: templateURL,
                        destinationURL: destinationURL
                    )
                }.value
                try CalibrationSpectrumReportLauncher.openURLInBrowser(url)
            } catch {
                calibration.lastError = error.localizedDescription
            }
            isGeneratingSpectrumExplorer = false
        }
    }

    private var profileBar: some View {
        HStack(spacing: 10) {
            Text("Profile")
                .font(.interfaceCallout.weight(.semibold))
            Picker("Profile", selection: profileSelection) {
                ForEach(calibration.workspace.profiles) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            .frame(minWidth: 220, idealWidth: 280, maxWidth: 360)

            Menu {
                Button { calibration.addProfile() } label: {
                    Label(L("新增 Profile", "New Profile", language: appLanguage), systemImage: "plus")
                }
                Button { calibration.duplicateActiveProfile() } label: {
                    Label(L("複製目前 Profile", "Duplicate Current Profile", language: appLanguage), systemImage: "plus.square.on.square")
                }
                Divider()
                Button(L("匯入 Profile", "Import Profile", language: appLanguage), systemImage: "arrow.down.doc") {
                    calibration.importProfile()
                }
                Button(L("匯出 Profile JSON", "Export Profile JSON", language: appLanguage), systemImage: "arrow.up.doc") {
                    calibration.exportActiveProfile()
                }
                Divider()
                Button(role: .destructive) { calibration.deleteActiveProfile() } label: {
                    Label(L("刪除目前 Profile", "Delete Current Profile", language: appLanguage), systemImage: "trash")
                }
                .disabled(calibration.workspace.profiles.count <= 1)
            } label: {
                Label(L("Profile 動作", "Profile Actions", language: appLanguage), systemImage: "ellipsis.circle")
            }
            .help(L("新增、複製、匯入、匯出或刪除 Profile", "Add, duplicate, import, export, or delete a profile", language: appLanguage))

            Spacer()
            Text(L("選取 Profile 後，單點 DRC 會沿用同一份 Campaign／session 範圍",
                   "Selecting a profile keeps Single-Point DRC scoped to the same campaign and sessions",
                   language: appLanguage))
                .font(.interfaceCaption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(calibration.isAnyCalibrationActive)
        .padding(.horizontal, 20)
        .frame(minHeight: 50)
    }

    private var setupWorkflow: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeading(
                    L("第一次設定", "Initial Setup", language: appLanguage),
                    detail: L("依序完成 Profile、輸出角色、量測位置與 UMIK-1；完成後再進入量測。之後通常不必回來重設。",
                              "Complete the profile, output roles, listening position, and UMIK-1 setup in order before measuring. You normally won't need to revisit this later.",
                              language: appLanguage)
                )

                setupProgress

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        setupStepHeader(1, L("Profile 名稱", "Profile Name", language: appLanguage), complete: !calibration.activeProfile.name.isEmpty)
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                            GridRow {
                                Text(L("名稱", "Name", language: appLanguage)).foregroundStyle(.secondary)
                                TextField(L("例如：客廳 7.1.4", "e.g., Living Room 7.1.4", language: appLanguage), text: profileStringBinding(\.name))
                            }
                            GridRow {
                                Text(L("備註位置", "Location Notes", language: appLanguage)).foregroundStyle(.secondary)
                                TextField(L("例如：沙發中央／工作桌", "e.g., Center of sofa / Desk", language: appLanguage), text: profileStringBinding(\.listeningPosition))
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                    }
                    .padding(8)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        setupStepHeader(2, L("確認輸出與聲道角色", "Confirm Outputs & Channel Roles", language: appLanguage), complete: outputSetupComplete)
                        HStack {
                            Text(L("只列出 Matrix 目前有 routing 的硬體輸出。先指定 L／R／C／Surround／Height／LFE／SUB，避免量測時用錯頻段。",
                                   "Lists only hardware outputs currently routed in Matrix. Assign L/R/C/Surround/Height/LFE/SUB first so measurements use the right frequency band.",
                                   language: appLanguage))
                                .font(.interfaceCaption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Toggle(L("顯示閒置", "Show Unrouted", language: appLanguage), isOn: $showUnroutedCalibrationChannels)
                                .toggleStyle(.checkbox)
                            Button(L("重新同步", "Resync", language: appLanguage)) { syncEndpoints() }
                        }
                        if visibleCalibrationChannels.isEmpty {
                            warningBox(L("目前沒有可設定的輸出。請先到 Matrix 建立 routing，再回來按「重新同步」。",
                                         "No configurable outputs found. Set up routing in Matrix first, then return and click \"Resync\".",
                                         language: appLanguage))
                        } else {
                            VStack(spacing: 0) {
                                ForEach(visibleCalibrationChannels) { channel in
                                    HStack(spacing: 10) {
                                        Toggle("", isOn: channelInclusionBinding(channel.id))
                                            .labelsHidden()
                                            .toggleStyle(.checkbox)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(channel.channelName).font(.interfaceCallout.weight(.medium))
                                            Text(channel.deviceName)
                                                .font(.interfaceCaption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Picker(L("角色", "Role", language: appLanguage), selection: channelRoleBinding(channel.id)) {
                                            ForEach(CalibrationChannelRole.allCases) { role in
                                                Text(role.title).tag(role)
                                            }
                                        }
                                        .labelsHidden()
                                        .frame(width: 245)
                                        roleBadge(channel.role ?? .unassigned)
                                    }
                                    .padding(.vertical, 7)
                                    Divider()
                                }
                            }
                            .padding(.horizontal, 8)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                    .padding(8)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        setupStepHeader(3, L("選擇量測位置", "Select Measurement Position", language: appLanguage), complete: activeMeasurementPosition != nil)
                        HStack {
                            Picker(L("量測位置", "Measurement Position", language: appLanguage), selection: measurementPositionBinding) {
                                Text(L("未指定", "Unassigned", language: appLanguage)).tag(MeasurementPositionID?.none)
                                ForEach(calibration.workspace.measurementPositions) { position in
                                    Text(position.name).tag(Optional(position.id))
                                }
                            }
                            .frame(maxWidth: 360)
                            Button {
                                calibration.addMeasurementPosition()
                                calibration.updateActiveProfile {
                                    $0.measurementPositionID = calibration.workspace.measurementPositions.last?.id
                                }
                            } label: {
                                Label(L("新增位置", "Add Position", language: appLanguage), systemImage: "plus")
                            }
                        }
                        if let position = activeMeasurementPosition {
                            HStack {
                                Text(L("名稱", "Name", language: appLanguage)).foregroundStyle(.secondary)
                                TextField(L("位置名稱", "Position name", language: appLanguage), text: measurementPositionNameBinding(position.id))
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                        Text(L("先以 Main Listening Position 開始；多位置量測稍後在驗證階段新增。",
                               "Start with the Main Listening Position (MLP); additional positions can be added later during verification.",
                               language: appLanguage))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        setupStepHeader(4, L("指定 UMIK-1 與方向校正檔", "Assign UMIK-1 & Calibration File", language: appLanguage), complete: microphoneSetupComplete)
                        HStack {
                            Text(L("量測輸入", "Measurement Input", language: appLanguage)).frame(minWidth: 90, alignment: .leading)
                            Picker(L("量測輸入", "Measurement Input", language: appLanguage), selection: measurementInputBinding) {
                                Text(L("未指定", "Unassigned", language: appLanguage)).tag(String?.none)
                                ForEach(calibrationInputDevices) { device in
                                    Text("\(device.name) · \(device.inputChannelCount) ch")
                                        .tag(Optional(device.uid))
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 400)
                            TextField(L("型號／序號", "Model / Serial #", language: appLanguage), text: profileStringBinding(\.measurementMicrophone))
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 220)
                        }
                        Picker(L("麥克風方向", "Microphone Orientation", language: appLanguage), selection: microphoneOrientationBinding) {
                            ForEach(CalibrationMicrophoneOrientation.allCases) { orientation in
                                Text(orientation.title).tag(orientation)
                            }
                        }
                        .pickerStyle(.segmented)
                        HStack(spacing: 12) {
                            microphoneCalibrationFile(
                                title: L("Regular／0°", "Regular / 0°", language: appLanguage),
                                orientation: .onAxis,
                                assetID: calibration.activeProfile.regularCalibrationAssetID
                            )
                            microphoneCalibrationFile(
                                title: "90-degree",
                                orientation: .ninetyDegrees,
                                assetID: calibration.activeProfile.ninetyDegreeCalibrationAssetID
                            )
                        }
                        Label(activeMicrophoneCalibrationDescription, systemImage: "scope")
                            .font(.interfaceCallout.weight(.medium))
                            .foregroundStyle(activeMicrophoneCalibrationAsset == nil ? .orange : .cyan)
                        if !otherInputDevices.isEmpty {
                            DisclosureGroup(L("其他 \(otherInputDevices.count) 個輸入裝置（不參與此 Profile）",
                                              "\(otherInputDevices.count) other input device(s) (not used by this profile)",
                                              language: appLanguage)) {
                                ForEach(otherInputDevices) { device in
                                    Text(device.name).font(.interfaceCaption).foregroundStyle(.secondary)
                                }
                                .padding(.top, 3)
                            }
                            .font(.interfaceCaption)
                        }
                    }
                    .padding(8)
                }

                HStack {
                    Label(
                        setupReady
                            ? L("初始設定完成，可以開始量測", "Initial setup complete — ready to measure", language: appLanguage)
                            : L("請先完成上方必要設定", "Complete the required setup steps above first", language: appLanguage),
                        systemImage: setupReady ? "checkmark.circle.fill" : "exclamationmark.circle"
                    )
                    .foregroundStyle(setupReady ? .green : .orange)
                    Spacer()
                    Button(L("下一步：量測", "Next: Measurement", language: appLanguage)) { section = .measurement }
                        .buttonStyle(.borderedProminent)
                        .disabled(!setupReady)
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
            }
            .padding(20)
            .frame(maxWidth: 980, alignment: .leading)
        }
    }

    private var setupProgress: some View {
        let steps: [(String, Bool)] = [
            ("Profile", !calibration.activeProfile.name.isEmpty),
            ("Outputs", outputSetupComplete),
            ("Position", activeMeasurementPosition != nil),
            ("UMIK-1", microphoneSetupComplete)
        ]
        return HStack(spacing: 7) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(spacing: 5) {
                    Image(systemName: step.1 ? "checkmark.circle.fill" : "\(index + 1).circle")
                    Text(step.0)
                    if index < steps.count - 1 {
                        Image(systemName: "chevron.right")
                            .font(.interfaceCaption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .font(.interfaceCaption.weight(.semibold))
                .foregroundStyle(step.1 ? .green : .secondary)
            }
            Spacer()
            Text(L("\(steps.filter { $0.1 }.count) / \(steps.count) 完成",
                   "\(steps.filter { $0.1 }.count) / \(steps.count) Complete",
                   language: appLanguage))
                .font(.interfaceCaption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func setupStepHeader(_ number: Int, _ title: String, complete: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: complete ? "checkmark.circle.fill" : "\(number).circle.fill")
                .foregroundStyle(complete ? Color.green : Color.accentColor)
            Text(title).font(.interfaceHeadline)
            Spacer()
            Text(complete
                ? L("完成", "Complete", language: appLanguage)
                : L("需要設定", "Setup Required", language: appLanguage))
                .font(.interfaceCaption.weight(.semibold))
                .foregroundStyle(complete ? .green : .orange)
        }
    }

    private var outputSetupComplete: Bool {
        !levelCalibrationTargets.isEmpty && unassignedRoutedChannelCount == 0
    }

    private var microphoneSetupComplete: Bool {
        selectedMeasurementDevice != nil && activeMicrophoneCalibrationAsset != nil
    }

    private var setupReady: Bool {
        !calibration.activeProfile.name.isEmpty
            && outputSetupComplete
            && activeMeasurementPosition != nil
            && microphoneSetupComplete
    }

    private var activeMeasurementPosition: MeasurementPosition? {
        guard let id = calibration.activeProfile.measurementPositionID else { return nil }
        return calibration.workspace.measurementPositions.first { $0.id == id }
    }

    private var measurementPositionBinding: Binding<MeasurementPositionID?> {
        Binding(
            get: { calibration.activeProfile.measurementPositionID },
            set: { value in
                calibration.updateActiveProfile { $0.measurementPositionID = value }
            }
        )
    }

    private func measurementPositionNameBinding(_ id: MeasurementPositionID) -> Binding<String> {
        Binding(
            get: {
                calibration.workspace.measurementPositions.first { $0.id == id }?.name ?? ""
            },
            set: { value in
                calibration.updateMeasurementPosition(id: id) { $0.name = value }
            }
        )
    }

    private var measurementWorkflow: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sectionHeading(
                    L("量測中心", "Measurement Center", language: appLanguage),
                    detail: L("先完成全頻 Level／Timing，再執行 LFE／SUB 專用一鍵校準；同一輪 Timing sweep 也會保存 frequency response。",
                              "Complete full-range Level/Timing first, then run dedicated one-click LFE/SUB calibration; the same Timing sweep also saves the frequency response.",
                              language: appLanguage)
                )
                stageNavigation(previous: .setup, next: .outputCorrection)
                if !setupReady { setupRequiredBanner }

                HStack(spacing: 10) {
                    measurementStatusCard(
                        L("輸出", "Outputs", language: appLanguage),
                        value: "\(levelCalibrationTargets.count)",
                        detail: L("已 routing／納入", "Routed / Included", language: appLanguage)
                    )
                    measurementStatusCard(
                        "Level",
                        value: "\(measuredLevelCount) / \(levelCalibrationTargets.count)",
                        detail: L("已有相對讀值", "Relative reading saved", language: appLanguage)
                    )
                    measurementStatusCard(
                        "Timing",
                        value: "\(timingMeasurementCount) / \(levelCalibrationTargets.count)",
                        detail: L("已有 impulse", "Impulse captured", language: appLanguage)
                    )
                    measurementStatusCard(
                        "Response",
                        value: "\(frequencyResponseCount) / \(frequencySweepTargets.count)",
                        detail: L("已有頻率曲線", "Response curve saved", language: appLanguage)
                    )
                }

                levelMeasurementPanel

                automaticSweepPanel(
                    title: L("2 · 全頻自動 Timing／Polarity／Phase ＋ Frequency Response",
                             "2 · Full-Range Auto Timing / Polarity / Phase + Frequency Response",
                             language: appLanguage),
                    selectedOnly: false,
                    applyTimingRecommendations: true
                )

                lowFrequencyMeasurementPanel

                GroupBox(L("4 · 單一輸出 Response 重測（選用）", "4 · Single-Output Response Retake (Optional)", language: appLanguage)) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Picker("Output", selection: $selectedChannelID) {
                                ForEach(visibleCalibrationChannels) { channel in
                                    Text("\(channel.role?.shortLabel ?? "OUT") · \(channel.deviceName) · \(channel.channelName)")
                                        .tag(Optional(channel.id))
                                }
                            }
                            .frame(maxWidth: 500)
                            if let channel = selectedChannel {
                                roleBadge(channel.role ?? .unassigned)
                            }
                        }
                        automaticSweepPanel(
                            title: L("只更新所選 Output 的 Frequency Response",
                                     "Update Frequency Response for Selected Output Only",
                                     language: appLanguage),
                            selectedOnly: true,
                            applyTimingRecommendations: false
                        )
                        Text(L("LFE 使用 20–120 Hz；實體 SUB 使用 15–200 Hz；全頻輸出最高至 20 kHz 或 sample rate 的 40%。不再把 LFE 掃到 500 Hz。",
                               "LFE uses 20–120 Hz; physical SUB uses 15–200 Hz; full-range outputs sweep up to 20 kHz or 40% of the sample rate. LFE is no longer swept to 500 Hz.",
                               language: appLanguage))
                            .font(.interfaceCaption.weight(.medium))
                            .foregroundStyle(.orange)
                        Text(L("這裡是 magnitude／Response 重測：即使 timing pilot 不合格仍可能保存曲線；不代表 Timing／Polarity／Phase 已通過。低頻完整校準請使用上方專用按鈕。",
                               "This is a magnitude/response retake: the curve may still be saved even if the timing pilot fails, and does not indicate Timing/Polarity/Phase passed. Use the dedicated button above for full low-frequency calibration.",
                               language: appLanguage))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                }

                HStack {
                    Text(L("量測完成後，所有 per-output 調整都在下一頁。",
                           "Once measurements are complete, all per-output adjustments are on the next page.",
                           language: appLanguage))
                        .font(.interfaceCallout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L("下一步：輸出校正", "Next: Output Correction", language: appLanguage)) { section = .outputCorrection }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .frame(maxWidth: 1050, alignment: .leading)
        }
    }

    private func measurementStatusCard(
        _ title: String,
        value: String,
        detail: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.interfaceCaption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.interfaceTitle3.monospacedDigit().weight(.bold))
            Text(detail)
                .font(.interfaceCaption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }

    private var levelMeasurementPanel: some View {
        GroupBox(L("1 · 全頻 Level Matching／逐聲道相對量測",
                   "1 · Full-Range Level Matching / Per-Channel Relative Measurement",
                   language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    Stepper(
                        L("延遲 \(calibrationStartDelaySeconds) 秒開始",
                          "Start delay \(calibrationStartDelaySeconds) s",
                          language: appLanguage),
                        value: $calibrationStartDelaySeconds,
                        in: 0...120,
                        step: 5
                    )
                    .frame(width: 210)
                    Text(L("可在倒數期間離開房間", "Time to leave the room during countdown", language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text(L("測試音", "Test Signal", language: appLanguage))
                    Slider(value: $calibrationSignalDBFS, in: -60 ... -20, step: 1)
                        .frame(maxWidth: 280)
                    Text("\(calibrationSignalDBFS, specifier: "%.0f") dBFS")
                        .monospacedDigit()
                        .frame(width: 72, alignment: .trailing)
                    Text(L("全頻 500–2000 Hz 粉紅噪音 · LFE/SUB 40–80 Hz",
                           "Full-range 500–2000 Hz pink noise · LFE/SUB 40–80 Hz",
                           language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    if calibration.isLevelCalibrationActive {
                        Button(role: .destructive) {
                            calibration.cancelLevelCalibration(router: router)
                        } label: {
                            Label(L("立即停止測試音", "Stop Test Signal Now", language: appLanguage), systemImage: "stop.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else {
                        Button {
                            calibration.startLevelCalibration(
                                router: router,
                                targets: fullRangeCalibrationTargets,
                                delaySeconds: calibrationStartDelaySeconds,
                                signalLevelDBFS: Float(calibrationSignalDBFS)
                            )
                        } label: {
                            Label(
                                L("開始全頻 Level \(fullRangeCalibrationTargets.count) 個聲道",
                                  "Start Full-Range Level (\(fullRangeCalibrationTargets.count) ch)",
                                  language: appLanguage),
                                systemImage: "play.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(fullRangeCalibrationTargets.isEmpty || calibration.isAnyCalibrationActive)
                    }
                    if calibration.levelCalibrationPhase != .idle,
                       !calibration.isLevelCalibrationActive {
                        Button(L("清除狀態", "Clear Status", language: appLanguage)) { calibration.resetLevelCalibrationStatus() }
                    }
                }
                ProgressView(value: calibration.levelCalibrationProgress)
                Text(calibration.levelCalibrationPhase.label)
                    .font(.interfaceCallout.weight(.medium))
                    .foregroundStyle(calibrationPhaseColor)
                Text(L("只量全頻 outputs；LFE／SUB 改由下方專用流程處理。完成後產生全頻組內的相對讀值與只衰減 trim 建議。",
                       "Measures full-range outputs only; LFE/SUB is handled by the dedicated workflow below. Produces relative readings and attenuation-only trim recommendations within the full-range group.",
                       language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private var lowFrequencyMeasurementPanel: some View {
        GroupBox(L("3 · LFE／SUB 專用一鍵校準", "3 · Dedicated One-Click LFE/SUB Calibration", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Picker(L("全頻 Timing 參考", "Full-Range Timing Reference", language: appLanguage), selection: $lowFrequencyReferenceChannelID) {
                        Text(L("自動選擇 L／R／第一個合格全頻聲道", "Auto-select L / R / first eligible full-range channel", language: appLanguage))
                            .tag(Optional<String>.none)
                        ForEach(fullRangeTimingReferenceChannels) { channel in
                            Text("\(channel.role?.shortLabel ?? "REF") · \(channel.deviceName) · \(channel.channelName)")
                                .tag(Optional(channel.id))
                        }
                    }
                    .frame(maxWidth: 470)
                    Stepper(
                        L("延遲 \(lowFrequencyStartDelaySeconds) 秒", "Delay \(lowFrequencyStartDelaySeconds) s", language: appLanguage),
                        value: $lowFrequencyStartDelaySeconds,
                        in: 0...120,
                        step: 5
                    )
                    .frame(width: 165)
                }

                HStack(spacing: 12) {
                    Text("63 Hz Level")
                    Slider(value: $lowFrequencyLevelDBFS, in: -50 ... -20, step: 1)
                        .frame(maxWidth: 180)
                    Text(String(
                        format: L("%.0f dBFS 實際", "%.0f dBFS actual", language: appLanguage),
                        lowFrequencyLevelDBFS + calibration.activeProfile.effectiveLowFrequencyLevelProbeAttenuationDB
                    ))
                        .monospacedDigit()
                        .frame(minWidth: 70, alignment: .trailing)
                    Divider().frame(height: 20)
                    Text("ESS")
                    Slider(value: $lowFrequencySweepDBFS, in: -50 ... -18, step: 1)
                        .frame(maxWidth: 180)
                    Text("\(lowFrequencySweepDBFS, specifier: "%.0f") dBFS")
                        .monospacedDigit()
                        .frame(width: 70, alignment: .trailing)
                    Text(L("pilot 固定 −24 dBFS", "Pilot fixed at −24 dBFS", language: appLanguage))
                        .font(.interfaceCaption.weight(.medium))
                        .foregroundStyle(.orange)
                }

                if fullRangeTimingReferenceChannels.isEmpty {
                    warningBox(L("尚無合格的全頻 Timing 參考。仍可一鍵保存 LFE／SUB Level 與 Response，但不會套用 Delay／Polarity／Phase。請先完成上方全頻 Timing。",
                                 "No eligible full-range Timing reference yet. You can still save LFE/SUB Level and Response in one click, but Delay/Polarity/Phase will not be applied. Complete full-range Timing above first.",
                                 language: appLanguage))
                } else {
                    Label(
                        L("Timing／Phase 將引用同一 Profile 的合格全頻量測；若低頻到達最晚，會等量延後整個已量測全頻群組以維持同步。",
                          "Timing/Phase references eligible full-range measurements from this profile; if the subwoofer arrives last, the entire measured full-range group is delayed equally to stay in sync.",
                          language: appLanguage),
                        systemImage: "link"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(.cyan)
                }

                HStack {
                    if calibration.isLowFrequencyCalibrationActive {
                        Button(role: .destructive) {
                            calibration.cancelLowFrequencyCalibration(router: router)
                        } label: {
                            Label(L("立即停止 LFE／SUB 校準", "Stop LFE/SUB Calibration Now", language: appLanguage), systemImage: "stop.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else {
                        Button {
                            calibration.startLowFrequencyCalibration(
                                router: router,
                                targets: lowFrequencyCalibrationTargets,
                                preferredReferenceChannelID: lowFrequencyReferenceChannelID,
                                eligibleReferenceChannelIDs: fullRangeTimingReferenceChannels.map(\.id),
                                delaySeconds: lowFrequencyStartDelaySeconds,
                                levelSignalDBFS: lowFrequencyLevelDBFS,
                                sweepSignalDBFS: lowFrequencySweepDBFS
                            )
                        } label: {
                            Label(
                                L("一鍵校準 \(lowFrequencyCalibrationTargets.count) 個 LFE／SUB",
                                  "One-Click Calibrate \(lowFrequencyCalibrationTargets.count) LFE/SUB",
                                  language: appLanguage),
                                systemImage: "speaker.wave.3.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            lowFrequencyCalibrationTargets.isEmpty
                                || calibration.isAnyCalibrationActive
                        )
                    }
                    if calibration.lowFrequencyCalibrationPhase != .idle,
                       !calibration.isLowFrequencyCalibrationActive {
                        Button(L("清除狀態", "Clear Status", language: appLanguage)) {
                            calibration.resetLowFrequencyCalibrationStatus()
                        }
                    }
                }
                ProgressView(value: calibration.lowFrequencyCalibrationProgress)
                Text(calibration.lowFrequencyCalibrationPhase.label)
                    .font(.interfaceCallout.weight(.medium))
                    .foregroundStyle(lowFrequencyCalibrationPhaseColor)
                Text(L("每個低頻 output 依序執行 63 Hz 喚醒、背景與 Level、2 秒安靜 pre-roll、4 秒 20–120 Hz（SUB 15–200 Hz）ESS、兩段 30–110 Hz pilot；非 clipping 失敗會自動重試一次。",
                       "Each low-frequency output sequentially runs a 63 Hz wake-up, noise floor & level check, 2 s quiet pre-roll, 4 s 20–120 Hz (SUB 15–200 Hz) ESS, and two 30–110 Hz pilots; non-clipping failures retry automatically once.",
                       language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private var outputCorrectionEditor: some View {
        HSplitView {
            channelSidebar
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sectionHeading(
                        L("輸出校正", "Output Correction", language: appLanguage),
                        detail: L("選取左側輸出後自動跟隨其 FIR／DRC 量測；一鍵檢查並帶入，再在同一頁調整 Level、Delay、Polarity、Phase 與 PEQ。",
                                  "Selecting an output on the left automatically follows its FIR/DRC measurement; check and import in one click, then adjust Level, Delay, Polarity, Phase, and PEQ on this page.",
                                  language: appLanguage)
                    )
                    stageNavigation(previous: .measurement, next: .room)
                    if !setupReady { setupRequiredBanner }
                    AllOutputESSCaptureView(
                        calibration: calibration, router: router,
                        targets: routedESSBatchTargets, setupReady: setupReady && !essImportPending,
                        preferredChannelID: selectedChannelID
                    )
                    CommonTimingCalibrationView(calibration: calibration, router: router,
                        targets: routedESSBatchTargets, setupReady: setupReady && !essImportPending)
                    OutputTimingOverviewView(channels: visibleCalibrationChannels,
                                             selectedChannelID: $selectedChannelID)
                        .disabled(essImportPending)

                    GroupBox(L("正常播放 Output Correction", "Playback Output Correction", language: appLanguage)) {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(
                                L("套用此 Profile 到 Matrix playback DSP",
                                  "Apply This Profile to Matrix Playback DSP",
                                  language: appLanguage),
                                isOn: playbackProfileEnabledBinding
                            )
                            .toggleStyle(.switch)
                            .help(L("只切換此 Profile 的輸出 trim、delay、polarity 與 all-pass phase。量測來源選擇本身不會改變播放；PEQ 仍是設計紀錄，不會套用到即時音訊。",
                                    "Toggles only this profile's output trim, delay, polarity, and all-pass phase. Changing the measurement source does not alter playback; PEQ remains a design record and is not applied to realtime audio.",
                                    language: appLanguage))
                            Text(L("目前 realtime 套用 Level trim、Delay、Polarity 與 All-pass Phase；Level trim 固定為 FIR 後方的 attenuation-only stage，Wet／Dry／Rollback 都保留。人工 PEQ 仍只作建議／記錄，不會暗中套用。",
                                   "Realtime playback currently applies Level trim, Delay, Polarity, and All-pass Phase. Level trim is fixed as an attenuation-only stage after FIR, preserving Wet/Dry/Rollback. Manual PEQ stays as a recommendation/record and is never applied silently.",
                                   language: appLanguage))
                                .font(.interfaceCaption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(8)
                    }

                    if let channel = selectedChannel {
                        let measurement = outputCorrectionMeasurementContext(for: channel)
                        outputIdentityPanel(channel)
                        measurementSourcePanel(channel, context: measurement)
                        levelCorrectionPanel(channel)
                        timingCorrectionPanel(
                            channel,
                            report: measurement.report,
                            hasSelectedSession: measurement.selected != nil
                        )
                        OutputTimingVisualizationView(
                            channel: channel,
                            profileEnabled: calibration.activeProfile.playbackDSPEnabled == true,
                            outputIsRouted: routedEndpointIDs.contains(channel.id),
                            sourceID: measurement.selected?.id,
                            sourceMatchesProfile: measurement.profileMismatchReasons.isEmpty,
                            report: measurement.report,
                            repeatabilityPassed: measurement.timingEligible,
                            sampleRate: router.configuration.sampleRate,
                            measurementActive: calibration.isAnyCalibrationActive,
                            commonTimingApplied: calibration.activeProfile.commonTimingPlan?.appliedAt != nil
                                && calibration.activeProfile.commonTimingPlan?.adjustments.contains { $0.id == channel.id } == true
                                && calibration.commonTimingPlanIsCurrent(router: router),
                            commonTimingVerified: calibration.activeProfile.commonTimingPlan?.afterResults?
                                .first { $0.id == channel.id }?.passed == true
                        )
                        responseAndEQPanel(
                            channel,
                            measuredResponse: measurement.report?.frequencyResponse,
                            hasSelectedSession: measurement.selected != nil
                        )
                    } else {
                        emptyChannelHint
                    }

                    rewAndOfflineAssetsPanel

                    if unroutedProfileChannelCount > 0, !showUnroutedCalibrationChannels {
                        Text(L("已隱藏 \(unroutedProfileChannelCount) 個沒有 Matrix routing 的輸出聲道。",
                               "Hiding \(unroutedProfileChannelCount) output channel(s) with no Matrix routing.",
                               language: appLanguage))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
                .frame(maxWidth: 980, alignment: .leading)
            }
        }
    }

    private func outputIdentityPanel(_ channel: CalibrationChannel) -> some View {
        GroupBox(L("Output 身分 · \(channelTitle(channel))",
                   "Output Identity · \(channelTitle(channel))",
                   language: appLanguage)) {
            HStack(spacing: 14) {
                Toggle(L("納入校準", "Include in Calibration", language: appLanguage), isOn: channelInclusionBinding(channel.id))
                    .toggleStyle(.checkbox)
                    .help(L("決定此輸出是否納入此 Profile 的校準與即時修正。取消勾選會保留所有既有數值，但輸出校正不會套用到此聲道。",
                            "Controls whether this output participates in calibration and realtime correction for this profile. Unchecking preserves all saved values without applying output correction to this channel.",
                            language: appLanguage))
                Picker(L("聲道角色", "Channel Role", language: appLanguage), selection: channelRoleBinding(channel.id)) {
                    ForEach(CalibrationChannelRole.allCases) { role in
                        Text(role.title).tag(role)
                    }
                }
                .frame(maxWidth: 340)
                .help(L("角色會影響 LFE／SUB 的量測頻段、校準顯示與 DRC 預設；不會替你改 Matrix routing。",
                        "Role determines LFE/SUB sweep bands, calibration display, and DRC defaults; it does not change Matrix routing.",
                        language: appLanguage))
                roleBadge(channel.role ?? .unassigned)
                Spacer()
                Text("\(Int(channel.endpoint.sampleRate / 1_000)) kHz · ch \(channel.endpoint.channel)")
                    .font(.interfaceCaption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private func measurementSourcePanel(
        _ channel: CalibrationChannel,
        context: OutputCorrectionMeasurementContext
    ) -> some View {
        GroupBox(L("共用量測來源 · 輸出校正／單點 DRC",
                   "Shared Measurement Source · Output Correction / Single-Point DRC",
                   language: appLanguage)) {
            VStack(alignment: .leading, spacing: 9) {
                if let speakerID = context.speakerID {
                    Label(context.sourceDescription, systemImage: "link")
                        .font(.interfaceCallout.weight(.medium))
                        .help(L("預設先跟隨此輸出已接入的 FIR bank，其次使用目前 DRC 設計來源與已保存的 FIR 來源；沒有 FIR 時，自動找同喇叭、端點、取樣率與 Profile 的最新 Before 量測，再檢查品質。",
                                "By default, follows the FIR bank staged on this output, then the current DRC design source or saved FIR source; without an FIR, automatically picks the latest matching Before measurement for the same speaker, endpoint, sample rate, and profile, then checks quality.",
                                language: appLanguage))
                    if context.candidates.isEmpty {
                        Label(
                            L("此實體輸出尚無相符的 Before ESS session。到「量測工具」量測後，這裡與單點 DRC 會共用同一份來源。",
                              "No matching Before ESS session for this physical output yet. Capture one in the Measurement Workbench to share it here and with Single-Point DRC.",
                              language: appLanguage),
                            systemImage: "waveform.badge.mic"
                        )
                        .font(.interfaceCaption)
                        .foregroundStyle(.orange)
                    } else {
                        DisclosureGroup(L("進階：手動指定歷史量測", "Advanced: Manually Pin Historical Measurement", language: appLanguage)) {
                            Toggle(L("手動指定來源（暫停自動跟隨 DRC）", "Manually Pin Source (Pause Auto-Follow DRC)", language: appLanguage), isOn:
                                channelOptionalBoolBinding(channel.id, \.essMeasurementSourceIsManual))
                                .help(L("通常保持關閉。開啟後可固定歷史 session；關閉會重新跟隨目前 FIR bank／DRC。手動選取仍要通過身分與品質檢查。",
                                        "Normally left off. Enable to pin a historical session; disable to resume following the active FIR bank/DRC. Manual selections must still pass identity and quality gates.",
                                        language: appLanguage))
                            Picker(
                            L("量測 Session", "Measurement Session", language: appLanguage),
                            selection: measurementSessionBinding(
                                speakerID: speakerID,
                                candidates: context.candidates
                            )
                        ) {
                            Text(L("尚未連結量測", "No Linked Measurement", language: appLanguage)).tag(Optional<MeasurementSessionID>.none)
                            ForEach(context.candidates) { session in
                                let warnings = measurementProfileWarnings(for: session)
                                let timingPassed = context.timingEligibleSessionIDs.contains(session.id)
                                let magnitudePassed = context.magnitudeEligibleSessionIDs.contains(session.id)
                                let state = magnitudePassed && timingPassed
                                    ? L("兩項 Gate 通過", "Both Gates Passed", language: appLanguage)
                                    : magnitudePassed
                                        ? L("幅頻 Gate 通過", "Magnitude Gate Passed", language: appLanguage)
                                        : timingPassed
                                            ? L("Timing Gate 通過", "Timing Gate Passed", language: appLanguage)
                                            : L("未通過 Gate", "Gates Not Passed", language: appLanguage)
                                let statusLabel = warnings.isEmpty
                                    ? state
                                    : L("Profile 需核對", "Check Profile", language: appLanguage)
                                Text("\(measurementSessionTitle(session)) · \(statusLabel)")
                                    .tag(Optional(session.id))
                            }
                        }
                        .help(L("選取這顆實體喇叭、目前硬體端點與取樣率的 Before ESS。此選取會同步到單點 DRC；歷史資料仍可檢視，但 Profile、麥克風、位置或品質門檻不符時會明確警告，不會偷偷代換。",
                                "Select a Before ESS matching this physical speaker, hardware endpoint, and sample rate. Synced with Single-Point DRC; historical sessions remain viewable, and mismatches in profile, mic, position, or quality gates are flagged instead of silently substituted.",
                                language: appLanguage))
                        .disabled(channel.essMeasurementSourceIsManual != true)
                        }
                        .font(.interfaceCaption)

                        if let reason = context.blockingReason {
                            Label(reason, systemImage: "exclamationmark.triangle.fill")
                                .font(.interfaceCaption).foregroundStyle(.orange)
                        }

                        if let session = context.selected {
                            HStack(spacing: 10) {
                                gateBadge(L("FIR 幅頻", "FIR Magnitude", language: appLanguage), passed: context.magnitudeEligible)
                                    .help(L("表示此 session 所屬的最新同條件 repeatability group 已通過幅頻 gate；這只允許拿來設計 magnitude FIR，不代表 timing／phase 也合格。",
                                            "Indicates that the latest same-condition repeatability group for this session passed the magnitude gate. This permits magnitude FIR design only and does not verify timing/phase.",
                                            language: appLanguage))
                                gateBadge(L("時鐘／單聲道重複性", "Clock / Single-Channel Repeatability", language: appLanguage), passed: context.timingEligible)
                                    .help(L("只表示 clock-drift 與同一聲道兩次量測的 timing gate 通過，不代表跨喇叭 Delay／Polarity／Phase 已對齊。仍缺固定共同喇叭的聲學時間參考。",
                                            "Indicates only that clock-drift and single-channel repeat timing gates passed; it does not mean cross-speaker Delay/Polarity/Phase is aligned. A shared fixed-speaker acoustic timing reference is still required.",
                                            language: appLanguage))
                                Spacer(minLength: 0)
                            }
                            if let report = context.report {
                                Label(
                                    String(
                                        format: L(
                                            "同一份 Raw ESS · arrival %.3f ms · 信心 %.0f%% · %@",
                                            "Shared Raw ESS · arrival %.3f ms · confidence %.0f%% · %@",
                                            language: appLanguage
                                        ),
                                        report.arrivalMilliseconds,
                                        report.timingConfidence * 100,
                                        report.passed
                                            ? L("重分析通過", "Reanalysis Passed", language: appLanguage)
                                            : L("重分析未通過", "Reanalysis Failed", language: appLanguage)
                                    ),
                                    systemImage: "waveform.path.ecg"
                                )
                                .font(.interfaceCaption)
                                .foregroundStyle(report.passed ? Color.cyan : Color.orange)
                            } else {
                                Label(
                                    L("這筆 session 尚未完成 Raw ESS 重分析；不顯示舊 Profile 摘要冒充新量測。",
                                      "Raw ESS reanalysis has not finished for this session yet; legacy profile summaries are not shown in place of new measurements.",
                                      language: appLanguage),
                                    systemImage: "hourglass"
                                )
                                    .font(.interfaceCaption)
                                    .foregroundStyle(.orange)
                            }
                            if !context.profileMismatchReasons.isEmpty {
                                Label(
                                    L("目前 Profile 與此 session 不同：", "Current profile differs from this session: ", language: appLanguage)
                                        + context.profileMismatchReasons.joined(separator: L("、", ", ", language: appLanguage)),
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.interfaceCaption)
                                .foregroundStyle(.orange)
                            }
                            DisclosureGroup(L("來源細節與判定依據", "Source Details & Gate Evidence", language: appLanguage)) {
                                let positionName = calibration.workspace.measurementPositions
                                    .first(where: { $0.id == session.measurementPositionID })?.name
                                    ?? L("未知", "Unknown", language: appLanguage)
                                let assetIDText = session.microphoneCalibrationAssetID?.uuidString
                                    ?? L("未記錄", "Not Recorded", language: appLanguage)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(L("Speaker ID：\(session.physicalSpeakerID.rawValue)",
                                           "Speaker ID: \(session.physicalSpeakerID.rawValue)",
                                           language: appLanguage))
                                    Text(L("端點：\(session.endpointBinding.deviceUID) · ch \(session.endpointBinding.channel)",
                                           "Endpoint: \(session.endpointBinding.deviceUID) · ch \(session.endpointBinding.channel)",
                                           language: appLanguage))
                                    Text(L("位置：\(positionName) · 麥克風：\(session.microphoneInputDeviceUID) · \(session.microphoneOrientation.shortTitle)",
                                           "Position: \(positionName) · Mic: \(session.microphoneInputDeviceUID) · \(session.microphoneOrientation.shortTitle)",
                                           language: appLanguage))
                                    Text(L("校正資產：\(assetIDText) · 分析器：\(session.analyzerVersion)",
                                           "Cal Asset: \(assetIDText) · Analyzer: \(session.analyzerVersion)",
                                           language: appLanguage))
                                    Text(L("Raw assets：\(session.rawAssetIDs.count) · \(session.createdAt.formatted(date: .long, time: .standard)) · Session \(session.id.rawValue)",
                                           "Raw assets: \(session.rawAssetIDs.count) · \(session.createdAt.formatted(date: .long, time: .standard)) · Session \(session.id.rawValue)",
                                           language: appLanguage))
                                }
                                .font(.interfaceCaption2.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 5)
                            }
                            .font(.interfaceCaption)
                        } else {
                            Text(L("尚無可自動帶入的合格來源。先完成此喇叭的 Before 量測／重分析；進階選項仍可檢視歷史量測。",
                                   "No eligible source available for automatic import. Complete a Before measurement/reanalysis for this speaker first; historical sessions can still be viewed under Advanced.",
                                   language: appLanguage))
                                .font(.interfaceCaption)
                                .foregroundStyle(.secondary)
                        }
                        Divider()
                        Toggle(
                            L("只清除此輸出的舊補償（不是自動校準）",
                              "Clear Old Compensation on This Output Only (Not Auto-Calibration)",
                              language: appLanguage),
                            isOn: timingResetBinding(channel.id)
                        )
                            .toggleStyle(.checkbox)
                            .disabled(essImportPending)
                            .help(L("只將當下選取的輸出設為 0 ms、正常極性、All-pass 關閉；其他聲道保持原值。切換聲道／Profile 或帶入完成後會自動取消勾選，避免逐顆帶入時誤清全部。這不是自動校準；FIR、音量 Trim 與 SPL 不受影響。",
                                    "Resets only the currently selected output to 0 ms, normal polarity, and All-pass off; other channels remain unchanged. Automatically unchecks after switching channels/profiles or finishing import so channels aren't accidentally cleared. Not an auto-calibration; FIR, Level Trim, and SPL are unaffected.",
                                    language: appLanguage))
                        HStack {
                            Button(essImportPending
                                ? L("離線檢查中…", "Checking Offline…", language: appLanguage)
                                : context.magnitudeEligible
                                    ? L("帶入量測資料（非自動校正）", "Import Measurement Data (No Auto-Correction)", language: appLanguage)
                                    : L("檢查並帶入資料（非自動校正）", "Check & Import Data (No Auto-Correction)", language: appLanguage)) {
                                importDRCMeasurement(for: channel)
                            }
                                .buttonStyle(.borderedProminent)
                                .disabled(!context.canCheckAndImport || essImportPending
                                    || calibration.isAnyCalibrationActive)
                                .help(L("將目前 FIR／DRC 的同一份 Before 量測寫入此輸出的頻響與到達時間摘要，記錄 session 身分。只在勾選重設時更動 Delay／Polarity／Phase；不重建 bank，也不重複加入 headroom pre-trim。",
                                        "Writes the active FIR/DRC Before measurement's frequency response and arrival-time summary to this output and records the session ID. Modifies Delay/Polarity/Phase only if reset is checked; does not rebuild the bank or double-apply headroom pre-trim.",
                                        language: appLanguage))
                            if let undo = essImportUndo, undo.id == channel.id,
                               essImportUndoProfileID == calibration.activeProfile.id {
                                Button(L("復原這次帶入", "Undo This Import", language: appLanguage)) {
                                    calibration.updateChannel(id: undo.id) {
                                        $0 = OutputCorrectionMeasurement.restoringEvidence(
                                            in: $0, from: undo, restoreTiming: essImportUndoResetTiming)
                                    }
                                    essImportUndo = nil
                                    essImportMessage = L("已復原此輸出帶入前的資料與校正設定。",
                                                         "Restored this output's data and correction settings from before the import.",
                                                         language: appLanguage)
                                }
                                .disabled(calibration.isAnyCalibrationActive)
                                .help(L("恢復此聲道帶入前的資料與校正值；不切換 FIR bank，也不調整 Router Master。",
                                        "Restores this channel's data and correction values from before the import without switching FIR banks or changing Router Master.",
                                        language: appLanguage))
                            }
                        }
                        let delayText = String(format: "%.2f", channel.delayMilliseconds)
                        let polarityText = channel.invertPolarity
                            ? L("反轉", "Inverted", language: appLanguage)
                            : L("正常", "Normal", language: appLanguage)
                        let allPassText = channel.phaseAlignmentEnabled == true
                            ? L("開", "On", language: appLanguage)
                            : L("關", "Off", language: appLanguage)
                        Text(timingResetRequested(channel.id)
                            ? L("只清除 \(channel.channelName) 的 \(delayText) ms／\(polarityText)／All-pass \(allPassText) → 0 ms／正常／關閉；其他聲道不變。",
                                "Clears only \(channel.channelName) from \(delayText) ms / \(polarityText) / All-pass \(allPassText) → 0 ms / Normal / Off; other channels remain unchanged.",
                                language: appLanguage)
                            : L("只更新 \(channel.channelName) 的量測摘要／頻響，不改播放聲音；所有聲道的手動 Timing 與音量保留。",
                                "Updates only \(channel.channelName)'s measurement summary and response without altering playback; manual Timing and levels on all channels are preserved.",
                                language: appLanguage))
                            .font(.interfaceCaption2).foregroundStyle(.secondary)
                        if let message = essImportMessage, essImportMessageChannelID == channel.id {
                            Text(message).font(.interfaceCaption).foregroundStyle(.cyan)
                        }
                        measurementGainOwnershipPanel(channel)
                    }
                } else {
                    Label(
                        L("此輸出尚未唯一對應到實體喇叭。請先在「設定與設備」確認 speaker／endpoint 指派，再選共用量測來源。",
                          "This output is not uniquely mapped to a physical speaker yet. Confirm speaker/endpoint assignment in \"Setup & Devices\" before selecting a shared measurement source.",
                          language: appLanguage),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(.orange)
                }
                Text(L("量測來源自動帶入並保存；按下按鈕才更新輸出摘要。跨喇叭 Delay／Phase 仍需共用時間參考，不能從各自重啟的 ESS arrival 直接相減。Level 的絕對 SPL 使用聲壓校準。",
                       "The measurement source is linked automatically, and clicking the button updates this output's summary. Cross-speaker Delay/Phase still requires a shared timing reference and cannot be subtracted from separately restarted ESS arrivals. Absolute SPL requires level calibration.",
                       language: appLanguage))
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                StoredTimingCorrectionView(calibration: calibration, router: router,
                    channelID: channel.id, importPending: essImportPending)
                    .id("\(calibration.activeProfile.id)/\(channel.id)")
            }
            .padding(8)
        }
        .help(L("一筆 Raw ESS 可同時提供輸出校正的頻率響應／timing 證據與單點 DRC 的 FIR 設計輸入。幅頻與 timing 有各自的通過門檻，不會因 FIR 可設計就宣稱延遲量測可靠。",
                "A single Raw ESS provides frequency response/timing evidence for Output Correction and FIR design input for Single-Point DRC. Magnitude and timing have separate pass gates, so FIR eligibility never implies reliable delay timing.",
                language: appLanguage))
    }

    private func timingResetRequested(_ channelID: String) -> Bool {
        timingResetIntent?.matches(profileID: calibration.activeProfile.id, channelID: channelID) == true
    }

    private func timingResetBinding(_ channelID: String) -> Binding<Bool> {
        Binding(get: { timingResetRequested(channelID) }, set: { requested in
            timingResetIntent = requested
                ? .init(profileID: calibration.activeProfile.id, channelID: channelID) : nil
        })
    }

    private func levelCorrectionPanel(_ channel: CalibrationChannel) -> some View {
        GroupBox(L("Level／Trim", "Level / Trim", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("量測 Level", "Measured Level", language: appLanguage))
                    TextField(L("未量測", "Unmeasured", language: appLanguage), text: measuredLevelBinding(channel.id))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                    Text("dB SPL").foregroundStyle(.secondary)
                    Spacer()
                    if let value = channel.automaticRelativeLevelDBFS {
                        Text("Auto \(value, specifier: "%.2f") dBFS corrected")
                            .monospacedDigit()
                            .foregroundStyle(.cyan)
                            .help(L("這是相對電平摘要，單位 dBFS。低頻若使用基礎衰減，摘要會換算回設定的測試音電平。工作台另顯示麥克風實際讀值。",
                                    "Relative level summary in dBFS. If low-frequency base attenuation was active, the summary is normalized back to the configured test-signal level. Raw mic readings are shown in the Workbench.",
                                    language: appLanguage))
                    }
                }
                if channel.automaticRelativeLevelDBFS != nil || channel.automaticMeasurementAt != nil {
                    HStack(spacing: 8) {
                        Text(channel.automaticMeasurementAt.map {
                            L("獨立 Level 量測 · \($0.formatted(date: .abbreviated, time: .shortened))",
                              "Standalone Level Measurement · \($0.formatted(date: .abbreviated, time: .shortened))",
                              language: appLanguage)
                        } ?? L("Level 摘要沒有可確認的量測時間；與共用 ESS session 分開保存。",
                               "Level summary has no confirmed timestamp; stored separately from the shared ESS session.",
                               language: appLanguage))
                            .font(.interfaceCaption2)
                            .foregroundStyle(.secondary)
                        Button(L("前往量測工具", "Open Measurement Workbench", language: appLanguage)) { section = .measurement }
                            .buttonStyle(.bordered)
                            .help(L("相對電平／絕對 SPL 使用獨立 level 校準流程。重新量測不會改變 ESS session、FIR 設計或目前播放中的 Trim。",
                                    "Relative level and absolute SPL use a standalone level calibration flow. Re-measuring will not change ESS sessions, FIR designs, or currently playing trims.",
                                    language: appLanguage))
                    }
                }
                if channel.role?.isLowFrequency == true {
                    if let alignment = channel.effectiveLowFrequencyAlignmentDB {
                        let alignmentLabel = channel.lfeInBandAlignment == nil
                            ? L("跨組配對", "Cross-Group Match", language: appLanguage)
                            : L("LFE 帶內校準", "LFE In-Band Calibration", language: appLanguage)
                        Text(String(format: "%@ %+.2f dB", alignmentLabel, alignment))
                            .font(.interfaceCaption)
                            .foregroundStyle(.cyan)
                        Button(L("移除配對…", "Remove Alignment…", language: appLanguage)) { removeLevelAlignmentChannelID = channel.id }
                            .disabled(router.state.isRunning || calibration.isBackupRestoreBlocked)
                            .help(L("先停止 Router；移除大幅衰減會讓低頻變大聲。",
                                    "Stop Router first; removing large attenuation will make low-frequency output noticeably louder.",
                                    language: appLanguage))
                    }
                    if channel.role == .lfe {
                        Button(L("前往 LFE 帶內校準", "Open LFE In-Band Calibration", language: appLanguage)) {
                            calibration.openMeasurementWorkbench(.lfeInBand, channelID: channel.id)
                            section = .measurement
                        }
                        .disabled(calibration.isBackupRestoreBlocked)
                    }
                    Button(L("前往工作台配對 LFE／SUB 與一般聲道", "Open Workbench to Match LFE/SUB with Main Channels", language: appLanguage)) {
                        calibration.openMeasurementWorkbench(.level, channelID: channel.id)
                        section = .measurement
                    }
                    .disabled(calibration.isBackupRestoreBlocked)
                }
                HStack {
                    Text("Realtime Trim")
                    Slider(value: channelDoubleBinding(channel.id, \.levelTrimDB), in: -48...0, step: 0.1)
                        .help(L("輸出端即時 trim，限制為衰減（−48 至 0 dB）。不會數位 boost；套用時在 FIR 後方平滑變更。",
                                "Realtime output trim, attenuation-only (−48 to 0 dB). Never boosts digitally; applied smoothly after the FIR stage.",
                                language: appLanguage))
                    Text("\(channel.levelTrimDB, specifier: "%+.1f") dB")
                        .monospacedDigit()
                        .frame(width: 80, alignment: .trailing)
                }
                Label(
                    calibration.activeProfile.playbackDSPEnabled == true
                        ? L("Profile 已啟用：此衰減會即時平滑套用到 FIR 後方。",
                            "Profile active: this attenuation is applied smoothly after FIR in realtime.",
                            language: appLanguage)
                        : L("Profile 尚未啟用：數值會保存，但目前輸出維持 unity。",
                            "Profile inactive: value is saved, but output currently stays at unity.",
                            language: appLanguage),
                    systemImage: calibration.activeProfile.playbackDSPEnabled == true
                        ? "speaker.wave.2.fill" : "speaker.slash"
                )
                .font(.interfaceCaption)
                .foregroundStyle(
                    calibration.activeProfile.playbackDSPEnabled == true
                        ? Color.green : Color.secondary
                )
                OutputTrimDiagnosticsView(
                    runtimeUI: router.runtimeUI,
                    outputIndex: endpointCandidates.first(where: {
                        $0.endpoint.id == channel.id
                    })?.matrixOutputIndex
                )
                HStack {
                    Text("Target")
                    Slider(value: profileDoubleBinding(\.targetLevelDBSPL), in: 50...100, step: 0.5)
                        .help(L("聲壓目標只用於依角色配對電平；LFE 格式的 +10 dB 不會自動當成喇叭 trim。絕對 dB SPL 需要校準過的量測麥克風／鏈路。",
                                "Target SPL is used only for matching levels within each role; the +10 dB LFE format gain is never converted into speaker trim. Absolute dB SPL requires a calibrated measurement mic/chain.",
                                language: appLanguage))
                    Text("\(calibration.activeProfile.targetLevelDBSPL, specifier: "%.1f") dB SPL")
                        .monospacedDigit()
                        .frame(width: 92, alignment: .trailing)
                    Button(L("依角色配對", "Match by Role", language: appLanguage)) { matchLevelsToQuietest() }
                        .disabled(levelMatchEligibleCount < 2)
                        .help(L("依已量測的聲壓／相對電平，在相同聲道角色內只衰減較大聲的輸出；不會 boost 較小聲的喇叭或更動 Matrix gain。",
                                "Attenuates louder outputs within each channel role based on measured SPL/relative levels; never boosts quieter speakers or alters Matrix gains.",
                                language: appLanguage))
                }
                Text(L("只允許衰減，不以數位 boost 追趕較弱輸出。LFE 的 +10 dB 格式增益不直接寫成 speaker trim。",
                       "Attenuation-only — never digitally boosts quieter outputs. The +10 dB LFE format gain is never written directly as speaker trim.",
                       language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private func timingCorrectionPanel(
        _ channel: CalibrationChannel,
        report: RawESSReanalysisReport?,
        hasSelectedSession: Bool
    ) -> some View {
        GroupBox(L("Delay／Polarity／Phase", "Delay / Polarity / Phase", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 12) {
                if let report {
                    Label(
                        "Session arrival \(report.arrivalMilliseconds, specifier: "%.3f") ms · impulse \(report.impulsePositive ? "+" : "−") · confidence \(report.timingConfidence * 100, specifier: "%.0f")%",
                        systemImage: "waveform.path.ecg"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(report.timingPhaseEligible ? Color.cyan : Color.orange)
                    .help(L("這是目前共用 session 的量測到達時間，不是滑桿上的輸出補償量。只有 timing／clock-drift gate 通過時才能當可靠依據；低信心或不合格時仍可手動調整，但請以聆聽／重新量測驗證。",
                            "Measured arrival time from the shared session, not the output delay slider below. Treat as reliable only when timing/clock-drift gates pass; manual adjustment is always allowed, verified by listening or re-measurement.",
                            language: appLanguage))
                    Text(L("量測到達時間 ≠ 目前套用 Delay。下方滑桿是實際輸出補償；改來源不會改它。",
                           "Measured arrival time ≠ applied Delay. The slider below sets actual output compensation and is unaffected by changing the measurement source.",
                           language: appLanguage))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.secondary)
                } else if hasSelectedSession {
                    Label(
                        L("目前選取的 session 尚無 reanalysis；不以舊 Profile 摘要代替。",
                          "Selected session has no reanalysis yet; legacy profile summary is not substituted.",
                          language: appLanguage),
                        systemImage: "hourglass"
                    )
                        .font(.interfaceCaption)
                        .foregroundStyle(.orange)
                } else if let legacyArrival = channel.automaticArrivalMilliseconds {
                    Label(
                        String(
                            format: L(
                                "Profile 保留舊版 arrival %.3f ms（來源未連結；不當作目前量測）",
                                "Profile retains legacy arrival %.3f ms (unlinked source; not treated as current measurement)",
                                language: appLanguage
                            ),
                            legacyArrival
                        ),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(.orange)
                    .help(L("這是舊 Profile 中沒有 session ID 的摘要，無法確認它來自哪個喇叭／位置／演算法版本。選擇共用 session 後，畫面會改顯示該 session 的重分析結果；此提醒不會改動手動 Delay。",
                            "Legacy profile summary without a session ID, so its speaker, position, and analyzer version cannot be confirmed. Selecting a shared session switches the display to its reanalysis without altering manual Delay.",
                            language: appLanguage))
                }
                HStack {
                    Text("Delay")
                    Slider(value: channelDoubleBinding(channel.id, \.delayMilliseconds), in: 0...100, step: 0.01)
                        .help(L("目前實際套用到此輸出的延遲補償，範圍 0–100 ms。它不是量到的 arrival；若自動量測信心不足，可以保留 0 ms 或手動調整，再用聆聽與驗證決定。",
                                "Actual delay compensation applied to this output (0–100 ms), separate from measured arrival. If auto-measurement confidence is low, leave at 0 ms or adjust manually and verify by listening.",
                                language: appLanguage))
                    Text("\(channel.delayMilliseconds, specifier: "%.2f") ms")
                        .monospacedDigit()
                        .frame(width: 82, alignment: .trailing)
                }
                Toggle(L("反轉 Polarity（180°）", "Invert Polarity (180°)", language: appLanguage), isOn: channelBoolBinding(channel.id, \.invertPolarity))
                    .help(L("整體訊號乘以 −1（180°）。只反轉極性，不是連續相位調整，也不能修正所有頻率上的房間抵銷。",
                            "Multiplies the signal by −1 (180°). Inverts polarity only — not continuous phase rotation, and cannot fix room cancellations across all frequencies.",
                            language: appLanguage))
                Divider()
                Toggle(
                    L("啟用無段 All-pass Phase Lag", "Enable Continuous All-Pass Phase Lag", language: appLanguage),
                    isOn: channelOptionalBoolBinding(channel.id, \.phaseAlignmentEnabled)
                )
                .help(L("在指定頻率附近調整相位而盡量不改幅度；只在參考頻率附近成立。不要把它當成全頻延遲或修復深谷的工具。",
                        "Shifts phase around the specified reference frequency with minimal magnitude change. Valid only near the reference frequency; do not use as broadband delay or to fix deep nulls.",
                        language: appLanguage))
                HStack {
                    Text(L("對準頻率", "Reference Freq", language: appLanguage))
                    TextField(
                        "Hz",
                        value: channelOptionalDoubleBinding(
                            channel.id,
                            \.phaseReferenceFrequencyHz,
                            default: defaultPhaseReferenceFrequency(channel)
                        ),
                        format: .number.precision(.fractionLength(0))
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                    .help(L("All-pass 相位參考頻率。請選 crossover 或需要對齊的頻帶；低頻角色預設 80 Hz，其餘預設 1 kHz。",
                            "All-pass phase reference frequency. Choose the crossover or target alignment band (defaults to 80 Hz for low-frequency roles, 1 kHz otherwise).",
                            language: appLanguage))
                    Text("Hz").foregroundStyle(.secondary)
                    Text("Phase lag")
                    Slider(
                        value: channelOptionalDoubleBinding(
                            channel.id,
                            \.phaseLagDegrees,
                            default: 0
                        ),
                        in: 0...179,
                        step: 0.1
                    )
                    .help(L("指定參考頻率附近的連續 phase lag，0–179°。這與 Polarity 反轉分開保存，也不改頻率響應幅度。",
                            "Continuous phase lag near the reference frequency (0–179°). Stored separately from polarity inversion and leaves magnitude response flat.",
                            language: appLanguage))
                    Text("\(phaseLagDegrees(channel), specifier: "%.1f")°")
                        .monospacedDigit()
                        .frame(width: 68, alignment: .trailing)
                }
                Text(String(
                    format: L(
                        "在 %.0f Hz 的 All-pass＋Polarity 約 %+.1f°（此值不含 Delay；完整合成見下方曲線）。",
                        "All-pass + Polarity at %.0f Hz is approx. %+.1f° (excludes Delay; see combined curve below).",
                        language: appLanguage
                    ),
                    defaultedPhaseReferenceFrequency(channel),
                    combinedPhaseDegrees(channel)
                ))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
                TextField(L("Phase／crossover 備註", "Phase / crossover notes", language: appLanguage), text: channelStringBinding(channel.id, \.notes), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...5)
            }
            .padding(8)
        }
    }

    private func responseAndEQPanel(
        _ channel: CalibrationChannel,
        measuredResponse: [CalibrationFrequencyPoint]?,
        hasSelectedSession: Bool
    ) -> some View {
        GroupBox(L("Frequency Response／人工 PEQ", "Frequency Response / Manual PEQ", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 10) {
                if let measuredResponse, !measuredResponse.isEmpty {
                    Label(
                        L("顯示共用 session 的 Raw ESS 重分析結果",
                          "Showing Raw ESS reanalysis from the shared session",
                          language: appLanguage),
                        systemImage: "link"
                    )
                        .font(.interfaceCaption2)
                        .foregroundStyle(.cyan)
                    FrequencyResponseGraph(points: measuredResponse, role: channel.role ?? .unassigned)
                        .frame(height: 300)
                } else if hasSelectedSession {
                    Text(L("所選 session 尚無重分析頻響；不顯示舊快照冒充目前量測。",
                           "Selected session has no reanalyzed frequency response yet; legacy snapshot is not shown in its place.",
                           language: appLanguage))
                        .foregroundStyle(.orange)
                } else if let legacyResponse = channel.frequencyResponse, !legacyResponse.isEmpty {
                    Label(
                        L("以下是舊 Profile 頻響快照；來源未連結，僅供參考",
                          "Legacy profile response snapshot below; unlinked source, reference only",
                          language: appLanguage),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                        .font(.interfaceCaption2)
                        .foregroundStyle(.orange)
                    FrequencyResponseGraph(points: legacyResponse, role: channel.role ?? .unassigned)
                        .frame(height: 300)
                } else {
                    Text(L("尚無可顯示的 Before 量測；已有 DRC／FIR 時請在上方按「檢查並帶入」，沒有量測時先完成此輸出的 Before 量測。",
                           "No Before measurement to display yet. If DRC/FIR exists, click \"Check & Import\" above; otherwise capture a Before measurement for this output first.",
                           language: appLanguage))
                        .foregroundStyle(.orange)
                }
                Divider()
                ForEach(channel.filters) { filter in
                    filterRow(channelID: channel.id, filter: filter)
                }
                Button { calibration.addFilter(channelID: channel.id) } label: {
                    Label(L("新增 Filter 記錄", "Add Filter Record", language: appLanguage), systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .help(L("新增離線 PEQ 設計／交換記錄。此按鈕不會建立即時 biquad，也不會改動正在播放的訊號。",
                        "Adds an offline PEQ design/exchange record. Does not create a realtime biquad or alter live playback.",
                        language: appLanguage))
                Text(L("PEQ 目前只保存／交換設計值，尚未進入 realtime playback。避免 boost 深谷；先處理跨位置都存在的寬峰。",
                       "PEQ entries are currently saved for design/exchange only and are not active in realtime playback. Avoid boosting deep nulls; address broad peaks present across multiple positions first.",
                       language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private func gateBadge(_ title: String, passed: Bool) -> some View {
        Label(title, systemImage: passed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .font(.interfaceCaption2.weight(.semibold))
            .foregroundStyle(passed ? Color.green : Color.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background((passed ? Color.green : Color.orange).opacity(0.09), in: Capsule())
    }

    private var isREWAPIAvailable: Bool {
        let status = calibration.rewConnectionStatus
        if status == L("REW API 可用", "REW API available", language: .zhHant)
            || status == L("REW API 可用", "REW API available", language: .enUS) {
            return true
        }
        let lower = status.lowercased()
        return lower.contains("rew api")
            && (lower.contains("available") || lower.contains("ready") || lower.contains("connected") || lower.contains("ok"))
            && !lower.contains("not ")
            && !lower.contains("unavail")
    }

    private var rewAndOfflineAssetsPanel: some View {
        GroupBox(L("REW／離線資料", "REW / Offline Assets", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("http://localhost:4735", text: profileStringBinding(\.rewAPIBaseURL))
                        .textFieldStyle(.roundedBorder)
                    Button(L("檢查 REW API", "Check REW API", language: appLanguage)) { calibration.checkREWAPI() }
                    Text(calibration.rewConnectionStatus)
                        .font(.interfaceCaption)
                        .foregroundStyle(isREWAPIAvailable ? .green : .secondary)
                }
                HStack {
                    Picker(L("匯入種類", "Import Type", language: appLanguage), selection: $selectedAssetKind) {
                        ForEach(offlineImportAssetKinds) { Text($0.title).tag($0) }
                    }
                    Button(L("匯入並保存副本", "Import & Save Copy", language: appLanguage)) {
                        calibration.importAsset(kind: selectedAssetKind, endpointID: selectedChannelID)
                    }
                }
                ForEach(visibleOfflineAssets) { asset in
                    HStack {
                        Image(systemName: assetIcon(asset.kind))
                        Text(asset.displayName)
                        Text(asset.kind.title)
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(role: .destructive) { calibration.removeAsset(asset) } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    Divider()
                }
            }
            .padding(8)
        }
    }

    private var roomWorkflow: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sectionHeading(
                    L("Room / 驗證工作流程", "Room / Verification Workflow", language: appLanguage),
                    detail: L("目標是可重現、可回退的人工校準，不追求單點漂亮卻脆弱的全頻自動修正。",
                              "Aim for repeatable, reversible manual calibration rather than fragile full-range auto-correction tuned to a single point.",
                              language: appLanguage)
                )
                stageNavigation(previous: .outputCorrection, next: .drcLab)
                workflowStep(
                    1,
                    L("建立基線", "Establish Baseline", language: appLanguage),
                    L("指定 UMIK-1 而非對話／唱歌麥克風；固定硬體音量、sample rate、方向、對應校正檔與主聆聽位置。",
                      "Select the UMIK-1 (not a voice/communication mic); lock hardware volume, sample rate, orientation, matching calibration file, and Main Listening Position (MLP).",
                      language: appLanguage)
                )
                workflowStep(
                    2,
                    L("逐聲道量測", "Per-Channel Measurement", language: appLanguage),
                    L("在 REW 使用相同 sweep 與 acoustic timing reference，一次只播放一個輸出，保存 .mdat。",
                      "In REW, use the same sweep and acoustic timing reference, play one output at a time, and save the .mdat project.",
                      language: appLanguage)
                )
                workflowStep(
                    3,
                    L("Level／Polarity／Delay", "Level / Polarity / Delay", language: appLanguage),
                    L("先做衰減式 level matching，再處理 polarity 與相對到達時間；重新量測驗證。",
                      "Perform attenuation-only level matching first, then align polarity and relative arrival times; re-measure to verify.",
                      language: appLanguage)
                )
                workflowStep(
                    4,
                    L("保守 EQ", "Conservative EQ", language: appLanguage),
                    L("在主位置周圍量數個點，觀察共同的寬峰；人工選擇少量 PEQ，避免修補位置敏感的深谷。",
                      "Measure several points around the MLP to identify shared broad peaks; apply a few manual PEQ cuts and avoid filling position-sensitive deep nulls.",
                      language: appLanguage)
                )
                workflowStep(
                    5,
                    L("驗證與版本化", "Verification & Versioning", language: appLanguage),
                    L("保存 before/after measurement、Profile JSON 與硬體拓撲。裝置 UID、channel 或 sample rate 不符時，不自動套用。",
                      "Archive before/after measurements, Profile JSON, and hardware topology. Profiles are never auto-applied when device UID, channel, or sample rate mismatches.",
                      language: appLanguage)
                )

                GroupBox(L("刻意保留的物理邊界", "Physical Boundaries Kept by Design", language: appLanguage)) {
                    VStack(alignment: .leading, spacing: 7) {
                        Label(
                            L("EQ 不能消除房間衰減時間、早期反射或所有座位的差異。",
                              "EQ cannot eliminate room decay time, early reflections, or seat-to-seat variation.",
                              language: appLanguage),
                            systemImage: "checkmark.shield"
                        )
                        Label(
                            L("深 acoustic null 通常不能靠 boost 修復，會先耗盡功率與單體行程。",
                              "Deep acoustic nulls generally cannot be fixed with boost without exhausting amplifier power and driver excursion.",
                              language: appLanguage),
                            systemImage: "checkmark.shield"
                        )
                        Label(
                            L("跨獨立裝置的時鐘漂移不是一次 delay 數值能解決。",
                              "Clock drift across independent audio devices cannot be fixed with a static delay value.",
                              language: appLanguage),
                            systemImage: "checkmark.shield"
                        )
                        Label(
                            L("絕對 dB SPL 需要校準麥克風／聲級參考；否則只做相對匹配。",
                              "Absolute dB SPL requires a calibrated microphone or SPL reference; otherwise use relative matching only.",
                              language: appLanguage),
                            systemImage: "checkmark.shield"
                        )
                    }
                    .padding(8)
                }
            }
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
        }
    }

    private var channelSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("OUTPUT CHANNELS")
                    .font(.interfaceCaption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle(L("顯示閒置", "Show Unrouted", language: appLanguage), isOn: $showUnroutedCalibrationChannels)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help(L("顯示 Matrix 中完全沒有 routing 的輸出", "Show outputs with no routing in Matrix", language: appLanguage))
                Button { syncEndpoints() } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                    .buttonStyle(.borderless)
                    .help(L("同步目前 Matrix 硬體輸出", "Sync current Matrix hardware outputs", language: appLanguage))
            }
            .padding(12)
            Divider()
            List(selection: $selectedChannelID) {
                ForEach(visibleCalibrationChannels) { channel in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(channel.channelName)
                            Text("\(channel.deviceName) · \(Int(channel.endpoint.sampleRate / 1_000)) kHz")
                                .font(.interfaceCaption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        roleBadge(channel.role ?? .unassigned)
                    }
                    .tag(Optional(channel.id))
                }
            }
            .disabled(essImportPending)
            if visibleCalibrationChannels.isEmpty {
                Text(!showUnroutedCalibrationChannels
                     ? L("目前沒有具 Matrix routing 的輸出聲道。", "No output channels currently routed in Matrix.", language: appLanguage)
                     : L("先在 Matrix 選取硬體輸出，再按同步。", "Select hardware outputs in Matrix first, then click Sync.", language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
        }
        .frame(minWidth: 230, idealWidth: 270, maxWidth: 320)
    }

    private func automaticSweepPanel(
        title: String,
        selectedOnly: Bool,
        applyTimingRecommendations: Bool
    ) -> some View {
        let availableTargets = applyTimingRecommendations
            ? fullRangeCalibrationTargets
            : frequencySweepTargets
        let targets = selectedOnly
            ? availableTargets.filter { $0.channelID == selectedChannel?.id }
            : availableTargets
        let sweepBands = Array(Set(targets.map {
            "\($0.role.shortLabel) \($0.role.measurementSweepBand(sampleRate: router.configuration.sampleRate).displayLabel)"
        })).sorted()
        let minimumTimingDuration = applyTimingRecommendations
            && targets.contains(where: { $0.role.isLowFrequency }) ? 4.0 : 2.0
        return GroupBox(title) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    if applyTimingRecommendations {
                        Picker("Reference", selection: $sweepReferenceChannelID) {
                            Text(L("自動選擇 Front L／第一個全頻", "Auto-select Front L / first full-range", language: appLanguage)).tag(Optional<String>.none)
                            ForEach(targets, id: \.channelID) { target in
                                Text(target.displayName).tag(Optional(target.channelID))
                            }
                        }
                        .frame(maxWidth: 360)
                    }
                    Stepper(
                        L("延遲 \(sweepStartDelaySeconds) 秒", "Delay \(sweepStartDelaySeconds) s", language: appLanguage),
                        value: $sweepStartDelaySeconds,
                        in: 0...120,
                        step: 5
                    )
                    .frame(width: 150)
                }
                HStack(spacing: 12) {
                    Text("Sweep level")
                    Slider(value: $sweepSignalDBFS, in: -50 ... -18, step: 1)
                        .frame(maxWidth: 240)
                    Text("\(sweepSignalDBFS, specifier: "%.0f") dBFS")
                        .monospacedDigit()
                        .frame(width: 72, alignment: .trailing)
                    Picker("Duration", selection: $sweepDurationSeconds) {
                        ForEach([1.0, 2.0, 3.0, 4.0], id: \.self) { value in
                            Text(value < 2
                                ? L("1 秒（僅 magnitude）", "1 s (magnitude only)", language: appLanguage)
                                : String(format: L("%.0f 秒", "%.0f s", language: appLanguage), value))
                                .tag(value)
                        }
                    }
                    .frame(width: 175)
                }
                if !sweepBands.isEmpty {
                    Label(
                        L("實際掃頻：\(sweepBands.joined(separator: " · "))",
                          "Active sweep bands: \(sweepBands.joined(separator: " · "))",
                          language: appLanguage),
                        systemImage: "scope"
                    )
                    .font(.interfaceCaption.weight(.semibold))
                    .foregroundStyle(.cyan)
                }
                HStack {
                    if calibration.isSweepCalibrationActive {
                        Button(role: .destructive) {
                            calibration.cancelSweepCalibration(router: router)
                        } label: {
                            Label(L("立即停止掃頻", "Stop Sweep Now", language: appLanguage), systemImage: "stop.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else {
                        Button {
                            calibration.startSweepCalibration(
                                router: router,
                                targets: targets,
                                referenceChannelID: sweepReferenceChannelID,
                                delaySeconds: sweepStartDelaySeconds,
                                signalLevelDBFS: sweepSignalDBFS,
                                durationSeconds: sweepDurationSeconds,
                                applyTimingRecommendations: applyTimingRecommendations
                            )
                        } label: {
                            Label(
                                selectedOnly
                                    ? L("掃描所選 Output", "Sweep Selected Output", language: appLanguage)
                                    : L("開始全自動量測 \(targets.count) 個聲道",
                                        "Start Auto Measurement (\(targets.count) ch)",
                                        language: appLanguage),
                                systemImage: "waveform.path.ecg"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            targets.isEmpty
                                || calibration.isAnyCalibrationActive
                                || (applyTimingRecommendations
                                    && sweepDurationSeconds < minimumTimingDuration)
                        )
                    }
                    if calibration.sweepCalibrationPhase != .idle,
                       !calibration.isSweepCalibrationActive {
                        Button(L("清除狀態", "Clear Status", language: appLanguage)) { calibration.resetSweepCalibrationStatus() }
                    }
                }
                ProgressView(value: calibration.sweepCalibrationProgress)
                Text(calibration.sweepCalibrationPhase.label)
                    .font(.interfaceCallout.weight(.medium))
                    .foregroundStyle(sweepCalibrationPhaseColor)
                Text(applyTimingRecommendations
                     ? L("只處理全頻 output；每個 output 會播放寬頻同步 pilot、log sweep、再播放一次 pilot。Timing／phase 至少選 2 秒，LFE／SUB 使用下一區的專用流程。",
                         "Full-range outputs only; each output plays a broadband sync pilot, a log sweep, and a trailing pilot. Choose at least 2 s for timing/phase; use the dedicated section below for LFE/SUB.",
                         language: appLanguage)
                     : L("每次會在 sweep 前後播放短同步 pilot，並依角色限制頻帶。只更新所選 output 的 frequency response／impulse，不覆寫手動 delay、polarity 或 phase；1 秒可做 magnitude，但不足以解鎖可靠 timing／phase。",
                         "Plays short sync pilots before and after the sweep, band-limited by channel role. Updates only the selected output's frequency response/impulse without overwriting manual delay, polarity, or phase; 1 s works for magnitude but is too short for reliable timing/phase.",
                         language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
        .onAppear {
            if applyTimingRecommendations,
               sweepDurationSeconds < minimumTimingDuration {
                sweepDurationSeconds = minimumTimingDuration
            }
        }
    }

    private func calibrationCard(
        title: String,
        icon: String,
        detail: String,
        status: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: icon)
                    .font(.interfaceHeadline)
                Text(detail)
                    .font(.interfaceCallout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 2)
                Text(status)
                    .font(.interfaceCaption.weight(.semibold))
                    .foregroundStyle(.cyan)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 140, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private func filterRow(channelID: String, filter: CalibrationFilter) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: filterBoolBinding(channelID, filter.id, \.isEnabled))
                .labelsHidden()
            Picker("Type", selection: filterKindBinding(channelID, filter.id)) {
                ForEach(CalibrationFilterKind.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 110)
            TextField("Hz", value: filterDoubleBinding(channelID, filter.id, \.frequencyHz), format: .number)
                .frame(width: 80)
            Text("Hz")
            TextField("dB", value: filterDoubleBinding(channelID, filter.id, \.gainDB), format: .number.precision(.fractionLength(1)))
                .frame(width: 70)
            Text("dB")
            TextField("Q", value: filterDoubleBinding(channelID, filter.id, \.q), format: .number.precision(.fractionLength(2)))
                .frame(width: 65)
            Text("Q")
            Button(role: .destructive) { calibration.removeFilter(channelID: channelID, filterID: filter.id) } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
        }
        .textFieldStyle(.roundedBorder)
    }

    private func sectionHeading(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.interfaceTitle2.weight(.semibold))
            Text(detail).font(.interfaceCallout).foregroundStyle(.secondary)
        }
    }

    private func stageNavigation(
        previous: CalibrationSection,
        next: CalibrationSection
    ) -> some View {
        HStack {
            Button {
                section = previous
            } label: {
                Label(previous.title(language: appLanguage), systemImage: "chevron.left")
            }
            Spacer()
            Text(L("依序：設定 → 量測 → 輸出校正 → 驗證",
                   "Order: Setup → Measure → Output Correction → Verify",
                   language: appLanguage))
                .font(.interfaceCaption)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                section = next
            } label: {
                Label(next.title(language: appLanguage), systemImage: "chevron.right")
                    .labelStyle(.titleAndIcon)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var setupRequiredBanner: some View {
        HStack {
            Label(
                L("初始設定尚未完成；量測按鈕可能無法啟用。",
                  "Initial setup is incomplete; measurement buttons may remain disabled.",
                  language: appLanguage),
                systemImage: "exclamationmark.triangle.fill"
            )
                .foregroundStyle(.orange)
            Spacer()
            Button(L("回到設定", "Back to Setup", language: appLanguage)) { section = .setup }
        }
        .font(.interfaceCallout)
        .padding(10)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private func warningBox(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.interfaceCallout)
            .foregroundStyle(.orange)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func workflowStep(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.interfaceHeadline.monospacedDigit())
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(0.18), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.interfaceHeadline)
                Text(detail).foregroundStyle(.secondary)
            }
        }
    }

    private var emptyChannelHint: some View {
        ContentUnavailableView(
            L("沒有輸出聲道", "No Output Channels", language: appLanguage),
            systemImage: "speaker.slash",
            description: Text(L("先在 Matrix 選取硬體輸出，再回到這裡同步。",
                                "Select hardware outputs in Matrix first, then return here to sync.",
                                language: appLanguage))
        )
    }

    private var selectedChannel: CalibrationChannel? {
        let id = selectedChannelID ?? visibleCalibrationChannels.first?.id
        return visibleCalibrationChannels.first(where: { $0.id == id })
            ?? visibleCalibrationChannels.first
    }

    private func measurementSpeakerID(for channel: CalibrationChannel) -> PhysicalSpeakerID? {
        if let directID = channel.physicalSpeakerID,
           calibration.workspace.physicalSpeakers.contains(where: { $0.id == directID }) {
            return directID
        }
        let binding = PhysicalSpeakerEndpointBinding(
            deviceUID: channel.endpoint.deviceUID,
            channel: channel.endpoint.channel
        )
        let assigned = calibration.workspace.physicalSpeakers.filter {
            $0.endpointBinding == binding
        }
        if assigned.count == 1 { return assigned[0].id }

        let measuredIDs = Set(calibration.workspace.measurementSessions.compactMap { session -> PhysicalSpeakerID? in
            guard session.endpointBinding == binding,
                  abs(session.sampleRate - channel.endpoint.sampleRate) < 0.5,
                  session.appliedFIRFilterID == nil else { return nil }
            return session.physicalSpeakerID
        })
        return measuredIDs.count == 1 ? measuredIDs.first : nil
    }

    private func measurementSessions(for channel: CalibrationChannel) -> [MeasurementProvenance] {
        guard let speakerID = measurementSpeakerID(for: channel) else { return [] }
        let binding = PhysicalSpeakerEndpointBinding(
            deviceUID: channel.endpoint.deviceUID,
            channel: channel.endpoint.channel
        )
        return calibration.workspace.measurementSessions
            .filter {
                $0.physicalSpeakerID == speakerID
                    && $0.endpointBinding == binding
                    && abs($0.sampleRate - channel.endpoint.sampleRate) < 0.5
                    && $0.appliedFIRFilterID == nil
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func measurementProfileWarnings(
        for session: MeasurementProvenance
    ) -> [String] {
        let profile = calibration.activeProfile
        var reasons: [String] = []
        if let uid = profile.measurementInputDeviceUID, uid != session.microphoneInputDeviceUID {
            reasons.append(L("量測輸入裝置不同", "Different measurement input device", language: appLanguage))
        } else if profile.measurementInputDeviceUID == nil {
            reasons.append(L("Profile 未指定量測輸入", "Profile has no measurement input assigned", language: appLanguage))
        }
        if let orientation = profile.microphoneOrientation,
           orientation != session.microphoneOrientation {
            reasons.append(L("麥克風方向不同", "Different microphone orientation", language: appLanguage))
        } else if profile.microphoneOrientation == nil {
            reasons.append(L("Profile 未指定麥克風方向", "Profile has no microphone orientation assigned", language: appLanguage))
        }
        let expectedCalibrationID: UUID? = {
            guard let orientation = profile.microphoneOrientation else { return nil }
            return orientation == .onAxis
                ? profile.regularCalibrationAssetID
                : profile.ninetyDegreeCalibrationAssetID
        }()
        if let expectedCalibrationID,
           expectedCalibrationID != session.microphoneCalibrationAssetID {
            reasons.append(L("麥克風校正檔不同", "Different microphone calibration file", language: appLanguage))
        } else if expectedCalibrationID == nil {
            reasons.append(L("Profile 未指定麥克風校正檔", "Profile has no microphone calibration file assigned", language: appLanguage))
        }
        if let positionID = profile.measurementPositionID,
           positionID != session.measurementPositionID {
            reasons.append(L("聆聽位置不同", "Different listening position", language: appLanguage))
        } else if profile.measurementPositionID == nil,
                  let mainPosition = calibration.workspace.measurementPositions.first(where: {
                      $0.kind == .mainListeningPosition
                  }),
                  mainPosition.id != session.measurementPositionID {
            reasons.append(L("不是目前主要聆聽位置", "Not the current Main Listening Position (MLP)", language: appLanguage))
        } else if profile.measurementPositionID == nil,
                  !calibration.workspace.measurementPositions.contains(where: {
                      $0.kind == .mainListeningPosition
                  }) {
            reasons.append(L("Profile 未指定量測位置", "Profile has no measurement position assigned", language: appLanguage))
        }
        return reasons
    }

    private func outputCorrectionMeasurementContext(
        for channel: CalibrationChannel
    ) -> OutputCorrectionMeasurementContext {
        let speakerID = measurementSpeakerID(for: channel)
        let candidates = measurementSessions(for: channel)
        let eligibleIDs = calibration.drcMagnitudeEligibleMeasurementSessionIDs
        let sources = drcMeasurementSources(for: channel)
        let compatibleIDs = Set(candidates.filter {
            measurementProfileWarnings(for: $0).isEmpty
        }.map(\.id))
        let selected = speakerID.flatMap { speakerID -> MeasurementProvenance? in
            if channel.essMeasurementSourceIsManual == true && sources.isEmpty { return nil }
            return OutputCorrectionMeasurement.resolve(
                speakerID: speakerID,
                endpoint: .init(deviceUID: channel.endpoint.deviceUID, channel: channel.endpoint.channel),
                sampleRate: channel.endpoint.sampleRate,
                sessions: calibration.workspace.measurementSessions,
                preferredSessionIDs: sources.map(\.id),
                compatibleSessionIDs: compatibleIDs
            )
        }
        let report = selected.flatMap { calibration.rawESSReanalysisReports[$0.id] }
        let mismatch = selected.map(measurementProfileWarnings(for:)) ?? []
        let timingEligibleIDs = calibration.timingPhaseEligibleMeasurementSessionIDs
        let sourceLabel = selected.flatMap { session in sources.first { $0.id == session.id }?.label }
            ?? L("最新符合設定的 Before 量測", "Latest matching Before measurement", language: appLanguage)
        let missingBankSource = measurementBankLane(for: channel).map {
            $0.lane.filterID != nil && bankMeasurementSource(for: channel) == nil
        } ?? false
        let reason: String?
        if missingBankSource {
            reason = L("已接入 Bank 的 FIR 來源資料缺失；請還原該 FIR 的量測資料後再帶入。",
                       "Source measurement for the staged bank FIR is missing; restore that FIR's measurement data before importing.",
                       language: appLanguage)
        } else if selected == nil {
            reason = L("目前 DRC 來源不符合此輸出，或尚無合格 Before 量測；請查看量測證據。",
                       "Current DRC source does not match this output, or no eligible Before measurement exists; inspect measurement evidence.",
                       language: appLanguage)
        } else if !mismatch.isEmpty {
            reason = L("來源與目前量測設定不同，請先核對設定；已暫停一鍵帶入。",
                       "Source differs from current measurement settings; review settings first — one-click import is paused.",
                       language: appLanguage)
        } else if report?.passed != true || selected.map({ !eligibleIDs.contains($0.id) }) == true {
            reason = L("此來源尚未通過 Raw／幅頻重複性檢查；請重新分析或量測。",
                       "This source has not passed Raw/magnitude repeatability checks; reanalyze or re-measure.",
                       language: appLanguage)
        } else {
            reason = nil
        }
        return OutputCorrectionMeasurementContext(
            speakerID: speakerID,
            candidates: candidates,
            selected: selected,
            report: report,
            profileMismatchReasons: mismatch,
            magnitudeEligible: selected.map { eligibleIDs.contains($0.id) } ?? false,
            timingEligible: selected.map { timingEligibleIDs.contains($0.id) } ?? false,
            magnitudeEligibleSessionIDs: eligibleIDs,
            timingEligibleSessionIDs: timingEligibleIDs,
            sourceDescription: selected.map {
                L("來源：\(sourceLabel) · \(measurementSessionTitle($0))",
                  "Source: \(sourceLabel) · \(measurementSessionTitle($0))",
                  language: appLanguage)
            } ?? L("等待此輸出的 DRC 量測來源",
                   "Waiting for DRC measurement source for this output",
                   language: appLanguage),
            blockingReason: reason,
            canCheckAndImport: selected != nil && mismatch.isEmpty && !missingBankSource
        )
    }

    private func measurementBankLane(for channel: CalibrationChannel) -> FIRPlaybackLaneDeployment? {
        let speakerID = measurementSpeakerID(for: channel)
        return audioController.stagedFIRPlaybackDeployment?.lanes.first {
            $0.lane.speakerID == speakerID
                && $0.lane.endpointBinding.deviceUID == channel.endpoint.deviceUID
                && $0.lane.endpointBinding.channel == channel.endpoint.channel
        }
    }

    private func bankMeasurementSource(for channel: CalibrationChannel) -> MeasurementSessionID? {
        guard let lane = measurementBankLane(for: channel), let filterID = lane.lane.filterID,
              let filter = calibration.workspace.firFilters.first(where: {
                  $0.id == filterID && $0.physicalSpeakerID == lane.lane.speakerID
                      && $0.endpointBinding == lane.lane.endpointBinding
                      && abs($0.sampleRate - channel.endpoint.sampleRate) < 0.5
              }) else { return nil }
        return filter.measurementSessionID
    }

    private func drcMeasurementSources(for channel: CalibrationChannel) -> [(id: MeasurementSessionID, label: String)] {
        guard let speakerID = measurementSpeakerID(for: channel) else { return [] }
        if channel.essMeasurementSourceIsManual == true {
            return (channel.essMeasurementSourceSessionID
                ?? drcWorkspace.linkedMeasurementSessionID(for: speakerID)).map {
                    [(id: $0, label: L("手動固定的歷史量測", "Manually pinned historical measurement", language: appLanguage))]
                } ?? []
        }
        var sources: [(id: MeasurementSessionID, label: String)] = []
        if let id = bankMeasurementSource(for: channel) {
            sources.append((id, L("已接入／已 Stage Bank 的 FIR 設計量測", "Staged/active bank FIR design measurement", language: appLanguage)))
        }
        if drcWorkspace.drcSolverSpeakerID == speakerID, let id = drcWorkspace.drcSolverSessionID {
            sources.append((id, L("目前 DRC 設計使用的量測", "Active DRC design measurement", language: appLanguage)))
        }
        let filters = calibration.workspace.firFilters.filter {
            $0.trialRunID == nil && $0.physicalSpeakerID == speakerID && $0.sourceCampaignID == nil
                && !$0.isValidationFixture
                && $0.endpointBinding.deviceUID == channel.endpoint.deviceUID
                && $0.endpointBinding.channel == channel.endpoint.channel
                && abs($0.sampleRate - channel.endpoint.sampleRate) < 0.5
        }.sorted { $0.createdAt > $1.createdAt }
        if let selected = filters.first(where: { $0.id == drcWorkspace.singlePointPlaybackFilterID }) {
            sources.append((selected.measurementSessionID, L("目前選取的播放 FIR 設計量測", "Selected playback FIR design measurement", language: appLanguage)))
        } else if let filter = filters.first {
            sources.append((filter.measurementSessionID, L("最近保存的單點 FIR 設計量測", "Most recent saved Single-Point FIR design measurement", language: appLanguage)))
        }
        if let id = drcWorkspace.linkedMeasurementSessionID(for: speakerID) {
            sources.append((id, L("DRC 共用量測", "Shared DRC measurement", language: appLanguage)))
        }
        if let id = channel.essMeasurementSourceSessionID {
            sources.append((id, L("已保存的共用量測", "Saved shared measurement", language: appLanguage)))
        }
        return sources
    }

    private var outputMeasurementSelectionSignature: String {
        guard section == .outputCorrection, let channel = selectedChannel else { return section.rawValue }
        let session = outputCorrectionMeasurementContext(for: channel).selected?.id.rawValue ?? "none"
        return "\(calibration.activeProfile.id):\(channel.id):\(session):\(channel.essMeasurementSourceIsManual == true)"
    }

    private func linkExistingMeasurementForOutput(_ channel: CalibrationChannel) {
        guard let speakerID = measurementSpeakerID(for: channel) else { return }
        drcWorkspace.focusMeasurementSpeaker(speakerID)
        if let session = outputCorrectionMeasurementContext(for: channel).selected {
            if drcWorkspace.linkedMeasurementSessionID(for: speakerID) != session.id {
                drcWorkspace.linkMeasurementSession(session.id, to: speakerID)
            }
            if channel.essMeasurementSourceSessionID != session.id {
                calibration.updateChannel(id: channel.id) { $0.essMeasurementSourceSessionID = session.id }
            }
        }
    }

    private func importDRCMeasurement(for channel: CalibrationChannel) {
        guard !calibration.isAnyCalibrationActive, !essImportPending,
              let current = calibration.activeProfile.channels.first(where: { $0.id == channel.id }) else { return }
        guard measurementBankIsStableForImport() else { return }
        let context = outputCorrectionMeasurementContext(for: current)
        guard let session = context.selected, context.canCheckAndImport else {
            calibration.lastError = L("目前 DRC／Bank 的量測來源與此輸出設定不符。",
                                      "Current DRC/Bank measurement source does not match this output's configuration.",
                                      language: appLanguage)
            return
        }
        let resetTiming = timingResetRequested(current.id)
        if context.report?.passed != true || !context.magnitudeEligible {
            let profileID = calibration.activeProfile.id
            essImportPending = true
            calibration.evaluateRawESSRepeatability(containing: session.id) { passed in
                essImportPending = false
                guard passed else {
                    let detail = ESSRepeatabilityAnalyzer.groupID(for: session).flatMap {
                        calibration.rawESSRepeatabilityErrors[$0]
                    } ?? L("Raw／幅頻重複性未通過，或這份 Bank 來源已不是最新同條件證據。",
                           "Raw/magnitude repeatability did not pass, or this bank source is no longer the latest same-condition evidence.",
                           language: appLanguage)
                    calibration.lastError = L("未帶入量測：\(detail)", "Measurement not imported: \(detail)", language: appLanguage)
                    return
                }
                guard calibration.activeProfile.id == profileID,
                      let refreshed = calibration.activeProfile.channels.first(where: { $0.id == current.id }),
                      selectedChannel?.id == current.id,
                      outputCorrectionMeasurementContext(for: refreshed).selected?.id == session.id else {
                    calibration.lastError = L("檢查期間 Profile 或 Bank／DRC 來源已改變，請重新按下帶入。",
                                              "Profile or Bank/DRC source changed during verification; please click import again.",
                                              language: appLanguage)
                    return
                }
                performDRCMeasurementImport(for: refreshed, resetTiming: resetTiming)
            }
            return
        }
        performDRCMeasurementImport(for: current, resetTiming: resetTiming)
    }

    private func performDRCMeasurementImport(for current: CalibrationChannel, resetTiming: Bool) {
        guard !calibration.isAnyCalibrationActive else { return }
        guard measurementBankIsStableForImport() else { return }
        let context = outputCorrectionMeasurementContext(for: current)
        guard let speakerID = context.speakerID, let session = context.selected,
              let report = context.report, context.blockingReason == nil,
              let imported = OutputCorrectionMeasurement.importing(
                into: current, speakerID: speakerID, session: session, report: report,
                magnitudeEligible: context.magnitudeEligible,
                profileCompatible: context.profileMismatchReasons.isEmpty,
                resetTiming: resetTiming
              ) else {
            calibration.lastError = L("量測來源或品質已改變，請核對目前 DRC／Bank 的來源。",
                                      "Measurement source or quality changed; verify the current DRC/Bank source.",
                                      language: appLanguage)
            return
        }
        essImportUndo = current
        essImportUndoProfileID = calibration.activeProfile.id
        essImportUndoResetTiming = resetTiming
        essImportMessageChannelID = current.id
        calibration.updateChannel(id: current.id) { $0 = imported }
        timingResetIntent = nil
        drcWorkspace.linkMeasurementSession(session.id, to: speakerID)
        essImportMessage = resetTiming
            ? L("已帶入 DRC 量測並清除舊補償；尚未自動校準 Timing。FIR bank 與音量保持原值。",
                "Imported DRC measurement and cleared old compensation; Timing was not auto-calibrated. FIR bank and levels remain unchanged.",
                language: appLanguage)
            : L("已帶入同一份 DRC 量測；保留手動 Timing／Phase 與音量，FIR pre-trim 沒有再次扣除。",
                "Imported the shared DRC measurement; manual Timing/Phase and levels were preserved, and FIR pre-trim was not deducted again.",
                language: appLanguage)
    }

    private func measurementBankIsStableForImport() -> Bool {
        let state = audioController.playbackFIRHotSwapDiagnostics.state
        guard state == .stable || state == .unavailable else {
            calibration.lastError = L("FIR Bank 正在切換（\(state.label)）；請等切換完成再帶入量測。",
                                      "FIR bank transition in progress (\(state.label)); wait until complete before importing.",
                                      language: appLanguage)
            return false
        }
        return true
    }

    private func measurementGainOwnershipPanel(_ channel: CalibrationChannel) -> some View {
        DisclosureGroup(L("目前 Bank 與 Headroom 分工", "Current Bank & Headroom Ownership", language: appLanguage)) {
            VStack(alignment: .leading, spacing: 5) {
                if let lane = measurementBankLane(for: channel) {
                    let trim = lane.lane.mode == .correction ? lane.lane.headroomTrimDB : 0
                    let bankShortID = audioController.stagedFIRPlaybackDeployment.map { String($0.id.uuidString.prefix(8)) } ?? "—"
                    let firShortID = lane.lane.filterID.map { String($0.rawValue.prefix(8)) } ?? L("無 FIR", "No FIR", language: appLanguage)
                    Text("Bank \(bankShortID) · FIR \(firShortID)")
                    Text(String(
                        format: L(
                            "Bank 配置的 FIR pre-trim：%+.2f dB（FIR 路徑由 lane 套用一次）",
                            "Bank FIR pre-trim: %+.2f dB (applied once per lane in the FIR path)",
                            language: appLanguage
                        ),
                        trim
                    ))
                } else {
                    Text(L("此輸出尚無已接入／已 Stage 的 FIR lane。",
                           "No active/staged FIR lane on this output yet.",
                           language: appLanguage))
                }
                Text(String(
                    format: L(
                        "Router Master：%+.1f dB · 喇叭 Level Trim：%+.1f dB",
                        "Router Master: %+.1f dB · Speaker Level Trim: %+.1f dB",
                        language: appLanguage
                    ),
                    router.masterAttenuationDB,
                    channel.levelTrimDB
                ))
                Text(L("Level Trim 用於喇叭音量配對，FIR pre-trim 用於濾波增益保護。本次帶入沿用目前 bank，不改 Master、不另加 pre-trim，也不依 ESS 頻響推算 SPL。",
                       "Level Trim handles speaker level matching, while FIR pre-trim provides filter gain headroom protection. Importing keeps the current bank, leaves Master and pre-trim untouched, and never derives SPL from ESS response.",
                       language: appLanguage))
            }
            .font(.interfaceCaption2).foregroundStyle(.secondary).padding(.top, 5)
        }
        .font(.interfaceCaption)
        .help(L("Bank 的共同 headroom 數值用來描述有效 Master／等響度參考；實際 FIR 增益在各 lane 只處理一次。現有 Level 配對衰減有不同用途，不能直接當成重複 headroom 刪除。",
                "The bank's shared headroom figure describes effective Master and Equal-Loudness reference; actual FIR gain is applied once per lane. Existing level-matching attenuation serves a different purpose and must not be removed as duplicate headroom.",
                language: appLanguage))
    }

    private func measurementSessionBinding(
        speakerID: PhysicalSpeakerID,
        candidates: [MeasurementProvenance]
    ) -> Binding<MeasurementSessionID?> {
        Binding(
            get: { selectedChannel?.essMeasurementSourceSessionID ?? drcWorkspace.linkedMeasurementSessionID(for: speakerID) },
            set: { id in
                guard let id, candidates.contains(where: { $0.id == id }) else {
                    drcWorkspace.clearLinkedMeasurementSession(for: speakerID)
                    if let channel = selectedChannel {
                        calibration.updateChannel(id: channel.id) { $0.essMeasurementSourceSessionID = nil }
                    }
                    return
                }
                drcWorkspace.linkMeasurementSession(id, to: speakerID)
                if let channel = selectedChannel {
                    calibration.updateChannel(id: channel.id) {
                        $0.essMeasurementSourceSessionID = id
                        $0.essMeasurementSourceIsManual = true
                    }
                }
            }
        )
    }

    private func measurementSessionTitle(_ session: MeasurementProvenance) -> String {
        let position = calibration.workspace.measurementPositions
            .first(where: { $0.id == session.measurementPositionID })?.name
            ?? L("位置未命名", "Unnamed Position", language: appLanguage)
        return "\(position) · \(Int(session.sampleRate.rounded())) Hz · \(session.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(session.id.rawValue.prefix(6))"
    }

    private var measuredLevelCount: Int {
        calibration.activeProfile.channels.filter {
            $0.isIncluded
                && ($0.measuredLevelDBSPL != nil || $0.automaticRelativeLevelDBFS != nil)
                && (routedEndpointIDs.contains($0.id) || $0.inclusionIsManual == true)
        }.count
    }

    private var adjustedTimingCount: Int {
        calibration.activeProfile.channels.filter {
            $0.delayMilliseconds > 0 || $0.invertPolarity || $0.phaseAlignmentEnabled == true
        }.count
    }

    private var timingMeasurementCount: Int {
        calibration.activeProfile.channels.filter {
            $0.isIncluded
                && $0.automaticArrivalMilliseconds != nil
                && (routedEndpointIDs.contains($0.id) || $0.inclusionIsManual == true)
        }.count
    }

    private var frequencyResponseCount: Int {
        calibration.activeProfile.channels.filter { !($0.frequencyResponse ?? []).isEmpty }.count
    }

    private var endpointCandidates: [CalibrationEndpointCandidate] {
        var result: [CalibrationEndpointCandidate] = []
        var matrixOutput = 0
        for uid in router.configuration.selectedOutputDeviceUIDs {
            guard let device = router.catalog.devices.first(where: { $0.uid == uid }) else { continue }
            guard device.outputChannelCount > 0 else { continue }
            for channel in 1...device.outputChannelCount {
                result.append(CalibrationEndpointCandidate(
                    endpoint: CalibrationEndpointID(
                        deviceUID: uid,
                        channel: channel,
                        sampleRate: router.configuration.sampleRate
                    ),
                    deviceName: device.name,
                    channelName: "Out \(channel)",
                    isRouted: isMatrixOutputRouted(matrixOutput),
                    matrixOutputIndex: matrixOutput
                ))
                matrixOutput += 1
            }
        }
        return result
    }

    private var routedEndpointIDs: Set<String> {
        Set(endpointCandidates.filter(\.isRouted).map { $0.endpoint.id })
    }

    private func isMatrixOutputRouted(_ output: Int) -> Bool {
        let inputCount = router.configuration.matrixInputCount
        let rowStart = output * inputCount
        let rowEnd = min(rowStart + inputCount, router.configuration.matrixGains.count)
        return rowStart < rowEnd
            && router.configuration.matrixGains[rowStart..<rowEnd].contains { abs($0) > 0.000_001 }
    }

    private var visibleCalibrationChannels: [CalibrationChannel] {
        let channels = calibration.activeProfile.channels
        guard !showUnroutedCalibrationChannels else { return channels }
        return channels.filter { routedEndpointIDs.contains($0.id) }
    }

    private var unroutedProfileChannelCount: Int {
        calibration.activeProfile.channels.filter { !routedEndpointIDs.contains($0.id) }.count
    }

    private var unassignedRoutedChannelCount: Int {
        calibration.activeProfile.channels.filter {
            $0.isIncluded
                && routedEndpointIDs.contains($0.id)
                && ($0.role ?? .unassigned) == .unassigned
        }.count
    }

    private var levelMatchEligibleCount: Int {
        calibration.activeProfile.channels.filter {
            $0.isIncluded
                && ($0.measuredLevelDBSPL != nil || $0.automaticRelativeLevelDBFS != nil)
                && (routedEndpointIDs.contains($0.id) || $0.inclusionIsManual == true)
                && ($0.role ?? .unassigned) != .unassigned
        }.count
    }

    private var levelCalibrationTargets: [LevelCalibrationTarget] {
        let channelsByID = Dictionary(
            uniqueKeysWithValues: calibration.activeProfile.channels.map { ($0.id, $0) }
        )
        return endpointCandidates.compactMap { candidate in
            guard let channel = channelsByID[candidate.endpoint.id],
                  channel.isIncluded else { return nil }
            guard candidate.isRouted || channel.inclusionIsManual == true else { return nil }
            let role = channel.role ?? .unassigned
            guard role != .unassigned else { return nil }
            return LevelCalibrationTarget(
                channelID: channel.id,
                displayName: "\(role.shortLabel) · \(channel.deviceName) · \(channel.channelName)",
                outputIndex: candidate.matrixOutputIndex,
                role: role
            )
        }
    }

    private var fullRangeCalibrationTargets: [LevelCalibrationTarget] {
        levelCalibrationTargets.filter {
            $0.role.automaticMeasurementPath == .standardFullRange
        }
    }

    private var routedESSBatchTargets: [LevelCalibrationTarget] {
        levelCalibrationTargets.filter { target in
            guard routedEndpointIDs.contains(target.channelID),
                  let channel = calibration.activeProfile.channels.first(where: { $0.id == target.channelID }),
                  let speakerID = channel.physicalSpeakerID else { return false }
            return calibration.workspace.physicalSpeakers.contains {
                $0.id == speakerID && $0.endpointBinding?.deviceUID == channel.endpoint.deviceUID
                    && $0.endpointBinding?.channel == channel.endpoint.channel
            }
        }
    }

    private var lowFrequencyCalibrationTargets: [LevelCalibrationTarget] {
        levelCalibrationTargets.filter {
            $0.role.automaticMeasurementPath == .dedicatedLowFrequency
        }
    }

    private var fullRangeTimingReferenceChannels: [CalibrationChannel] {
        calibration.activeProfile.channels.filter { channel in
            let role = channel.role ?? .unassigned
            return channel.isIncluded
                && routedEndpointIDs.contains(channel.id)
                && role != .unassigned
                && !role.isLowFrequency
                && channel.automaticESSMeasurementSessionID == nil
                && channel.automaticArrivalMilliseconds?.isFinite == true
                && (channel.automaticTimingConfidence ?? 0) >= 0.20
                && channel.frequencyResponse?.isEmpty == false
        }
    }

    private var frequencySweepTargets: [LevelCalibrationTarget] {
        let channelsByID = Dictionary(
            uniqueKeysWithValues: calibration.activeProfile.channels.map { ($0.id, $0) }
        )
        return endpointCandidates.compactMap { candidate in
            guard let channel = channelsByID[candidate.endpoint.id],
                  channel.isIncluded,
                  candidate.isRouted || channel.inclusionIsManual == true else { return nil }
            let role = channel.role ?? .unassigned
            return LevelCalibrationTarget(
                channelID: channel.id,
                displayName: "\(role.shortLabel) · \(channel.deviceName) · \(channel.channelName)",
                outputIndex: candidate.matrixOutputIndex,
                role: role
            )
        }
    }

    private var calibrationPhaseColor: Color {
        switch calibration.levelCalibrationPhase {
        case .failed: return .red
        case .completed: return .green
        case .cancelled: return .orange
        case .countdown, .preparing, .measuring: return .cyan
        case .idle: return .secondary
        }
    }

    private var sweepCalibrationPhaseColor: Color {
        switch calibration.sweepCalibrationPhase {
        case .failed: return .red
        case .completed: return .green
        case .batchCompleted(let passed, let total): return passed == total ? .green : .orange
        case .cancelled: return .orange
        case .countdown, .preparing, .measuring: return .cyan
        case .idle: return .secondary
        }
    }

    private var lowFrequencyCalibrationPhaseColor: Color {
        switch calibration.lowFrequencyCalibrationPhase {
        case .failed: return .red
        case .completed: return .green
        case .cancelled: return .orange
        case .countdown, .preparing, .measuring: return .cyan
        case .idle: return .secondary
        }
    }

    private var endpointSignature: String {
        endpointCandidates
            .map { "\($0.endpoint.id):\($0.isRouted ? 1 : 0)" }
            .joined(separator: "|")
    }

    private var playbackProfileEnabledBinding: Binding<Bool> {
        Binding(get: { calibration.activeProfile.playbackDSPEnabled == true }, set: { enabled in
            if !enabled && router.state.isRunning && calibration.activeProfile.channels.contains(where: {
                $0.isIncluded && ($0.effectiveLowFrequencyAlignmentDB ?? 0) < -6
            }) {
                confirmDisableLevelAlignment = true
            } else {
                calibration.updateActiveProfile { $0.playbackDSPEnabled = enabled }
            }
        })
    }

    private var playbackCorrectionSignature: String {
        let profile = calibration.activeProfile
        let values = endpointCandidates.map { candidate -> String in
            guard let channel = profile.channels.first(where: { $0.id == candidate.endpoint.id }) else {
                return "\(candidate.matrixOutputIndex):missing"
            }
            return [
                String(candidate.matrixOutputIndex),
                channel.isIncluded ? "1" : "0",
                channel.role?.rawValue ?? "none",
                String(format: "%.3f", channel.levelTrimDB),
                channel.effectiveLowFrequencyAlignmentDB.map { String($0) } ?? "none",
                String(format: "%.4f", channel.delayMilliseconds),
                channel.invertPolarity ? "1" : "0",
                channel.phaseAlignmentEnabled == true ? "1" : "0",
                String(format: "%.3f", channel.phaseReferenceFrequencyHz ?? defaultPhaseReferenceFrequency(channel)),
                String(format: "%.3f", channel.phaseLagDegrees ?? 0)
            ].joined(separator: ":")
        }
        return "\(profile.id.uuidString):\(profile.playbackDSPEnabled == true ? 1 : 0):"
            + values.joined(separator: "|")
    }

    private func syncEndpoints() {
        calibration.syncEndpoints(endpointCandidates)
        if selectedChannelID == nil { selectedChannelID = visibleCalibrationChannels.first?.id }
    }

    private func applyPlaybackCalibration() {
        router.applyCalibrationProfile(calibration.activeProfile)
    }

    private func defaultPhaseReferenceFrequency(_ channel: CalibrationChannel) -> Double {
        (channel.role ?? .unassigned).isLowFrequency ? 80 : 1_000
    }

    private func defaultedPhaseReferenceFrequency(_ channel: CalibrationChannel) -> Double {
        channel.phaseReferenceFrequencyHz ?? defaultPhaseReferenceFrequency(channel)
    }

    private func phaseLagDegrees(_ channel: CalibrationChannel) -> Double {
        channel.phaseLagDegrees ?? 0
    }

    private func combinedPhaseDegrees(_ channel: CalibrationChannel) -> Double {
        var onlyPhaseAndPolarity = channel
        onlyPhaseAndPolarity.delayMilliseconds = 0
        return OutputTimingVisualization.point(
            channel: onlyPhaseAndPolarity,
            frequencyHz: defaultedPhaseReferenceFrequency(channel),
            sampleRate: router.configuration.sampleRate
        )?.combinedPhaseDegrees ?? 0
    }

    private func matchLevelsToQuietest() {
        calibration.matchMeasuredLevelsToQuietest(router: router, routedEndpointIDs: routedEndpointIDs)
    }

    private func channelTitle(_ channel: CalibrationChannel) -> String {
        "\(channel.deviceName) · \(channel.channelName)"
    }

    private func assetIcon(_ kind: CalibrationAssetKind) -> String {
        switch kind {
        case .microphoneCalibration: return "mic.badge.plus"
        case .rewMeasurementText: return "chart.xyaxis.line"
        case .impulseResponse: return "waveform"
        case .rewFilterSettings: return "slider.horizontal.3"
        case .rewProject: return "archivebox"
        case .firCoefficients: return "waveform.path.ecg.rectangle"
        case .rawSweepExcitation: return "waveform.path"
        case .rawMicrophoneCapture: return "mic.fill"
        case .rawImpulseResponse: return "waveform.badge.magnifyingglass"
        }
    }

    private func roleBadge(_ role: CalibrationChannelRole) -> some View {
        let color: Color = role.isLowFrequency ? .orange : (role == .unassigned ? .secondary : .cyan)
        return Text(role.shortLabel)
            .font(.interfaceCaption2.monospaced().weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(color.opacity(0.13), in: Capsule())
    }

    private var calibrationInputDevices: [AudioDeviceDescriptor] {
        router.catalog.devices
            .filter { $0.inputChannelCount > 0 }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var selectedMeasurementDevice: AudioDeviceDescriptor? {
        guard let uid = calibration.activeProfile.measurementInputDeviceUID else { return nil }
        return calibrationInputDevices.first { $0.uid == uid }
    }

    private var otherInputDevices: [AudioDeviceDescriptor] {
        calibrationInputDevices.filter { $0.uid != calibration.activeProfile.measurementInputDeviceUID }
    }

    private var measurementInputBinding: Binding<String?> {
        Binding(
            get: { calibration.activeProfile.measurementInputDeviceUID },
            set: { uid in
                let name = calibrationInputDevices.first(where: { $0.uid == uid })?.name ?? ""
                calibration.updateActiveProfile {
                    $0.measurementInputDeviceUID = uid
                    if !name.isEmpty { $0.measurementMicrophone = name }
                }
            }
        )
    }

    private var microphoneOrientationBinding: Binding<CalibrationMicrophoneOrientation> {
        Binding(
            get: { calibration.activeProfile.microphoneOrientation ?? .ninetyDegrees },
            set: { value in calibration.updateActiveProfile { $0.microphoneOrientation = value } }
        )
    }

    private var activeMicrophoneCalibrationAsset: CalibrationAsset? {
        let profile = calibration.activeProfile
        let orientation = profile.microphoneOrientation ?? .ninetyDegrees
        let assetID = orientation == .onAxis
            ? profile.regularCalibrationAssetID
            : profile.ninetyDegreeCalibrationAssetID
        return profile.assets.first { $0.id == assetID }
    }

    private var activeMicrophoneCalibrationDescription: String {
        let orientation = calibration.activeProfile.microphoneOrientation ?? .ninetyDegrees
        if let asset = activeMicrophoneCalibrationAsset {
            return L("目前方向會使用：\(asset.displayName)（\(orientation.shortTitle)）",
                     "Active calibration file for this orientation: \(asset.displayName) (\(orientation.shortTitle))",
                     language: appLanguage)
        }
        return L("目前方向尚未指定 \(orientation.shortTitle) calibration file",
                 "No \(orientation.shortTitle) calibration file assigned for this orientation",
                 language: appLanguage)
    }

    private var offlineImportAssetKinds: [CalibrationAssetKind] {
        [
            .rewMeasurementText,
            .impulseResponse,
            .rewFilterSettings,
            .rewProject,
            .firCoefficients
        ]
    }

    private var visibleOfflineAssets: [CalibrationAsset] {
        calibration.activeProfile.assets.filter { offlineImportAssetKinds.contains($0.kind) }
    }

    private func microphoneCalibrationFile(
        title: String,
        orientation: CalibrationMicrophoneOrientation,
        assetID: UUID?
    ) -> some View {
        let asset = calibration.activeProfile.assets.first { $0.id == assetID }
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.interfaceCaption.weight(.bold))
            Text(asset?.displayName ?? L("尚未匯入", "Not Imported", language: appLanguage))
                .font(.interfaceCaption)
                .foregroundStyle(asset == nil ? .orange : .secondary)
                .lineLimit(1)
            if let notes = asset?.notes, !notes.isEmpty {
                Text(notes)
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Button(asset == nil
                ? L("選擇檔案", "Choose File", language: appLanguage)
                : L("更換檔案", "Replace File", language: appLanguage)) {
                calibration.importMicrophoneCalibration(orientation)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }

    private var profileSelection: Binding<UUID> {
        Binding(get: { calibration.workspace.activeProfileID }, set: { id in
            guard id != calibration.workspace.activeProfileID else { return }
            calibration.selectProfile(id)
            drcWorkspace.resetForProfileChange()
            profileChangeNotice = L("已清除原 Profile 的 Campaign、session、FIR 草稿與播放方案；請重新確認新 Profile。",
                                    "Cleared the previous profile's campaign, sessions, FIR drafts, and playback plan; please verify the new profile.",
                                    language: appLanguage)
            selectedChannelID = calibration.activeProfile.channels.first?.id
            syncEndpoints()
        })
    }

    private var profileChangeNoticeIsPresented: Binding<Bool> {
        Binding(
            get: { profileChangeNotice != nil },
            set: { if !$0 { profileChangeNotice = nil } }
        )
    }

    private var errorIsPresented: Binding<Bool> {
        Binding(get: { calibration.lastError != nil }, set: { if !$0 { calibration.lastError = nil } })
    }

    private func profileStringBinding(_ keyPath: WritableKeyPath<CalibrationProfile, String>) -> Binding<String> {
        Binding(get: { calibration.activeProfile[keyPath: keyPath] }, set: { value in
            calibration.updateActiveProfile { $0[keyPath: keyPath] = value }
        })
    }

    private func profileDoubleBinding(_ keyPath: WritableKeyPath<CalibrationProfile, Double>) -> Binding<Double> {
        Binding(get: { calibration.activeProfile[keyPath: keyPath] }, set: { value in
            calibration.updateActiveProfile { $0[keyPath: keyPath] = value }
        })
    }

    private func channelDoubleBinding(_ id: String, _ keyPath: WritableKeyPath<CalibrationChannel, Double>) -> Binding<Double> {
        Binding(
            get: { calibration.activeProfile.channels.first(where: { $0.id == id })?[keyPath: keyPath] ?? 0 },
            set: { value in calibration.updateChannel(id: id) { $0[keyPath: keyPath] = value } }
        )
    }

    private func channelBoolBinding(_ id: String, _ keyPath: WritableKeyPath<CalibrationChannel, Bool>) -> Binding<Bool> {
        Binding(
            get: { calibration.activeProfile.channels.first(where: { $0.id == id })?[keyPath: keyPath] ?? false },
            set: { value in calibration.updateChannel(id: id) { $0[keyPath: keyPath] = value } }
        )
    }

    private func channelOptionalBoolBinding(
        _ id: String,
        _ keyPath: WritableKeyPath<CalibrationChannel, Bool?>
    ) -> Binding<Bool> {
        Binding(
            get: {
                calibration.activeProfile.channels.first(where: { $0.id == id })?[keyPath: keyPath] == true
            },
            set: { value in calibration.updateChannel(id: id) { $0[keyPath: keyPath] = value } }
        )
    }

    private func channelOptionalDoubleBinding(
        _ id: String,
        _ keyPath: WritableKeyPath<CalibrationChannel, Double?>,
        default defaultValue: Double
    ) -> Binding<Double> {
        Binding(
            get: {
                calibration.activeProfile.channels.first(where: { $0.id == id })?[keyPath: keyPath]
                    ?? defaultValue
            },
            set: { value in calibration.updateChannel(id: id) { $0[keyPath: keyPath] = value } }
        )
    }

    private func channelInclusionBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { calibration.activeProfile.channels.first(where: { $0.id == id })?.isIncluded ?? false },
            set: { value in
                calibration.updateChannel(id: id) {
                    $0.isIncluded = value
                    $0.inclusionIsManual = true
                }
            }
        )
    }

    private func channelRoleBinding(_ id: String) -> Binding<CalibrationChannelRole> {
        Binding(
            get: {
                calibration.activeProfile.channels.first(where: { $0.id == id })?.role ?? .unassigned
            },
            set: { value in calibration.updateChannel(id: id) { $0.role = value } }
        )
    }

    private func channelStringBinding(_ id: String, _ keyPath: WritableKeyPath<CalibrationChannel, String>) -> Binding<String> {
        Binding(
            get: { calibration.activeProfile.channels.first(where: { $0.id == id })?[keyPath: keyPath] ?? "" },
            set: { value in calibration.updateChannel(id: id) { $0[keyPath: keyPath] = value } }
        )
    }

    private func measuredLevelBinding(_ id: String) -> Binding<String> {
        Binding(
            get: {
                guard let value = calibration.activeProfile.channels.first(where: { $0.id == id })?.measuredLevelDBSPL else {
                    return ""
                }
                return String(format: "%.1f", value)
            },
            set: { value in
                let parsed = Double(value.replacingOccurrences(of: ",", with: "."))
                calibration.updateChannel(id: id) { $0.measuredLevelDBSPL = parsed }
            }
        )
    }

    private func filterDoubleBinding(
        _ channelID: String,
        _ filterID: UUID,
        _ keyPath: WritableKeyPath<CalibrationFilter, Double>
    ) -> Binding<Double> {
        Binding(
            get: {
                calibration.activeProfile.channels.first(where: { $0.id == channelID })?
                    .filters.first(where: { $0.id == filterID })?[keyPath: keyPath] ?? 0
            },
            set: { value in
                calibration.updateFilter(channelID: channelID, filterID: filterID) { $0[keyPath: keyPath] = value }
            }
        )
    }

    private func filterBoolBinding(
        _ channelID: String,
        _ filterID: UUID,
        _ keyPath: WritableKeyPath<CalibrationFilter, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: {
                calibration.activeProfile.channels.first(where: { $0.id == channelID })?
                    .filters.first(where: { $0.id == filterID })?[keyPath: keyPath] ?? false
            },
            set: { value in
                calibration.updateFilter(channelID: channelID, filterID: filterID) { $0[keyPath: keyPath] = value }
            }
        )
    }

    private func filterKindBinding(_ channelID: String, _ filterID: UUID) -> Binding<CalibrationFilterKind> {
        Binding(
            get: {
                calibration.activeProfile.channels.first(where: { $0.id == channelID })?
                    .filters.first(where: { $0.id == filterID })?.kind ?? .peaking
            },
            set: { value in
                calibration.updateFilter(channelID: channelID, filterID: filterID) { $0.kind = value }
            }
        )
    }
}

/// Only the visible output-trim row subscribes to the fast diagnostics store.
/// Subscribing the entire CalibrationView forced a full measurement-page
/// layout pass every time the audio diagnostics timer published a snapshot.
private struct OutputTrimDiagnosticsView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var runtimeUI: RouterRuntimeUIStore
    let outputIndex: Int?

    var body: some View {
        let _ = appLanguage
        VStack(alignment: .leading, spacing: 3) {
            if let outputIndex,
               runtimeUI.outputTrimDiagnostics.indices.contains(outputIndex) {
                let diagnostic = runtimeUI.outputTrimDiagnostics[outputIndex]
                Text(String(
                    format: "DSP current %+.1f dB → target %+.1f dB",
                    diagnostic.currentDecibels,
                    diagnostic.targetDecibels
                ))
                .font(.interfaceCaption.monospacedDigit())
                .foregroundStyle(.cyan)
            }
            Text(runtimeUI.outputTrimStatus)
                .font(.interfaceCaption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct FrequencyResponseGraph: View {
    let points: [CalibrationFrequencyPoint]
    var role: CalibrationChannelRole = .unassigned

    var body: some View {
        Canvas { context, size in
            let left = 46.0
            let right = 12.0
            let top = 12.0
            let bottom = 28.0
            let width = max(1, size.width - left - right)
            let height = max(1, size.height - top - bottom)
            let band = role.measurementSweepBand(sampleRate: 48_000)
            let minimumFrequency = role == .subwoofer ? 15.0 : band.startFrequencyHz
            let maximumFrequency = band.endFrequencyHz
            let minimumDB = -30.0
            let maximumDB = 15.0

            func x(_ frequency: Double) -> Double {
                let ratio = (log(max(minimumFrequency, frequency)) - log(minimumFrequency))
                    / (log(maximumFrequency) - log(minimumFrequency))
                return left + min(1, max(0, ratio)) * width
            }
            func y(_ magnitude: Double) -> Double {
                let ratio = (magnitude - minimumDB) / (maximumDB - minimumDB)
                return top + (1 - min(1, max(0, ratio))) * height
            }

            for value in stride(from: minimumDB, through: maximumDB, by: 5) {
                var grid = Path()
                grid.move(to: CGPoint(x: left, y: y(value)))
                grid.addLine(to: CGPoint(x: left + width, y: y(value)))
                context.stroke(
                    grid,
                    with: .color(value == 0 ? .primary.opacity(0.35) : .primary.opacity(0.09)),
                    lineWidth: value == 0 ? 1.2 : 0.7
                )
                context.draw(
                    Text("\(Int(value))").font(.interfaceCaption2).foregroundStyle(.secondary),
                    at: CGPoint(x: left - 7, y: y(value)),
                    anchor: .trailing
                )
            }
            let allFrequencyTicks: [(Double, String)] = [
                (15, "15"),
                (20, "20"), (50, "50"), (100, "100"), (120, "120"), (200, "200"),
                (500, "500"), (1_000, "1k"), (2_000, "2k"),
                (5_000, "5k"), (10_000, "10k"), (20_000, "20k")
            ]
            let frequencyTicks = allFrequencyTicks.filter {
                $0.0 >= minimumFrequency && $0.0 <= maximumFrequency
            }
            for (frequency, label) in frequencyTicks {
                var grid = Path()
                grid.move(to: CGPoint(x: x(frequency), y: top))
                grid.addLine(to: CGPoint(x: x(frequency), y: top + height))
                context.stroke(grid, with: .color(.primary.opacity(0.09)), lineWidth: 0.7)
                context.draw(
                    Text(label).font(.interfaceCaption2).foregroundStyle(.secondary),
                    at: CGPoint(x: x(frequency), y: top + height + 15)
                )
            }

            let visible = points.sorted { $0.frequencyHz < $1.frequencyHz }.filter {
                $0.frequencyHz >= minimumFrequency && $0.frequencyHz <= maximumFrequency
            }
            if let first = visible.first {
                var response = Path()
                response.move(to: CGPoint(x: x(first.frequencyHz), y: y(first.magnitudeDB)))
                for point in visible.dropFirst() {
                    response.addLine(to: CGPoint(x: x(point.frequencyHz), y: y(point.magnitudeDB)))
                }
                context.stroke(response, with: .color(.cyan), lineWidth: 2.2)
            }
            context.draw(
                Text("relative dB").font(.interfaceCaption2).foregroundStyle(.secondary),
                at: CGPoint(x: 5, y: 4),
                anchor: .topLeading
            )
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.10)))
    }
}
