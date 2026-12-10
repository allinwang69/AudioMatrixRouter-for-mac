import AudioMatrixCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var store: RouterStore
    @EnvironmentObject private var languageController: AppLanguageController
    @Environment(\.appLanguage) private var appLanguage
    // Keep Calibration data and DRC UI session state outside the resizable
    // content subtree so changing text size or language cannot recreate an
    // audio-workflow owner or discard a selected session/draft.
    @StateObject private var calibration = CalibrationWorkspaceStore()
    @StateObject private var drcWorkspace = DRCWorkspaceSession()
    @AppStorage("audioMatrixSelectedMainPage") private var selectedPageRawValue = Page.matrix.rawValue
    @AppStorage("interfaceTextSizeLevel") private var interfaceTextSizeLevel = 0
    @State private var saveFeedback: SaveFeedback?
    @State private var preparedRestore: PreparedRouterBackup?
    @State private var showRestoreConfirmation = false
    @State private var isBackupOperationInProgress = false

    private var selectedPage: Page {
        Page(rawValue: selectedPageRawValue) ?? .matrix
    }

    private enum Page: String, CaseIterable, Hashable, Identifiable {
        case matrix
        case applications
        case calibration
        case loudness
        case audioFlow
        case mcp

        var id: String { rawValue }

        func title(language: AppLanguage) -> String {
            switch self {
            case .matrix: return "Matrix"
            case .applications: return L("App 輸出", "App Routing", language: language)
            case .calibration: return "Calibration"
            case .loudness: return "Loudness"
            case .audioFlow: return "Audio Flow"
            case .mcp: return "MCP"
            }
        }

        var icon: String {
            switch self {
            case .matrix: return "square.grid.3x3.fill"
            case .applications: return "app.badge.checkmark"
            case .calibration: return "tuningfork"
            case .loudness: return "ear.badge.waveform"
            case .audioFlow: return "point.3.connected.trianglepath.dotted"
            case .mcp: return "terminal"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            globalMasterBar
            Divider()
            pageNavigation
            Divider()
            tabContent
        }
        .dynamicTypeSize(interfaceDynamicTypeSize)
        .onAppear { calibration.mcp.attach(calibration: calibration, router: store, drcWorkspace: drcWorkspace) }
        .onChange(of: calibration.workbenchNavigationID) { _, _ in
            selectedPageRawValue = Page.calibration.rawValue
        }
        .frame(minWidth: 1_020, minHeight: 660)
        .toolbar {
            ToolbarItemGroup {
                AutomaticCalibrationStopButton(automation: calibration.automatic) { calibration.automatic.stop(calibration, store) }
                if store.programRecordingActive {
                    Button(L("停止錄音並保存", "Stop & Save Recording", language: appLanguage), systemImage: "stop.circle.fill") {
                        store.programRecording.requestStop(router: store)
                    }.tint(.red).help(L("正在同步錄 AMR 輸出與麥克風；切換頁面或退到背景不會停止。",
                                         "Recording AMR outputs and microphone simultaneously; switching pages or backgrounding will not stop it.",
                                         language: appLanguage))
                }
                LanguageSwitcherMenu()
                Button {
                    saveCurrentState()
                } label: {
                    Label(L("儲存設定", "Save", language: appLanguage), systemImage: "square.and.arrow.down")
                }
                .keyboardShortcut("s", modifiers: [.command])
                .help(L("立即保存 Router／Matrix 設定與 Calibration 工作區（⌘S）",
                        "Immediately save Router/Matrix settings and Calibration workspace (⌘S)",
                        language: appLanguage))

                Menu {
                    Button(L("匯出備份…", "Export Backup…", language: appLanguage), systemImage: "square.and.arrow.up") {
                        exportBackup()
                    }
                    Button(L("從備份還原…", "Restore from Backup…", language: appLanguage), systemImage: "arrow.uturn.backward") {
                        chooseBackupToRestore()
                    }
                } label: {
                    Label(L("備份", "Backup", language: appLanguage), systemImage: "archivebox")
                }
                .disabled(isBackupOperationInProgress)
                .help(L("匯出或還原 Router／Matrix、已保存的 Calibration 資料、偏好設定與量測資產",
                        "Export or restore Router/Matrix, saved Calibration data, preferences, and measurement assets",
                        language: appLanguage))

                Button {
                    store.refreshCatalog()
                } label: {
                    Label(L("重新整理", "Refresh", language: appLanguage), systemImage: "arrow.clockwise")
                }
                .disabled(store.calibrationAudioActive || (selectedPage == .matrix && store.topologyLocked))

                if selectedPage == .matrix {
                    Button {
                        store.startOrStop()
                    } label: {
                        Label(
                            store.state.isRunning
                                ? L("停止", "Stop", language: appLanguage)
                                : L("啟動", "Start", language: appLanguage),
                            systemImage: store.state.isRunning ? "stop.fill" : "play.fill"
                        )
                    }
                    .keyboardShortcut(.space, modifiers: [.command])
                }
            }
        }
        .alert(item: $saveFeedback) { feedback in
            Alert(
                title: Text(feedback.title),
                message: Text(feedback.message),
                dismissButton: .default(Text(L("好", "OK", language: appLanguage)))
            )
        }
        .confirmationDialog(
            L("要還原這份 Audio Matrix Router 設定備份嗎？",
              "Restore this Audio Matrix Router backup?",
              language: appLanguage),
            isPresented: $showRestoreConfirmation,
            titleVisibility: .visible
        ) {
            Button(L("還原並取代目前設定", "Restore and Replace Current Settings", language: appLanguage), role: .destructive) {
                restorePreparedBackup()
            }
            Button(L("取消", "Cancel", language: appLanguage), role: .cancel) { preparedRestore = nil }
        } message: {
            if let preparedRestore {
                Text(L(
                    "備份時間：\(DateFormatter.localizedString(from: preparedRestore.createdAt, dateStyle: .medium, timeStyle: .short))。包含 \(preparedRestore.assetCount) 個已保存的 Calibration／FIR／原始量測資產。尚未保存的 DRC 設計預覽不包含在內。還原會取代目前設定，Router 會保持停止。",
                    "Backup date: \(DateFormatter.localizedString(from: preparedRestore.createdAt, dateStyle: .medium, timeStyle: .short)). Contains \(preparedRestore.assetCount) saved Calibration, FIR, and raw measurement asset(s). Unsaved DRC design previews are excluded. Restoring replaces your current settings and keeps the Router stopped.",
                    language: appLanguage
                ))
            }
        }
        .onChange(of: showRestoreConfirmation) { _, isPresented in
            if !isPresented { preparedRestore = nil }
        }
    }

    private var interfaceDynamicTypeSize: DynamicTypeSize {
        switch InterfaceTextSizePolicy.normalized(interfaceTextSizeLevel) {
        case -2: return .small
        case -1: return .medium
        case 1: return .xLarge
        case 2: return .xxLarge
        case 3: return .xxxLarge
        case 4: return .accessibility1
        default: return .large
        }
    }

    /// The native macOS TabView keeps every sibling page in one observation
    /// and layout graph.  Runtime meter/status publications could therefore
    /// relayout hidden Calibration, Loudness and Audio Flow pages and, after a
    /// long uptime, leave a very large number of Observation registrations
    /// alive.  A small explicit page bar keeps only the selected page mounted.
    private var pageNavigation: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Page.allCases) { page in
                        Button {
                            selectedPageRawValue = page.rawValue
                        } label: {
                            Label(page.title(language: appLanguage), systemImage: page.icon)
                                .font(.interfaceCallout.weight(selectedPage == page ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .foregroundStyle(selectedPage == page ? Color.white : Color.primary)
                                .background(
                                    selectedPage == page ? Color.accentColor : Color.primary.opacity(0.055),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedPage == page ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .frame(minWidth: geometry.size.width, alignment: .center)
            }
        }
        .frame(height: 44)
        .background(.bar)
    }

    private func saveCurrentState() {
        do {
            try store.saveNow()
        } catch {
            saveFeedback = SaveFeedback(
                title: L("Router 設定儲存失敗", "Failed to Save Router Settings"),
                message: error.localizedDescription
            )
            return
        }

        do {
            try calibration.saveNow()
            saveFeedback = SaveFeedback(
                title: L("設定已儲存", "Settings Saved"),
                message: L("Router／Matrix 設定與 Calibration 工作區已立即寫入本機。重開 app 時會自動載入。",
                           "Router/Matrix settings and the Calibration workspace have been saved locally and will load automatically on next launch.")
            )
        } catch {
            saveFeedback = SaveFeedback(
                title: L("Calibration 儲存失敗", "Failed to Save Calibration"),
                message: L("Router／Matrix 設定已保存，但 Calibration 工作區未能保存：\(error.localizedDescription)",
                           "Router/Matrix settings were saved, but the Calibration workspace could not be saved: \(error.localizedDescription)")
            )
        }
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.title = L("匯出 Audio Matrix Router 設定備份", "Export Audio Matrix Router Backup")
        panel.nameFieldStringValue = "AudioMatrixRouter-Backup-\(backupDateStamp()).zip"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        do {
            try store.saveNow()
            try calibration.saveNow()
        } catch {
            saveFeedback = SaveFeedback(
                title: L("無法建立備份", "Unable to Create Backup"),
                message: L("目前設定未能先完整寫入：\(error.localizedDescription)",
                           "Current settings could not be saved before archiving: \(error.localizedDescription)")
            )
            return
        }

        isBackupOperationInProgress = true
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try RouterBackupManager.export(to: destination)
                }.value
                isBackupOperationInProgress = false
                saveFeedback = SaveFeedback(
                    title: L("備份已匯出", "Backup Exported"),
                    message: L("Router／Matrix、已保存的 Calibration、App 偏好設定與量測資產已打包。備份包含校準原始錄音，請妥善保管。",
                               "Router/Matrix, saved Calibration data, app preferences, and measurement assets have been archived. The backup includes raw calibration captures—store it safely.")
                )
            } catch {
                isBackupOperationInProgress = false
                saveFeedback = SaveFeedback(title: L("備份匯出失敗", "Backup Export Failed"), message: error.localizedDescription)
            }
        }
    }

    private func chooseBackupToRestore() {
        guard !isBackupOperationInProgress else { return }
        let panel = NSOpenPanel()
        panel.title = L("選擇 Audio Matrix Router 備份", "Choose Audio Matrix Router Backup")
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        isBackupOperationInProgress = true
        Task {
            do {
                let prepared = try await Task.detached(priority: .utility) {
                    try RouterBackupManager.prepareRestore(from: archiveURL)
                }.value
                preparedRestore = prepared
                showRestoreConfirmation = true
                isBackupOperationInProgress = false
            } catch {
                isBackupOperationInProgress = false
                saveFeedback = SaveFeedback(title: L("備份檢查失敗", "Backup Verification Failed"), message: error.localizedDescription)
            }
        }
    }

    private func restorePreparedBackup() {
        guard let backup = preparedRestore else { return }
        defer { preparedRestore = nil }
        do {
            try RouterBackupManager.restore(
                backup,
                router: store,
                calibration: calibration,
                drcWorkspace: drcWorkspace
            )
            saveFeedback = SaveFeedback(
                title: L("備份已還原", "Backup Restored"),
                message: L("Router／Matrix、Calibration、偏好設定與量測資產已還原。Router 保持停止；確認裝置與路由後再手動啟動。",
                           "Router/Matrix, Calibration data, preferences, and measurement assets have been restored. The Router remains stopped; verify devices and routing before starting manually.")
            )
        } catch {
            saveFeedback = SaveFeedback(title: L("還原未完成", "Restore Incomplete"), message: error.localizedDescription)
        }
    }

    private func backupDateStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedPage {
        case .matrix:
            matrixPage
        case .applications:
            AppRoutingView(store: store)
        case .calibration:
            CalibrationView(
                router: store,
                calibration: calibration,
                drcWorkspace: drcWorkspace,
                isVisible: true
            )
        case .loudness:
            LoudnessView(store: store, calibration: calibration)
        case .audioFlow:
            AudioFlowView(store: store)
        case .mcp:
            MCPControlView(control: calibration.mcp, calibration: calibration, router: store)
        }
    }

    private var globalMasterBar: some View {
        RouterMasterBar(store: store)
    }

    private var matrixPage: some View {
        NavigationSplitView {
            RoutingSidebar(store: store)
                .navigationSplitViewColumnWidth(min: 290, ideal: 330, max: 390)
        } detail: {
            VStack(spacing: 0) {
                statusBar
                if case .failed(let message) = store.state {
                    errorBanner(message)
                }
                MatrixView(store: store)
            }
            .background(
                LinearGradient(
                    colors: [Color(nsColor: .windowBackgroundColor), Color.black.opacity(0.08)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)
                .shadow(color: statusColor.opacity(0.55), radius: 5)
            Text(store.state.label)
                .font(.interfaceCallout.weight(.medium))
            Spacer()
            Text("\(store.inputChannelCount) IN × \(store.outputChannelCount) OUT")
                .font(.interfaceCaption.monospaced().weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .frame(height: 42)
        .background(.bar)
    }

    private var statusColor: Color {
        switch store.state {
        case .running: return .green
        case .starting: return .yellow
        case .failed: return .red
        case .stopped: return .secondary
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(message)
                .textSelection(.enabled)
            Spacer()
            Button(L("關閉", "Dismiss", language: appLanguage)) { store.stop() }
                .buttonStyle(.borderless)
        }
        .font(.interfaceCallout)
        .foregroundStyle(.orange)
        .padding(10)
        .background(Color.orange.opacity(0.1))
    }
}

private struct SaveFeedback: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// Observes only the high-frequency Master control in addition to the router
/// state needed for enablement and warnings.  The slider no longer depends on
/// ContentView being invalidated for every drag event.
private struct RouterMasterBar: View {
    @ObservedObject var store: RouterStore
    @ObservedObject private var masterControl: RouterMasterControlState
    @Environment(\.appLanguage) private var appLanguage
    @State private var previewDB: Double
    @State private var isEditing = false

    init(store: RouterStore) {
        self.store = store
        _masterControl = ObservedObject(wrappedValue: store.masterControl)
        _previewDB = State(initialValue: store.masterAttenuationDB)
    }

    var body: some View {
        HStack(spacing: 12) {
            Label("Router Master", systemImage: "speaker.wave.2.fill")
                .font(.interfaceCallout.weight(.semibold))
            Slider(
                value: Binding(
                    get: { previewDB },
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
            .frame(minWidth: 180, idealWidth: 300, maxWidth: 420)
            .disabled(store.calibrationAudioActive)
            .help(String(
                format: L(
                    "目前 Master 上限 %+.1f dB。完整 Dolby +10 模式會明確限制滑桿範圍；不在背後追加共同衰減。FIR offset 只是顯示已存在的 bank pre-trim，不再扣第二次。",
                    "Current Master ceiling: %+.1f dB. Full Dolby +10 mode explicitly caps the slider range without hidden attenuation. The FIR offset reflects the existing bank pre-trim and is not subtracted twice.",
                    language: appLanguage
                ),
                store.masterUpperLimitDB
            ))
            VStack(alignment: .trailing, spacing: 1) {
                Text(String(format: L("有效 %+.1f dB", "Eff. %+.1f dB", language: appLanguage), effectiveMasterDB))
                    .font(.interfaceCallout.monospacedDigit())
                if abs(firHeadroomDB) > 0.01 {
                    Text(String(format: "user %+.1f · FIR %+.1f", previewDB, firHeadroomDB))
                        .font(.interfaceCaption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 128, alignment: .trailing)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(L("Router Master 有效衰減", "Router Master Effective Attenuation", language: appLanguage))
            .accessibilityValue(String(format: "%+.1f dB", effectiveMasterDB))
            Text(L("BlackHole 建議固定 100%", "Keep BlackHole at 100%", language: appLanguage))
                .font(.interfaceCaption)
                .foregroundStyle(.secondary)
            LANControlView(store: store)
            if store.calibrationAudioActive {
                Text(L("校準期間鎖定", "Locked During Calibration", language: appLanguage))
                    .font(.interfaceCaption.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            Spacer()
            if effectiveMasterDB > -3 {
                Label(L("接近 unity", "Near Unity", language: appLanguage), systemImage: "exclamationmark.triangle.fill")
                    .font(.interfaceCaption.weight(.semibold))
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .background(.bar)
        .onReceive(masterControl.objectWillChange) { _ in
            guard !isEditing else { return }
            previewDB = store.masterAttenuationDB
        }
    }

    private var effectiveMasterDB: Double {
        store.previewEffectiveRouterMasterDB(forUserMaster: previewDB)
    }

    private var firHeadroomDB: Double {
        store.firHeadroomAttenuationDB
    }
}
