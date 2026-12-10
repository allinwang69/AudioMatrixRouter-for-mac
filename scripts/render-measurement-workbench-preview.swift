import AppKit
import AudioMatrixCore
import SwiftUI

// Render the production workbench against inert owners. No production router,
// persisted user workspace, audio engine, microphone or LAN server is created.
struct WorkbenchMeasurementOptions {
    var referenceID = ""
    var delaySeconds = 10
    var signalDBFS = -30.0
    var durationSeconds = 4.0
    var maximumAttempts = 4
    var crossoverHz = 80.0
    var frequencyHz = 1_000.0
    var masterDB = -30.0
    var referencePhon = 80.0
    var absoluteSPL = false
    var splOffsetDB = 0.0
    var bassComponent: BassAcousticComponent?
}
@MainActor final class RouterStore: ObservableObject {
    let masterUpperLimitDB = -6.0
    var bassManagementSettings = BassManagementPlaybackSettings()
}
struct PreviewPhase { var label = "離線介面預覽，不發聲" }
@MainActor final class CalibrationWorkspaceStore: ObservableObject {
    @Published var workspace = CalibrationWorkspace()
    @Published var workbenchGroupID: UUID?
    @Published var workbenchPurpose: MeasurementPurpose = .before
    @Published var workbenchNavigationID = UUID()
    @Published var workbenchRequestedChannelIDs: Set<String>?
    @Published var workbenchExpectedFilterID: FIRFilterID?
    var workbenchRequestedChannelID: String?
    var workbenchOptions = WorkbenchMeasurementOptions()
    var workbenchBusy = false
    var workbenchStatus = "本批一般聲道完成。LFE 未通過，請檢查後只補該顆；其他 9 顆结果保留。"
    var commonTimingStatus = "預覽"
    var isAnyCalibrationActive = false
    var isBackupRestoreBlocked = false
    var sweepCalibrationPhase = PreviewPhase()
    var firVerificationPhase = PreviewPhase()
    var levelCalibrationPhase = PreviewPhase()
    var loudnessMeasurementPhase = PreviewPhase()
    var fixtureTargets: [LevelCalibrationTarget] = []
    var activeProfile: CalibrationProfile { workspace.profiles[0] }
    var workbenchGroup: MeasurementWorkbenchGroup? { workspace.measurementWorkbenchGroups.first }
    init() {
        let roles: [CalibrationChannelRole] = [.frontLeft, .frontRight, .center, .lfe,
            .rearLeft, .rearRight, .topFrontLeft, .topFrontRight, .topRearLeft, .topRearRight]
        let outputs = [1, 2, 3, 4, 17, 18, 21, 22, 23, 24]
        let position = MeasurementPosition(name: "MLP · 主聆聽位置")
        workspace.measurementPositions = [position]
        workspace.profiles[0].measurementPositionID = position.id
        var group = MeasurementWorkbenchGroup(name: "MLP · 5.1.4（合成介面示例）", profileID: activeProfile.id)
        for (role, output) in zip(roles, outputs) {
            let target = LevelCalibrationTarget(channelID: "preview-\(output)",
                displayName: "\(role.shortLabel) · Out \(output)", outputIndex: output - 1, role: role)
            fixtureTargets.append(target)
            var attempt = MeasurementWorkbenchAttempt(purpose: .before, positionID: position.id,
                channelID: target.channelID, channelName: target.displayName, contextSignature: "preview")
            attempt.outcome = role.isLowFrequency ? .failed : .usable
            attempt.detail = role.isLowFrequency ? "低頻單次同步未過；Raw 已保存，本批已停止。" : "2 / 2 幅頻品質與重複性通過；尚未設計或接入 FIR。"
            group.attempts.append(attempt)
        }
        workspace.measurementWorkbenchGroups = [group]
        workbenchGroupID = group.id
    }
    func workbenchTargets(router: RouterStore) -> [LevelCalibrationTarget] { fixtureTargets }
    func bassWorkbenchTargets(router: RouterStore) -> [LevelCalibrationTarget] { fixtureTargets.filter { !$0.role.isLowFrequency } }
    func bassCrossover(router: RouterStore, channelID: String) -> Double? { 80 }
    func bassWorkbenchReport(router: RouterStore, target: LevelCalibrationTarget, options: WorkbenchMeasurementOptions) -> BassAcousticReport? {
        guard let position = activeProfile.measurementPositionID, let group = workbenchGroup else { return nil }
        return BassAcousticMeasurement.report(group: group, position: position, channelID: target.channelID,
            context: "preview", crossoverHz: 80)
    }
    func seedBassFixture() {
        workbenchPurpose = .bassAfter
        guard let position = activeProfile.measurementPositionID else { return }
        workspace.measurementWorkbenchGroups[0].attempts = []
        for target in fixtureTargets where !target.role.isLowFrequency {
            for component in BassAcousticComponent.allCases {
                var cell = MeasurementWorkbenchAttempt(purpose: .bassAfter, positionID: position,
                    channelID: target.channelID, channelName: target.displayName, contextSignature: "preview")
                cell.bassComponent = component; cell.outcome = target.role == .topRearLeft && component == .sub ? .failed : .usable
                let response = (0...51).map { CalibrationFrequencyPoint(frequencyHz:20*pow(2,Double($0)/12),
                    magnitudeDB:component == .sum ? -5.979400087 : -12, phaseDegrees:0) }
                let take = BassAcousticTake(response:response, signalToNoiseDB:40, referenceLatencyMS:80,
                    residualDriftPPM:0,rawAssetIDs:[UUID(),UUID()])
                var second = take; second.rawAssetIDs = [UUID(),UUID()]
                cell.bassTakes = cell.outcome == .usable ? [take,second] : []
                cell.detail = "合成介面示例，不是房間驗收；此按鈕只補該項。"
                workspace.measurementWorkbenchGroups[0].attempts.append(cell)
            }
        }
    }
    func workbenchContext(router: RouterStore, target: LevelCalibrationTarget,
        purpose: MeasurementPurpose, options: WorkbenchMeasurementOptions) -> String { "preview" }
    func selectMeasurementPosition(_ id: MeasurementPositionID) {}
    func newWorkbenchGroup() { fatalError("Preview must not mutate") }
    func stopWorkbench(router: RouterStore) { fatalError("Preview must not play") }
    func startWorkbench(router: RouterStore, requested: [LevelCalibrationTarget],
        options: WorkbenchMeasurementOptions, masterPoints: [Double]? = nil) { fatalError("Preview must not play") }
}
// These children are not mounted in the Before screenshot; only their type
// contracts are stubbed. The photographed controls are the production view.
struct CommonTimingCalibrationView: View {
    var calibration: CalibrationWorkspaceStore
    var router: RouterStore
    var targets: [LevelCalibrationTarget]
    var setupReady: Bool
    var workbenchResultsOnly: Bool
    var body: some View { EmptyView() }
}
struct CommonTimingAttemptLimitInput: View {
    @Binding var maximumAttempts: Int
    var blocked: Bool
    var body: some View { EmptyView() }
}
struct LoudnessMasterMeasurementChart: View {
    var points: [LoudnessMasterMeasurementPoint]
    var absoluteSPL: Bool
    var body: some View { EmptyView() }
}

@main struct WorkbenchPreview {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 2 else { fatalError("Pass preview directory") }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for (name, width, height, scheme) in [("compact-light", 1020.0, 1320.0, ColorScheme.light), ("wide-dark", 1440.0, 1320.0, ColorScheme.dark), ("busy-compact", 1020.0, 700.0, ColorScheme.light), ("bass-light",1020.0,1500.0,ColorScheme.light), ("bass-dark",1440.0,1500.0,ColorScheme.dark)] {
            let calibration = CalibrationWorkspaceStore()
            if name.hasPrefix("bass-") { calibration.seedBassFixture() }
            if name == "busy-compact" {
                calibration.workbenchBusy = true
                calibration.isAnyCalibrationActive = true
                calibration.isBackupRestoreBlocked = true
            }
            let router = RouterStore()
            let view = MeasurementWorkbenchView(calibration: calibration, router: router,
                setupReady: true, showSetup: {}, showDRC: {}, showCorrection: {})
                .frame(width: width, height: height)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("Bitmap") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("PNG") }
            try data.write(to: directory.appendingPathComponent(name + ".png"))
            window.orderOut(nil)
        }
        print("Production workbench rendered with inert synthetic owners; no audio.")
    }
}
