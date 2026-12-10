import AudioMatrixCore
import AppKit
import Combine
import Foundation
import SwiftUI

struct MatrixCoordinate: Hashable {
    var input: Int
    var output: Int
}

struct ChannelVisibilityGroup: Identifiable {
    let id: String
    let name: String
    let channels: [Int]
}

struct AppRouteRow: Identifiable {
    var id: String { bundleID }
    let bundleID: String
    let name: String
    let isProducingAudio: Bool
}

struct MatrixMeterSnapshot: Equatable {
    var inputs: [Float] = [0]
    var outputs: [Float] = [0]
}

/// Control-plane evidence for the Router Master coalescer.  This is read by
/// the debug snapshot only; it never enters the realtime audio callback.
struct MasterTrimRuntimeDiagnostics: Equatable {
    let changedRequestCount: UInt64
    let flushCount: UInt64
    let snapshotSubmissionCount: UInt64
    let unchangedSnapshotCount: UInt64
    let publishedNotificationCount: UInt64
    let suppressedNotificationCount: UInt64
    let isPending: Bool
    let isEditing: Bool
    let lastFlushLatencyMilliseconds: Double
    let maximumFlushLatencyMilliseconds: Double
    let lastFlushWorkMilliseconds: Double
    let maximumFlushWorkMilliseconds: Double
    let suppressedMeterRefreshCount: UInt64
    let suppressedStatusRefreshCount: UInt64
}

/// Human-readable ownership for the most recently accepted complete output
/// trim snapshot. This is diagnostic metadata only; the DSP continues to
/// consume one atomic attenuation-only snapshot.
private enum OutputTrimSubmissionCause: String {
    case none
    case graphStart
    case routerMaster
    case nightMode
    case lowFrequencySafety
    case dolbyLFE
    case playbackCalibration
    case routingRefresh

    var title: String {
        switch self {
        case .none: return L("尚未提交", "Not submitted yet")
        case .graphStart: return L("Graph 啟動／重建", "Graph Start / Rebuild")
        case .routerMaster: return "Router Master"
        case .nightMode: return L("夜間全域", "Night Global")
        case .lowFrequencySafety: return L("LFE／SUB 保護", "LFE / SUB Protection")
        case .dolbyLFE: return "Dolby LFE +10"
        case .playbackCalibration: return "Playback calibration"
        case .routingRefresh: return L("Matrix／routing 更新", "Matrix / Routing Update")
        }
    }
}

struct OutputPlaybackCorrection: Hashable, Codable {
    var endpoint: CalibrationEndpointID
    var role: CalibrationChannelRole
    var levelTrimDB: Float
    var lowFrequencyAlignmentDB: Double?
    var delayMilliseconds: Float
    var invertPolarity: Bool
    var phaseEnabled: Bool
    var phaseReferenceFrequencyHz: Float
    var phaseLagDegrees: Float
}

@MainActor
final class MatrixMeterStore: ObservableObject {
    @Published private(set) var snapshot = MatrixMeterSnapshot()

    func resize(inputCount: Int, outputCount: Int) {
        let next = MatrixMeterSnapshot(
            inputs: resized(snapshot.inputs, count: inputCount),
            outputs: resized(snapshot.outputs, count: outputCount)
        )
        guard next != snapshot else { return }
        snapshot = next
    }

    func update(inputValues: [Float], outputValues: [Float], decay: Float) {
        let inputs = zip(inputValues, resized(snapshot.inputs, count: inputValues.count)).map {
            max($0.0, $0.1 * decay)
        }
        let outputs = zip(outputValues, resized(snapshot.outputs, count: outputValues.count)).map {
            max($0.0, $0.1 * decay)
        }
        let next = MatrixMeterSnapshot(inputs: inputs, outputs: outputs)
        guard next != snapshot else { return }
        snapshot = next
    }

    func decay(inputCount: Int, outputCount: Int, factor: Float) {
        let next = MatrixMeterSnapshot(
            inputs: resized(snapshot.inputs, count: inputCount).map { $0 * factor },
            outputs: resized(snapshot.outputs, count: outputCount).map { $0 * factor }
        )
        guard next != snapshot else { return }
        snapshot = next
    }

    private func resized(_ values: [Float], count: Int) -> [Float] {
        var result = Array(values.prefix(count))
        result.append(contentsOf: repeatElement(0, count: max(0, count - result.count)))
        return result
    }
}

@MainActor
final class RouterRuntimeUIStore: ObservableObject {
    // These values are published as one coherent diagnostics snapshot.  The
    // timer refreshes all of them together; keeping each property @Published
    // separately caused six SwiftUI invalidations for one 0.5 s poll.
    private(set) var inputDiagnostics: [AudioInputRuntimeDiagnostics] = []
    private(set) var outputDiagnostics: AudioOutputRuntimeDiagnostics?
    private(set) var deviceControlDiagnostics: [AudioDeviceControlRuntimeDiagnostics] = []
    @Published var appRouteStatuses: [String: AppRouteRuntimeStatus] = [:]
    private(set) var outputTrimDiagnostics: [OutputLevelTrimRuntimeDiagnostics] = []
    private(set) var outputTrimContractAudit = OutputTrimContractAudit()
    private(set) var outputTrimSubmissionCause = L("尚未提交", "Not submitted yet")
    @Published var outputTrimStatus = L("Output trim 尚未套用。", "Output trim not applied yet.")
    private(set) var playbackFIRDiagnostics = FIRPlaybackRuntimeDiagnostics(
        installed: false,
        laneCount: 0,
        latencySamples: 0,
        currentWetMix: 0,
        targetWetMix: 0,
        automaticDryFallbackCount: 0,
        overloadSampleCount: 0,
        nonFiniteSampleCount: 0
    )
    private(set) var playbackFIRHotSwapDiagnostics = FIRPlaybackHotSwapRuntimeDiagnostics()
    private(set) var loudnessDiagnostics = LoudnessRuntimeDiagnostics()

    func updateDiagnostics(
        inputDiagnostics: [AudioInputRuntimeDiagnostics],
        outputDiagnostics: AudioOutputRuntimeDiagnostics?,
        deviceControlDiagnostics: [AudioDeviceControlRuntimeDiagnostics],
        outputTrimDiagnostics: [OutputLevelTrimRuntimeDiagnostics],
        outputTrimContractAudit: OutputTrimContractAudit,
        outputTrimSubmissionCause: String,
        playbackFIRDiagnostics: FIRPlaybackRuntimeDiagnostics,
        playbackFIRHotSwapDiagnostics: FIRPlaybackHotSwapRuntimeDiagnostics,
        loudnessDiagnostics: LoudnessRuntimeDiagnostics
    ) {
        guard self.inputDiagnostics != inputDiagnostics
                || self.outputDiagnostics != outputDiagnostics
                || self.deviceControlDiagnostics != deviceControlDiagnostics
                || self.outputTrimDiagnostics != outputTrimDiagnostics
                || self.outputTrimContractAudit != outputTrimContractAudit
                || self.outputTrimSubmissionCause != outputTrimSubmissionCause
                || self.playbackFIRDiagnostics != playbackFIRDiagnostics
                || self.playbackFIRHotSwapDiagnostics != playbackFIRHotSwapDiagnostics
                || self.loudnessDiagnostics != loudnessDiagnostics else {
            return
        }
        objectWillChange.send()
        self.inputDiagnostics = inputDiagnostics
        self.outputDiagnostics = outputDiagnostics
        self.deviceControlDiagnostics = deviceControlDiagnostics
        self.outputTrimDiagnostics = outputTrimDiagnostics
        self.outputTrimContractAudit = outputTrimContractAudit
        self.outputTrimSubmissionCause = outputTrimSubmissionCause
        self.playbackFIRDiagnostics = playbackFIRDiagnostics
        self.playbackFIRHotSwapDiagnostics = playbackFIRHotSwapDiagnostics
        self.loudnessDiagnostics = loudnessDiagnostics
    }

    func refreshForLanguageChange(outputTrimSubmissionCause: String) {
        objectWillChange.send()
        if self.outputTrimSubmissionCause == L("尚未提交", "Not submitted yet", language: .zhHant)
            || self.outputTrimSubmissionCause == L("尚未提交", "Not submitted yet", language: .enUS) {
            self.outputTrimSubmissionCause = L("尚未提交", "Not submitted yet")
        } else {
            self.outputTrimSubmissionCause = outputTrimSubmissionCause
        }
        let idleCandidates: [(AppLanguage) -> String] = [
            { L("Output trim 尚未套用。", "Output trim not applied yet.", language: $0) },
            { L("Playback calibration 已旁路；Master／夜間／SUB 安全層仍保持作用。", "Playback calibration bypassed; Master / Night / SUB safety layers remain active.", language: $0) }
        ]
        for candidate in idleCandidates {
            if outputTrimStatus == candidate(.zhHant) || outputTrimStatus == candidate(.enUS) {
                let localized = candidate(AppLocalization.current)
                if outputTrimStatus != localized {
                    outputTrimStatus = localized
                }
                break
            }
        }
    }
}

/// High-frequency user control state kept separate from RouterStore's broad
/// objectWillChange publisher.  Moving the Master slider must update the
/// controls that display it, but must not invalidate every Matrix,
/// Calibration, and diagnostics view on every pointer event.
@MainActor
final class RouterMasterControlState: @MainActor ObservableObject {
    /// The value is deliberately not an independently published property.
    /// RouterStore coalesces the value notification with the output-trim
    /// snapshot, so a fast pointer stream cannot invalidate every observer.
    private(set) var attenuationDB: Double

    let objectWillChange = ObservableObjectPublisher()

    init(attenuationDB: Double) {
        self.attenuationDB = attenuationDB
    }

    func setAttenuationWithoutPublishing(_ value: Double) {
        guard attenuationDB != value else { return }
        attenuationDB = value
    }

    /// Re-renders views that show derived Master values after the RouterStore
    /// has rebuilt its cached output-trim snapshot.  The raw attenuation
    /// value itself is unchanged, so this is intentionally an explicit
    /// notification rather than a second published property.
    private(set) var notificationCount: UInt64 = 0

    func notifyDerivedValuesChanged() {
        notificationCount &+= 1
        objectWillChange.send()
    }
}

struct AudioFlowEvent: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    let severity: Severity
    let message: String

    enum Severity: Equatable { case info, warning, safety }
}

@MainActor
final class RouterStore: ObservableObject, LANControlDelegate {
    private let commonTimingSessionID = UUID()
    @Published var configuration: RouterConfiguration {
        didSet {
            if matrixRoutingAppliedProfileID != nil,
               configuration.matrixGains != oldValue.matrixGains
                || configuration.safeSumEnabled != oldValue.safeSumEnabled
                || configuration.selectedInputDeviceUIDs != oldValue.selectedInputDeviceUIDs
                || configuration.selectedOutputDeviceUIDs != oldValue.selectedOutputDeviceUIDs
                || configuration.matrixInputCount != oldValue.matrixInputCount
                || configuration.matrixOutputCount != oldValue.matrixOutputCount
                || configuration.appRoutes != oldValue.appRoutes {
                matrixRoutingAppliedProfileID = nil
            }
            invalidateRoutingDerivedState()
            scheduleSave()
            programRecording.observeChange(router: self)
        }
    }
    @Published private(set) var matrixRoutingProfileLibrary = MatrixRoutingProfileLibrary()
    @Published var selectedMatrixRoutingProfileID: UUID? {
        didSet {
            UserDefaults.standard.set(selectedMatrixRoutingProfileID?.uuidString,
                                      forKey: MatrixRoutingProfileLibrary.selectionKey)
        }
    }
    @Published private(set) var matrixRoutingProfileStatus = L("另存目前路由；選取 Profile 後按「套用」才會切換聲音。", "Save the current routing; select a Profile and click Apply to switch audio.")
    @Published private(set) var matrixRoutingProfileLoadFailed = false
    @Published private(set) var matrixRoutingAppliedProfileID: UUID?
    @Published private(set) var matrixRoutingCanUndo = false
    private var matrixRoutingUndoSnapshot: MatrixRoutingProfile?
    private var matrixRoutingUndoAppliedProfileID: UUID?
    @Published var selectedCell = MatrixCoordinate(input: 0, output: 0)
    @Published var selectedCells: Set<MatrixCoordinate> = [MatrixCoordinate(input: 0, output: 0)]
    @Published var hiddenInputChannels = Set(
        UserDefaults.standard.array(forKey: "matrixHiddenInputChannels") as? [Int] ?? []
    ) {
        didSet {
            UserDefaults.standard.set(
                hiddenInputChannels.sorted(),
                forKey: "matrixHiddenInputChannels"
            )
        }
    }
    @Published var hiddenOutputChannels = Set(
        UserDefaults.standard.array(forKey: "matrixHiddenOutputChannels") as? [Int] ?? []
    ) {
        didSet {
            UserDefaults.standard.set(
                hiddenOutputChannels.sorted(),
                forKey: "matrixHiddenOutputChannels"
            )
        }
    }
    @Published private(set) var calibrationAudioActive = false
    @Published private(set) var bassManagementSettings: BassManagementPlaybackSettings = {
        guard let data = UserDefaults.standard.data(forKey: "bassManagementPlaybackSettings"),
              let settings = try? JSONDecoder().decode(BassManagementPlaybackSettings.self, from: data) else { return .init() }
        return settings
    }()
    @Published private(set) var bassManagementStatus = L("Bass Management 尚未接入播放。", "Bass Management is not attached to playback yet.")
    @Published private(set) var audioFlowEvents: [AudioFlowEvent] = []
    /// The raw Master value is observed through `masterControl` so a slider
    /// event does not broadcast RouterStore.objectWillChange to every page.
    /// Keep this computed compatibility property for the control-plane and
    /// DSP policy code that needs a synchronous value.
    var masterAttenuationDB: Double { masterControl.attenuationDB }
    @Published private(set) var nightAttenuationDB: Double
    @Published private(set) var lowFrequencySafetyAttenuationDB: Double
    @Published private(set) var lowFrequencySafetyEnabled: Bool
    @Published private(set) var dolbyLFEBoostRequested: Bool
    @Published private(set) var dolbyLFEHeadroomMode: DolbyLFEHeadroomMode
    private var lastAppliedLFEPlaybackModes: [UInt32] = []
    private var lastLFEGatedBlockCount: UInt64 = 0
    private var lfeLoudnessPeakBudgetDB: [Double] = []
    private var loudnessPeakBudgetsByBackend: [UInt32: [Double]] = [:]
    private var pendingLFEPeakBudget: (values: [Double], backend: UInt32, bank: UInt32?, afterBlock: UInt64, targetPhon: Double?)?
    @Published private(set) var loudnessRuntimeConfiguration = LoudnessRuntimeConfiguration()
    @Published private(set) var loudnessRuntimeStatus = L("等響度 realtime 尚未套用。", "Realtime equal-loudness not applied yet.")
    @Published private(set) var loudnessRuntimeApplyPhase: LoudnessApplyPhase = .idle
    @Published private(set) var loudnessRuntimeCommandBlockCount: UInt64?
    @Published private(set) var audioFlowPeakResetDate = Date()
    @Published private(set) var incidentCaptureStatus = L("尚未啟動隨機雜音捕捉。", "Random noise capture not started.")
    @Published private(set) var latestIncidentCaptureURL: URL?
    @Published private(set) var lanControlEnabled = false
    weak var calibrationMCP: CalibrationMCPController?
    @Published private(set) var lanControlStatus = L("內網控制未啟用。", "LAN control disabled.")
    @Published private(set) var lanControlURLs: [String] = []

    let catalog: AudioCatalog
    let controller: AudioRouterController
    let masterControl: RouterMasterControlState
    let appRoutingController = AppDirectRoutingController()
    let lanControlServer = LANControlServer()
    let firPlaybackSoakMonitor = FIRPlaybackSoakMonitor()
    let meters = MatrixMeterStore()
    let runtimeUI = RouterRuntimeUIStore()
    let programRecording = ProgramRecordingStore()
    @Published private(set) var programRecordingActive = false
    private var recordedLoudnessDesigns: [RecordedLoudnessDesign] = []

    private let persistence: ConfigurationStore
    private let persistenceQueue = DispatchQueue(
        label: "AudioMatrixRouter.RouterConfigurationPersistence",
        qos: .utility
    )
    private var cancellables = Set<AnyCancellable>()
    private var saveTask: DispatchWorkItem?
    private var loudnessApplyTask: Task<Void, Never>?
    private var loudnessMasterApplyTask: Task<Void, Never>?
    private var loudnessApplyGeneration: UInt64 = 0
    private var meterTimer: Timer?
    private var appStatusTimer: Timer?
    /// Master pointer events can arrive faster than the output-trim command
    /// needs to be replaced.  Keep one reusable main-queue timer so a drag
    /// publishes the latest value without rebuilding and copying a complete
    /// output snapshot for every pointer event. A 16 ms cadence is enough to
    /// keep the control responsive at 60 Hz while preventing a fast pointer
    /// stream from monopolising the main queue.
    private var masterTrimFlushTimer: DispatchSourceTimer?
    private var masterTrimFlushScheduled = false
    private var masterTrimApplyPending = false
    private var masterTrimChangedRequestCount: UInt64 = 0
    private var masterTrimFlushCount: UInt64 = 0
    private var masterTrimSnapshotSubmissionCount: UInt64 = 0
    private var masterTrimUnchangedSnapshotCount: UInt64 = 0
    private var masterTrimSuppressedNotificationCount: UInt64 = 0
    private var masterTrimPendingSinceNanoseconds: UInt64?
    private var masterTrimLastFlushLatencyMilliseconds = 0.0
    private var masterTrimMaximumFlushLatencyMilliseconds = 0.0
    private var masterTrimLastFlushWorkMilliseconds = 0.0
    private var masterTrimMaximumFlushWorkMilliseconds = 0.0
    private var masterGestureSuppressedMeterRefreshCount: UInt64 = 0
    private var masterGestureSuppressedStatusRefreshCount: UInt64 = 0
    /// A slider owns its local preview while it is being dragged. Suppress
    /// the secondary Master publisher during that gesture so a 40-channel
    /// Dolby reserve update cannot invalidate every visible Master observer
    /// for every coalesced trim flush. The final commit publishes once.
    private var masterControlEditInProgress = false
    private var calibrationRestoreRouterWasRunning = false
    private var calibrationRestoreFIRWetMix: Double?
    private var calibrationBassTrimSnapshot: [Double]?
    private var calibrationAdditionalAttenuationDBByOutput: [Double]?
    private var playbackOutputCorrections: [OutputPlaybackCorrection] = []
    private var playbackOutputCorrectionEnabled = false
    private var routingDerivedState = RoutingDerivedState()
    private var routingDerivedStateDirty = true
    private var attenuationDerivedState = AttenuationDerivedState()
    private var attenuationDerivedStateDirty = true
    /// Calibration, night and LFE safety do not change during a Router
    /// Master gesture. Keep their per-output sum cached so the 16 ms trim
    /// flush only applies the moving Master value and Dolby reserve.
    private var attenuationStaticBaseTrimDB: [Double] = []
    private var attenuationStaticBaseTrimStateDirty = true
    /// Master-preview-only cache.  It contains the largest LFE trim that is
    /// independent of the moving Master value, so a slider repaint can
    /// calculate the Dolby reserve as one scalar instead of rebuilding the
    /// complete 40-channel attenuation snapshot.
    private var dolbyLFEStaticBaseMaximumDB = 0.0
    private var dolbyLFEStaticBaseMaximumDirty = true
    private var outputTrimSnapshotAppliedToCurrentGraph = false
    /// The graph already owns the last published target snapshot.  Dolby
    /// alignment intentionally clamps several Master ranges to the same
    /// attenuation-only output values; avoid re-publishing an identical
    /// 40-channel command for every pointer event in those ranges.
    private var lastAppliedOutputTrimDB: [Double]?
    private var lastOutputTrimSubmissionCause = OutputTrimSubmissionCause.none
    private var previousOutputTrimContractFailureSignature: String?
    private var lastObservedFIRFallbackCount: UInt64 = 0
    private var lastObservedMatrixHeadroomProtectionGeneration: UInt64 = 0
    private var previousBlockViolationCounts: [Int: (
        matrix: UInt64,
        timing: UInt64,
        fir: UInt64,
        trim: UInt64,
        hardware: UInt64,
        hardwareOver: UInt64,
        hardwareNonFinite: UInt64,
        underrun: UInt64,
        dropped: UInt64,
        peakLimited: UInt64,
        peakGated: UInt64
    )] = [:]
    private var previousInputViolationCounts: [String: (
        capturedOver: UInt64,
        capturedNonFinite: UInt64,
        engineOver: UInt64,
        engineNonFinite: UInt64,
        dropped: UInt64,
        underrun: UInt64
    )] = [:]
    private var previousHighInputRingOccupancy = Set<String>()
    private var previousDeviceControlDiagnostics: [String: AudioDeviceControlRuntimeDiagnostics] = [:]
    /// Device-control diagnostics perform Core Audio property queries and are
    /// useful for observing external volume/mute changes, but they do not
    /// need to run at the same cadence as callback peaks. Keep the last
    /// coherent sample and refresh it at a lower control-plane rate so a
    /// long-running session does not repeatedly block the main run loop.
    private var cachedDeviceControlDiagnostics: [AudioDeviceControlRuntimeDiagnostics] = []
    private var deviceControlDiagnosticsNextRefreshUptime: TimeInterval = 0
    private var previousHardwareDeadlineMissCount: UInt64 = 0
    private var previousHardwareOverloadCount: UInt64 = 0
    private var incidentCaptureExportInProgress = false
    private var incidentCaptureExportedForCurrentArm = false
    private var incidentCaptureProcessingContext: AudioIncidentCaptureProcessingContext?
    private var lastCommittedMasterAttenuationDB = 0.0
    private let masterAttenuationDefaultsKey = "audioFlowMasterAttenuationDB"
    private let nightAttenuationDefaultsKey = "audioFlowNightAttenuationDB"
    private let lowFrequencySafetyDefaultsKey = "audioFlowLowFrequencySafetyAttenuationDB"
    private let lowFrequencySafetyEnabledDefaultsKey = "audioFlowLowFrequencySafetyEnabled"
    private let dolbyLFEBoostDefaultsKey = "dolbyLFEPlaybackAlignmentEnabled"

    private struct RoutingDerivedState {
        var routedOutputIndices: [Int] = []
        var outputRoles: [CalibrationChannelRole] = []
        var outputIsRouted: [Bool] = []
        var activeInputIndicesByOutput: [[Int]] = []
        var matrixAbsoluteGainSumByOutput: [Double] = []
        var correctionsByOutput: [OutputPlaybackCorrection?] = []
        var correctionsValid = true
        var lfeOutputIndices: [Int] = []
        var dolbyEligibleSourceInputs: [Int]?
    }

    private struct AttenuationDerivedState {
        var isValid = true
        var baseOutputTrimDB: [Double] = []
        var effectiveOutputTrimDB: [Double] = []
        var dolbyCommonReserveDB = 0.0
        var effectiveRouterMasterDB = 0.0
        var availableHeadroomDB = 0.0
    }

    init(persistence: ConfigurationStore = ConfigurationStore()) {
        self.persistence = persistence
        let defaults = UserDefaults.standard
        let savedMasterAttenuation = defaults.object(forKey: "audioFlowMasterAttenuationDB") == nil
            ? 0
            : defaults.double(forKey: "audioFlowMasterAttenuationDB")
        let savedNightAttenuation = defaults.object(forKey: "audioFlowNightAttenuationDB") == nil
            ? 0
            : defaults.double(forKey: "audioFlowNightAttenuationDB")
        let savedLowFrequencySafety =
            defaults.object(forKey: "audioFlowLowFrequencySafetyAttenuationDB") == nil
                ? OutputSafetyGainPolicy.defaultLowFrequencySafetyDecibels
                : defaults.double(forKey: "audioFlowLowFrequencySafetyAttenuationDB")
        // Keep the configured safety value for later use, but deliberately
        // default the additional LFE/SUB attenuation to disabled. This avoids
        // silently putting an old -18 dB guard in front of an active subwoofer
        // whose input threshold is already marginal.
        let savedLowFrequencySafetyEnabled =
            defaults.object(forKey: "audioFlowLowFrequencySafetyEnabled") == nil
                ? false
                : defaults.bool(forKey: "audioFlowLowFrequencySafetyEnabled")
        let initialMasterAttenuationDB = OutputSafetyGainPolicy.normalizedAttenuation(
            savedMasterAttenuation
        ) ?? 0
        masterControl = RouterMasterControlState(
            attenuationDB: initialMasterAttenuationDB
        )
        lastCommittedMasterAttenuationDB = initialMasterAttenuationDB
        nightAttenuationDB = OutputSafetyGainPolicy.normalizedAttenuation(
            savedNightAttenuation
        ) ?? 0
        lowFrequencySafetyAttenuationDB = OutputSafetyGainPolicy.normalizedAttenuation(
            savedLowFrequencySafety
        ) ?? OutputSafetyGainPolicy.defaultLowFrequencySafetyDecibels
        lowFrequencySafetyEnabled = savedLowFrequencySafetyEnabled
        dolbyLFEBoostRequested = defaults.bool(forKey: "dolbyLFEPlaybackAlignmentEnabled")
        dolbyLFEHeadroomMode = DolbyLFEHeadroomMode(
            rawValue: defaults.string(forKey: "dolbyLFEHeadroomMode") ?? ""
        ) ?? .fullAlignment
        let savedReferencePhon = defaults.object(forKey: "loudnessPreviewReferencePhon") == nil
            ? 80.0 : defaults.double(forKey: "loudnessPreviewReferencePhon")
        let savedBassMaximum = defaults.object(forKey: "loudnessPreviewBassMaximumDB") == nil
            ? 10.0 : defaults.double(forKey: "loudnessPreviewBassMaximumDB")
        let savedTrebleMaximum = defaults.object(forKey: "loudnessPreviewTrebleMaximumDB") == nil
            ? 3.0 : defaults.double(forKey: "loudnessPreviewTrebleMaximumDB")
        let savedRuntimeBackend = LoudnessRuntimeBackend(
            rawValue: defaults.string(forKey: "loudnessRuntimeBackend") ?? ""
        ) ?? .sosBiquad
        let savedLFEMode = LoudnessLFEMode(
            rawValue: defaults.string(forKey: "loudnessRuntimeLFEMode") ?? ""
        ) ?? .independentLowFrequency
        let savedLowMaximum = defaults.object(forKey: "loudnessRuntimeMaximumLowFrequencyDB") == nil
            ? 6.0 : defaults.double(forKey: "loudnessRuntimeMaximumLowFrequencyDB")
        loudnessRuntimeConfiguration = .init(
            enabled: defaults.bool(forKey: "loudnessRuntimeEnabled"),
            backend: savedRuntimeBackend,
            lfeMode: savedLFEMode,
            referencePhon: savedReferencePhon,
            targetPhon: min(
                savedReferencePhon,
                max(20, savedReferencePhon + initialMasterAttenuationDB)
            ),
            maximumBassBoostDB: savedBassMaximum,
            maximumTrebleBoostDB: savedTrebleMaximum,
            maximumLowFrequencyBoostDB: savedLowMaximum,
            availableHeadroomDB: 0,
            firTapCount: 129
        )
        configuration = persistence.load()
        catalog = AudioCatalog()
        do {
            controller = try AudioRouterController()
        } catch {
            fatalError("AudioMatrix DSP initialization failed: \(error.localizedDescription)")
        }

        applyDefaultDevicesIfNeeded()
        reconcileMatrixTopology()
        loadPersistedPlaybackCalibration()
        reloadMatrixRoutingProfiles()
        if dolbyLFEBoostRequested && dolbyLFEEligibleSourceInputs == nil {
            dolbyLFEBoostRequested = false
            defaults.set(false, forKey: dolbyLFEBoostDefaultsKey)
        }
        // Preserve the previous physical level when removing the old common
        // reserve. Migration is one-time and never raises playback volume.
        if defaults.integer(forKey: "dolbyLFEHeadroomPolicyVersion") < 1 {
            if dolbyLFEBoostActive {
                ensureDolbyLFEStaticPreviewState()
                let reserve = DolbyLFEGainPolicy.commonReserveDBForMasterPreview(
                    masterDB: masterAttenuationDB,
                    staticMaximumBaseTrimDB: dolbyLFEStaticBaseMaximumDB
                ) ?? 0
                masterControl.setAttenuationWithoutPublishing(max(-48, masterAttenuationDB - reserve))
                defaults.set(masterAttenuationDB, forKey: masterAttenuationDefaultsKey)
            }
            defaults.set(1, forKey: "dolbyLFEHeadroomPolicyVersion")
        }
        try? controller.matrixDSP.configure(
            inputCount: configuration.matrixInputCount,
            outputCount: configuration.matrixOutputCount
        )
        controller.matrixDSP.setAllGains(
            configuration.matrixGains,
            inputCount: configuration.matrixInputCount,
            outputCount: configuration.matrixOutputCount
        )

        catalog.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        catalog.$devices
            .dropFirst()
            .sink { [weak self] devices in
                guard let self else { return }
                self.invalidateRoutingDerivedState()
                self.applyAppRouting()
                if !self.controller.state.isRunning {
                    self.reconcileMatrixTopology()
                    return
                }
                let available = Set(devices.map(\.uid))
                let required = Set(
                    self.configuration.selectedInputDeviceUIDs
                        + self.configuration.selectedOutputDeviceUIDs
                )
                if !required.isSubset(of: available) {
                    self.controller.stopWithFailure(L("音訊裝置已拔除；Router 已安全停止。", "Audio device disconnected; Router stopped safely."))
                }
            }
            .store(in: &cancellables)
        catalog.$processes
            .dropFirst()
            .sink { [weak self] _ in self?.applyAppRouting() }
            .store(in: &cancellables)
        controller.objectWillChange
            .sink { [weak self] _ in
                self?.invalidateAttenuationDerivedState()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        lanControlServer.delegate = self
        lanControlServer.onStatusChange = { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                self.lanControlStatus = status.message
                switch status.phase {
                case .starting, .ready:
                    self.lanControlEnabled = true
                    self.lanControlURLs = status.urls
                case .failed, .stopped:
                    self.lanControlEnabled = false
                    self.lanControlURLs.removeAll()
                }
            }
        }

        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.updateMeters()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
        let statusTimer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                // Diagnostics and route-status snapshots are display-only.
                // Avoid querying Core Audio and publishing UI state while the
                // app is inactive; the audio graph continues independently.
                guard NSApp.isActive else { return }
                // A Master gesture is a high-priority pointer interaction.
                // Meter/diagnostic publication is display-only work and can
                // make Matrix Canvas compete with the slider on the main
                // run loop, especially while Dolby preview is enabled.
                // Audio processing continues on the realtime callbacks.
                if self.masterControlEditInProgress {
                    self.masterGestureSuppressedStatusRefreshCount &+= 1
                    return
                }
                self.refreshAppRouteStatuses()
                self.refreshRuntimeDiagnostics()
            }
        }
        RunLoop.main.add(statusTimer, forMode: .common)
        appStatusTimer = statusTimer

        let masterTrimTimer = DispatchSource.makeTimerSource(queue: .main)
        masterTrimTimer.setEventHandler { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.masterTrimFlushScheduled = false
                self.flushPendingMasterTrim()
            }
        }
        masterTrimTimer.resume()
        masterTrimFlushTimer = masterTrimTimer

        NotificationCenter.default.publisher(for: .appLanguageDidChange)
            .sink { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.refreshForLanguageChange()
                    }
                } else {
                    Task { @MainActor in
                        self?.refreshForLanguageChange()
                    }
                }
            }
            .store(in: &cancellables)

        applyAppRouting()
    }

    private func localizedStaticStatusUpdate(
        current: String,
        candidates: [(AppLanguage) -> String]
    ) -> String? {
        for candidate in candidates {
            if current == candidate(.zhHant) || current == candidate(.enUS) {
                let localized = candidate(AppLocalization.current)
                return localized == current ? nil : localized
            }
        }
        return nil
    }

    private func refreshForLanguageChange() {
        objectWillChange.send()

        let submissionCause: String
        if calibrationAudioActive {
            submissionCause = L("校準量測 graph（契約暫停）", "Calibration measurement graph (contract paused)")
        } else if controller.state.isRunning {
            submissionCause = lastOutputTrimSubmissionCause.title
        } else {
            submissionCause = L("Router 已停止", "Router stopped")
        }
        runtimeUI.refreshForLanguageChange(outputTrimSubmissionCause: submissionCause)

        let profileCount = matrixRoutingProfileLibrary.profiles.count
        let outputCount = configuration.matrixOutputCount
        if let updated = localizedStaticStatusUpdate(current: matrixRoutingProfileStatus, candidates: [
            { L("另存目前路由；選取 Profile 後按「套用」才會切換聲音。", "Save the current routing; select a Profile and click Apply to switch audio.", language: $0) },
            { L("已載入 \(profileCount) 個 Profile；選取後按套用。", "Loaded \(profileCount) profile(s); select one and click Apply.", language: $0) },
            { L("已重新命名；路由未改變。", "Renamed; routing unchanged.", language: $0) },
            { L("已刪除 Profile；目前播放路由保留。", "Profile deleted; current playback routing preserved.", language: $0) },
            { L("已還原套用前的路由；其他設定保留。", "Restored previous routing; other settings preserved.", language: $0) }
        ]) {
            matrixRoutingProfileStatus = updated
        }
        if let updated = localizedStaticStatusUpdate(current: bassManagementStatus, candidates: [
            { L("Bass Management 尚未接入播放。", "Bass Management is not attached to playback yet.", language: $0) },
            { L("Bass Management 已停用。", "Bass Management disabled.", language: $0) },
            { L("已停用，設定保留。", "Disabled; settings preserved.", language: $0) },
            { L("設定已保存；下次啟動 Router 時接入分頻或比較預留。", "Settings saved; crossover or comparison headroom will engage next time Router starts.", language: $0) },
            { L("分頻關閉 · 比較乾路沿用整合預留與輸出峰值保護。", "Crossover off · Comparison dry path retains integrated headroom and output peak protection.", language: $0) }
        ]) {
            bassManagementStatus = updated
        }
        if let updated = localizedStaticStatusUpdate(current: loudnessRuntimeStatus, candidates: [
            { L("等響度 realtime 尚未套用。", "Realtime equal-loudness not applied yet.", language: $0) },
            { L("等待 Router 運作後套用。", "Waiting for Router to start before applying.", language: $0) },
            { L("旁路。", "Bypassed.", language: $0) },
            { L("旁路尚未套用。", "Bypass not applied yet.", language: $0) },
            { L("尚無 routed output；loudness 旁路 · 0 / \(outputCount) ch。", "No routed output; loudness bypassed · 0 / \(outputCount) ch.", language: $0) },
            { L("尚無 routed output，但旁路尚未套用。", "No routed output, and bypass is not applied yet.", language: $0) },
            { L("背景設計中…", "Designing in background…", language: $0) }
        ]) {
            loudnessRuntimeStatus = updated
        }
        if let updated = localizedStaticStatusUpdate(current: incidentCaptureStatus, candidates: [
            { L("尚未啟動隨機雜音捕捉。", "Random noise capture not started.", language: $0) },
            { L("尚未啟動環形錄音；請先按「開始捕捉」。", "Ring capture is not running; click Start Capture first.", language: $0) },
            { L("Router 尚未運作，無法開始捕捉。", "Router is not running; cannot start capture.", language: $0) }
        ]) {
            incidentCaptureStatus = updated
        }
        if let updated = localizedStaticStatusUpdate(current: lanControlStatus, candidates: [
            { L("內網控制未啟用。", "LAN control disabled.", language: $0) },
            { L("正在啟動內網控制頁面…", "Starting LAN control page…", language: $0) }
        ]) {
            lanControlStatus = updated
        }
    }

    var state: RouterRunState { controller.state }
    var topologyLocked: Bool { controller.state.isRunning || controller.state == .starting }
    var playbackCalibrationEnabled: Bool { playbackOutputCorrectionEnabled }

    private func invalidateRoutingDerivedState() {
        routingDerivedStateDirty = true
        attenuationDerivedStateDirty = true
        attenuationStaticBaseTrimStateDirty = true
        dolbyLFEStaticBaseMaximumDirty = true
    }

    private func invalidateAttenuationDerivedState() {
        attenuationDerivedStateDirty = true
    }

    private func ensureAttenuationStaticBaseTrimState() {
        guard attenuationStaticBaseTrimStateDirty else { return }
        ensureRoutingDerivedState()

        let outputCount = configuration.matrixOutputCount
        guard outputCount > 0 else {
            attenuationStaticBaseTrimDB.removeAll(keepingCapacity: true)
            attenuationStaticBaseTrimStateDirty = false
            return
        }

        var staticBase = Array(repeating: 0.0, count: outputCount)
        for output in 0..<outputCount {
            let correction = routingDerivedState.correctionsByOutput.indices.contains(output)
                ? routingDerivedState.correctionsByOutput[output]
                : nil
            guard let value = OutputSafetyGainPolicy.composedDecibels(
                calibration: playbackOutputCorrectionEnabled
                    ? Double(correction?.levelTrimDB ?? 0) : 0,
                master: 0,
                night: nightAttenuationDB,
                lowFrequencySafety: effectiveLowFrequencySafetyAttenuationDB,
                isLowFrequency: correction?.role.isLowFrequency == true
            ) else {
                attenuationStaticBaseTrimDB.removeAll(keepingCapacity: true)
                attenuationStaticBaseTrimStateDirty = false
                return
            }
            staticBase[output] = value
        }
        attenuationStaticBaseTrimDB = staticBase
        attenuationStaticBaseTrimStateDirty = false
    }

    /// Builds the read-mostly routing facts used by the UI and safety policy
    /// in one pass. These values used to rescan the full dense Matrix from
    /// SwiftUI computed properties on every Router Master slider event. The
    /// audio graph still owns the live coefficients; this cache is only a
    /// control-plane view of the current topology.
    private func ensureRoutingDerivedState() {
        guard routingDerivedStateDirty else { return }
        let inputCount = configuration.matrixInputCount
        let outputCount = configuration.matrixOutputCount
        var activeInputsByOutput = Array(repeating: [Int](), count: outputCount)
        var gainSums = Array(repeating: 0.0, count: outputCount)
        var routed = [Int]()
        for output in 0..<outputCount {
            let base = output * inputCount
            for input in 0..<inputCount {
                let index = base + input
                guard configuration.matrixGains.indices.contains(index) else { continue }
                let gain = configuration.matrixGains[index]
                let absoluteGain = Double(abs(gain))
                gainSums[output] += absoluteGain
                if absoluteGain > 0.001 {
                    activeInputsByOutput[output].append(input)
                }
            }
            if !activeInputsByOutput[output].isEmpty {
                routed.append(output)
            }
        }

        var correctionsByOutput = [OutputPlaybackCorrection?](
            repeating: nil,
            count: outputCount
        )
        var correctionsValid = true
        for correction in playbackOutputCorrections {
            guard let output = matrixOutputIndex(for: correction.endpoint),
                  (0..<outputCount).contains(output),
                  correctionsByOutput[output] == nil else {
                correctionsValid = false
                continue
            }
            correctionsByOutput[output] = correction
        }
        let roles = correctionsByOutput.map { $0?.role ?? .fullRangeOther }
        let bassSub = bassManagedSubOutputIndex
        if let bassSub, gainSums.indices.contains(bassSub), !bassManagementSettings.mains.isEmpty {
            if !routed.contains(bassSub) { routed.append(bassSub); routed.sort() }
            gainSums[bassSub] = max(1, gainSums[bassSub])
        }
        let lfeOutputs = roles.indices.filter { roles[$0] == .lfe }
        var dolbyRoles = roles
        if let bassSub = bassGainManagedSubOutputIndex, dolbyRoles.indices.contains(bassSub), bassManagementSettings.routeLFE { dolbyRoles[bassSub] = .lfe }
        let eligibleSources = DolbyLFEGainPolicy.eligibleSourceInputs(
            gains: configuration.matrixGains,
            inputCount: inputCount,
            outputRoles: dolbyRoles
        )
        routingDerivedState = RoutingDerivedState(
            routedOutputIndices: routed,
            outputRoles: roles,
            outputIsRouted: activeInputsByOutput.enumerated().map { !$0.element.isEmpty || routed.contains($0.offset) },
            activeInputIndicesByOutput: activeInputsByOutput,
            matrixAbsoluteGainSumByOutput: gainSums,
            correctionsByOutput: correctionsByOutput,
            correctionsValid: correctionsValid,
            lfeOutputIndices: lfeOutputs,
            dolbyEligibleSourceInputs: eligibleSources
        )
        routingDerivedStateDirty = false
    }

    /// Rebuilds only the Master-independent portion of the Dolby preview.
    /// For a fixed topology, max(clamp(offset_i + master)) is equal to
    /// clamp(max(offset_i) + master), so the exact common reserve can be
    /// derived from one cached scalar.  This is deliberately separate from
    /// ensureAttenuationDerivedState(), which still owns the complete output
    /// trim snapshot used by the audio graph.
    private func ensureDolbyLFEStaticPreviewState() {
        guard dolbyLFEStaticBaseMaximumDirty else { return }
        ensureAttenuationStaticBaseTrimState()

        var maximum = OutputSafetyGainPolicy.minimumDecibels
        var found = false
        for output in routingDerivedState.lfeOutputIndices {
            if output == bassGainManagedSubOutputIndex { continue }
            guard attenuationStaticBaseTrimDB.indices.contains(output),
                  routingDerivedState.outputIsRouted[output] else { continue }
            let staticBase = max(OutputSafetyGainPolicy.minimumDecibels,
                                 attenuationStaticBaseTrimDB[output] + (lowFrequencyAlignmentDB(for: output) ?? 0))
            maximum = found ? max(maximum, staticBase) : staticBase
            found = true
        }
        dolbyLFEStaticBaseMaximumDB = found ? maximum : 0
        dolbyLFEStaticBaseMaximumDirty = false
    }

    /// Lightweight value used only while a Master slider is being dragged.
    /// The normal committed value remains effectiveRouterMasterDB and is
    /// still backed by the full attenuation snapshot.
    func previewEffectiveRouterMasterDB(forUserMaster value: Double) -> Double {
        guard let master = OutputSafetyGainPolicy.normalizedAttenuation(value) else {
            return effectiveRouterMasterDB
        }
        return min(master, masterUpperLimitDB) + firHeadroomAttenuationDB
    }

    /// Computes all attenuation-dependent values once for the current
    /// control-plane state. These values are read by several SwiftUI pages;
    /// keeping them as a snapshot avoids rescanning every LFE role and output
    /// for each label while the Router Master slider is moving.
    private func ensureAttenuationDerivedState() {
        guard attenuationDerivedStateDirty else { return }
        ensureRoutingDerivedState()
        ensureAttenuationStaticBaseTrimState()

        let outputCount = configuration.matrixOutputCount
        guard outputCount > 0,
              attenuationStaticBaseTrimDB.count == outputCount else {
            attenuationDerivedState = AttenuationDerivedState()
            attenuationDerivedState.isValid = false
            attenuationDerivedStateDirty = false
            return
        }

        let actualMaster = min(masterAttenuationDB, masterUpperLimitDB)
        let baseTrims = attenuationStaticBaseTrimDB.enumerated().map { output, staticTrim in
            let legacyTrim = max(OutputSafetyGainPolicy.minimumDecibels,
                                 min(OutputSafetyGainPolicy.maximumDecibels, staticTrim + actualMaster))
            return LowFrequencyLevelAlignment.applying(lowFrequencyAlignmentDB(for: output),
                                                       toLegacyTrimDB: legacyTrim)
        }

        let dolbyActive = dolbyLFEBoostRequested
            && routingDerivedState.dolbyEligibleSourceInputs != nil
        var effectiveTrims = baseTrims
        if dolbyActive {
            for output in routingDerivedState.lfeOutputIndices
            where routingDerivedState.outputIsRouted[output] && output != bassGainManagedSubOutputIndex {
                effectiveTrims[output] = baseTrims[output] + DolbyLFEGainPolicy.alignmentDB
            }
        }

        attenuationDerivedState = AttenuationDerivedState(
            isValid: true,
            baseOutputTrimDB: baseTrims,
            effectiveOutputTrimDB: effectiveTrims,
            dolbyCommonReserveDB: 0,
            effectiveRouterMasterDB: actualMaster + firHeadroomAttenuationDB,
            availableHeadroomDB: routingDerivedState.routedOutputIndices
                .map { loudnessHeadroomDB(forOutput: $0, finalTrimDB: effectiveTrims[$0]) }
                .min() ?? 0
        )
        attenuationDerivedStateDirty = false
    }

    var routedOutputIndices: [Int] {
        ensureRoutingDerivedState()
        return routingDerivedState.routedOutputIndices
    }

    func playbackCorrection(forOutput output: Int) -> OutputPlaybackCorrection? {
        ensureRoutingDerivedState()
        guard routingDerivedState.correctionsByOutput.indices.contains(output) else {
            return nil
        }
        return routingDerivedState.correctionsByOutput[output]
    }

    func matrixActiveInputCount(forOutput output: Int) -> Int {
        ensureRoutingDerivedState()
        guard routingDerivedState.activeInputIndicesByOutput.indices.contains(output) else {
            return 0
        }
        return routingDerivedState.activeInputIndicesByOutput[output].count
    }

    func matrixActiveInputLabels(forOutput output: Int) -> [String] {
        ensureRoutingDerivedState()
        guard routingDerivedState.activeInputIndicesByOutput.indices.contains(output) else {
            return []
        }
        return routingDerivedState.activeInputIndicesByOutput[output].compactMap { input in
            return inputLabels.indices.contains(input) ? inputLabels[input] : "IN \(input + 1)"
        }
    }

    func matrixActiveInputIndices(forOutput output: Int) -> [Int] {
        ensureRoutingDerivedState()
        guard routingDerivedState.activeInputIndicesByOutput.indices.contains(output) else {
            return []
        }
        return routingDerivedState.activeInputIndicesByOutput[output]
    }

    func matrixAbsoluteGainSum(forOutput output: Int) -> Double {
        ensureRoutingDerivedState()
        guard routingDerivedState.matrixAbsoluteGainSumByOutput.indices.contains(output) else {
            return 0
        }
        return routingDerivedState.matrixAbsoluteGainSumByOutput[output]
    }

    private func lowFrequencyAlignmentDB(for output: Int) -> Double? {
        guard playbackOutputCorrectionEnabled,
              routingDerivedState.correctionsByOutput.indices.contains(output),
              let correction = routingDerivedState.correctionsByOutput[output],
              correction.role.isLowFrequency else { return nil }
        return correction.lowFrequencyAlignmentDB
    }

    func integratedBassPeakBound(forOutput output: Int) -> Double? {
        guard controller.state.isRunning, !calibrationAudioActive else { return nil }
        ensureRoutingDerivedState()
        guard let bound = controller.matrixDSP.integratedBassPeakBound(
            output: output, matrixRowBounds: routingDerivedState.matrixAbsoluteGainSumByOutput
        ), bound.isFinite, bound > 0 else { return nil }
        return bound
    }

    private func loudnessHeadroomDB(forOutput output: Int, finalTrimDB: Double) -> Double {
        let peakBoundDB = integratedBassPeakBound(forOutput: output).map { max(0, 20 * log10($0)) } ?? 0
        return max(0, -finalTrimDB - peakBoundDB)
    }

    func gainLedger(forOutput output: Int) -> OutputGainLedger? {
        guard routedOutputIndices.contains(output), !calibrationAudioActive,
              let finalTrim = effectiveOutputTrimDB(forOutput: output) else { return nil }
        let correction = playbackCorrection(forOutput: output)
        let isLow = correction?.role.isLowFrequency == true
        let isLFE = correction?.role == .lfe
        return .init(output: output, masterDB: min(masterAttenuationDB, masterUpperLimitDB),
                     calibrationDB: playbackCalibrationEnabled ? Double(correction?.levelTrimDB ?? 0) : 0,
                     nightDB: nightAttenuationDB,
                     subSafetyDB: isLow ? effectiveLowFrequencySafetyAttenuationDB : 0,
                     dolbyDB: dolbyLFEBoostActive && isLFE && output != bassGainManagedSubOutputIndex ? 10 : 0,
                     dolbyMode: dolbyLFEHeadroomMode, finalOutputTrimDB: finalTrim,
                     matrixAbsoluteGainSum: matrixAbsoluteGainSum(forOutput: output),
                     loudnessPeakBudgetDB: lfeLoudnessPeakBudgetDB.indices.contains(output)
                        ? lfeLoudnessPeakBudgetDB[output] : 0,
                     firReferences: controller.firGainLedgerReferences(forOutput: output),
                     bassPreTrimDB: bassManagementSettings.requiresPlaybackStage && controller.state.isRunning
                        ? controller.matrixDSP.bassTrimDB(output: output) : nil,
                     bassLFEFormatGainDB: output == bassGainManagedSubOutputIndex
                        ? (bassManagementSettings.routeLFE && dolbyLFEBoostRequested ? 10 : 0) : nil,
                     lowFrequencyAlignmentDB: lowFrequencyAlignmentDB(for: output),
                     integratedBassPeakBound: integratedBassPeakBound(forOutput: output))
    }

    /// The currently audible FIR bank's common pre-trim, expressed as a
    /// logical Router Master offset. The FIR DSP still owns the actual gain;
    /// this value is descriptive and is used to keep ISO/loudness references
    /// aligned with what reaches the speakers.
    var firHeadroomAttenuationDB: Double {
        let diagnostics = controller.playbackFIRDiagnostics
        guard diagnostics.installed,
              diagnostics.targetWetMix >= 0.5,
              let deployment = controller.stagedFIRPlaybackDeployment else {
            return 0
        }
        return deployment.commonHeadroomAttenuationDB
    }

    /// Per-output FIR pre-trim used when a measurement temporarily bypasses
    /// the realtime FIR bank. This is intentionally not added to normal
    /// output trims, because the live bank already applies it.
    func firHeadroomAttenuationDB(forOutput output: Int) -> Double {
        let diagnostics = controller.playbackFIRDiagnostics
        guard diagnostics.installed,
              diagnostics.targetWetMix >= 0.5,
              let deployment = controller.stagedFIRPlaybackDeployment else {
            return 0
        }
        return deployment.headroomAttenuationDB(forLogicalOutput: output)
    }

    var effectiveRouterMasterDB: Double {
        ensureAttenuationDerivedState()
        return attenuationDerivedState.effectiveRouterMasterDB
    }

    var masterTrimRuntimeDiagnostics: MasterTrimRuntimeDiagnostics {
        .init(
            changedRequestCount: masterTrimChangedRequestCount,
            flushCount: masterTrimFlushCount,
            snapshotSubmissionCount: masterTrimSnapshotSubmissionCount,
            unchangedSnapshotCount: masterTrimUnchangedSnapshotCount,
            publishedNotificationCount: masterControl.notificationCount,
            suppressedNotificationCount: masterTrimSuppressedNotificationCount,
            isPending: masterTrimApplyPending,
            isEditing: masterControlEditInProgress,
            lastFlushLatencyMilliseconds: masterTrimLastFlushLatencyMilliseconds,
            maximumFlushLatencyMilliseconds: masterTrimMaximumFlushLatencyMilliseconds,
            lastFlushWorkMilliseconds: masterTrimLastFlushWorkMilliseconds,
            maximumFlushWorkMilliseconds: masterTrimMaximumFlushWorkMilliseconds,
            suppressedMeterRefreshCount: masterGestureSuppressedMeterRefreshCount,
            suppressedStatusRefreshCount: masterGestureSuppressedStatusRefreshCount
        )
    }

    /// Only dedicated LFE outputs with exclusive source inputs can
    /// receive the playback-format offset. A mixed physical SUB would also
    /// contain redirected main bass and cannot be boosted as a whole.
    var dolbyLFEEligibleSourceInputs: [Int]? {
        ensureRoutingDerivedState()
        return routingDerivedState.dolbyEligibleSourceInputs
    }

    var dolbyLFEBoostActive: Bool {
        dolbyLFEBoostRequested && dolbyLFEEligibleSourceInputs != nil
    }

    var dolbyLFECommonReserveDB: Double {
        ensureAttenuationDerivedState()
        return attenuationDerivedState.dolbyCommonReserveDB
    }

    var masterUpperLimitDB: Double {
        guard dolbyLFEBoostActive, dolbyLFEHeadroomMode == .fullAlignment else { return 0 }
        ensureDolbyLFEStaticPreviewState()
        let maximum = routingDerivedState.lfeOutputIndices.filter {
            routingDerivedState.outputIsRouted.indices.contains($0)
                && routingDerivedState.outputIsRouted[$0]
                && attenuationStaticBaseTrimDB.indices.contains($0)
                && $0 != bassGainManagedSubOutputIndex
        }.map {
            attenuationStaticBaseTrimDB[$0]
                + (lfeLoudnessPeakBudgetDB.indices.contains($0) ? lfeLoudnessPeakBudgetDB[$0] : 0)
        }.max()
        guard let maximum else { return 0 }
        return max(-48, min(0, -DolbyLFEGainPolicy.alignmentDB - maximum))
    }

    private func releaseRetiredLFEPeakBudgetIfSettled() {
        guard let pending = pendingLFEPeakBudget else { return }
        let live = controller.loudnessDiagnostics
        guard live.processedBlockCount > pending.afterBlock,
              live.backendRawValue == pending.backend,
              live.transitionFramesRemaining == 0,
              live.pendingFIRBank == Int(UInt32.max),
              live.pendingSOSBank == Int(UInt32.max),
              live.currentFIRBank == live.targetFIRBank,
              live.currentSOSBank == live.targetSOSBank else { return }
        if let bank = pending.bank {
            let current = pending.backend == 2 ? live.currentFIRBank : live.currentSOSBank
            guard current == Int(bank) else { return }
        }
        lfeLoudnessPeakBudgetDB = pending.values
        if pending.backend != 0 { loudnessPeakBudgetsByBackend[pending.backend] = pending.values }
        pendingLFEPeakBudget = nil
        invalidateAttenuationDerivedState()
        masterControl.notifyDerivedValuesChanged()
        if let designedPhon = pending.targetPhon, loudnessRuntimeConfiguration.enabled {
            let nowPhon = min(loudnessRuntimeConfiguration.referencePhon,
                max(20, loudnessRuntimeConfiguration.referencePhon + effectiveRouterMasterDB))
            if abs(designedPhon - nowPhon) > 0.25 { applyRuntimeLoudness() }
        }
    }

    private func lfePlaybackModes(outputCount: Int) -> [UInt32] {
        ensureRoutingDerivedState()
        var modes = Array(repeating: UInt32(0), count: outputCount)
        guard dolbyLFEBoostActive, !calibrationAudioActive else { return modes }
        for output in routingDerivedState.lfeOutputIndices
        where modes.indices.contains(output) && routingDerivedState.outputIsRouted[output] && output != bassGainManagedSubOutputIndex {
            modes[output] = dolbyLFEHeadroomMode == .fullAlignment ? 1 : 2
        }
        return modes
    }

    var dolbyLFEProtectionStatus: String {
        let lanes = runtimeUI.outputTrimDiagnostics.filter { $0.lfeProtectionMode != 0 && !$0.integratedBassHeadroom }
        let gated = lanes.reduce(UInt64(0)) { $0 + $1.lfeGatedBlockCount }
        if gated > 0 { return L("⚠ LFE 保護曾阻斷 \(gated) 個異常 block；請檢查 Audio Flow。", "⚠ LFE protection blocked \(gated) abnormal block(s); check Audio Flow.") }
        let count = lanes.reduce(UInt64(0)) { $0 + $1.lfeLimitedSampleCount }
        let reduction = lanes.map(\.lfeReductionDB).max() ?? 0
        let expectedMode: UInt32 = dolbyLFEHeadroomMode == .fullAlignment ? 1 : 2
        if controller.state.isRunning && lanes.contains(where: { $0.lfeProtectionMode != expectedMode }) {
            return L("LFE 保護切換中；舊正增益 ramp 結束前仍保留峰值限制。", "LFE protection switching; peak limiting stays active until the prior positive-gain ramp settles.")
        }
        if dolbyLFEHeadroomMode == .lfePeakLimited {
            return String(format: L("LFE 限制目前 %.1f dB · 累計 %llu samples；其他聲道不受限制器影響。", "LFE limiting currently %.1f dB · %llu samples total; other channels are not limited."), reduction, count)
        }
        return String(format: L("完整 +10；Master 上限 %+.1f dB · 無額外共同保留量（已含實際 Loudness 峰值預算）。", "Full +10; Master ceiling %+.1f dB · no extra common reserve (actual Loudness peak budget included)."), masterUpperLimitDB)
    }

    func setDolbyLFEHeadroomMode(_ mode: DolbyLFEHeadroomMode) {
        guard !calibrationAudioActive, mode != dolbyLFEHeadroomMode else { return }
        dolbyLFEHeadroomMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "dolbyLFEHeadroomMode")
        invalidateAttenuationDerivedState()
        if masterAttenuationDB > masterUpperLimitDB {
            setAndCommitMasterAttenuationDB(masterUpperLimitDB)
        }
        applyAttenuationOnlyOutputTrim(cause: .dolbyLFE)
        appendAudioFlowEvent(.info, L("Dolby headroom 模式：", "Dolby headroom mode: ") + mode.title)
        if loudnessRuntimeConfiguration.enabled { applyRuntimeLoudness() }
    }

    private func submitPlaybackTrim(_ decibels: [Double]) -> Bool {
        controller.setLFEPlaybackSnapshotDB(decibels, modes: lfePlaybackModes(outputCount: decibels.count))
    }

    func setDolbyLFEBoostEnabled(_ enabled: Bool) {
        guard !calibrationAudioActive else { return }
        if bassManagementSettings.requiresPlaybackStage && controller.state.isRunning && !bassRestartReady {
            appendAudioFlowEvent(.warning, L("請等待 FIR／A-B 切換穩定後再切換 Dolby。", "Wait for the FIR / A-B transition to settle before toggling Dolby."))
            return
        }
        guard !enabled || dolbyLFEEligibleSourceInputs != nil else {
            appendAudioFlowEvent(.warning, L("Dolby LFE +10 dB 未啟用：需要專屬的 LFE 角色輸出與不送往其他聲道的來源。", "Dolby LFE +10 dB not enabled: requires a dedicated LFE-role output and a source not routed to other channels."))
            return
        }
        dolbyLFEBoostRequested = enabled
        UserDefaults.standard.set(enabled, forKey: dolbyLFEBoostDefaultsKey)
        invalidateAttenuationDerivedState()
        if enabled && masterAttenuationDB > masterUpperLimitDB {
            setAndCommitMasterAttenuationDB(masterUpperLimitDB)
        }
        appendAudioFlowEvent(
            .info,
            enabled
                ? L("Dolby LFE 數位播放對齊 +10 dB 已啟用。", "Dolby LFE +10 dB digital playback alignment enabled.")
                : L("Dolby LFE 數位播放對齊已關閉。", "Dolby LFE digital playback alignment disabled.")
        )
        applyAttenuationOnlyOutputTrim(cause: .dolbyLFE)
        if loudnessRuntimeConfiguration.enabled {
            applyRuntimeLoudness()
        }
        if bassManagementSettings.requiresPlaybackStage && controller.state.isRunning {
            startMatrixRouter(preserveFIRWetMix: true)
        }
    }

    var effectiveLowFrequencySafetyAttenuationDB: Double {
        lowFrequencySafetyEnabled ? lowFrequencySafetyAttenuationDB : 0
    }

    private func baseOutputTrimDB(forOutput output: Int) -> Double? {
        ensureAttenuationDerivedState()
        guard attenuationDerivedState.isValid,
              attenuationDerivedState.baseOutputTrimDB.indices.contains(output) else {
            return nil
        }
        return attenuationDerivedState.baseOutputTrimDB[output]
    }

    func effectiveOutputTrimDB(forOutput output: Int) -> Double? {
        ensureAttenuationDerivedState()
        guard attenuationDerivedState.isValid,
              attenuationDerivedState.effectiveOutputTrimDB.indices.contains(output) else {
            return nil
        }
        return attenuationDerivedState.effectiveOutputTrimDB[output]
    }

    func setMasterAttenuationDB(_ value: Double) {
        releaseRetiredLFEPeakBudgetIfSettled()
        guard let requested = OutputSafetyGainPolicy.normalizedAttenuation(value) else { return }
        let normalized = min(requested, masterUpperLimitDB)
        guard normalized != masterAttenuationDB else { return }
        masterControl.setAttenuationWithoutPublishing(normalized)
        masterTrimApplyPending = true
        masterTrimChangedRequestCount &+= 1
        if masterTrimPendingSinceNanoseconds == nil {
            masterTrimPendingSinceNanoseconds = DispatchTime.now().uptimeNanoseconds
        }

        // While the router is running, defer the expensive snapshot rebuild
        // to one reusable, short-deadline timer.  The isolated control event
        // remains immediate, and the final value is synchronously flushed by
        // commitMasterAttenuationPersistence() for slider release/menu/LAN.
        if controller.state.isRunning {
            scheduleMasterTrimFlush()
        } else {
            flushPendingMasterTrim()
        }
    }

    func beginMasterControlEditing() {
        masterControlEditInProgress = true
    }

    func endMasterControlEditing() {
        guard masterControlEditInProgress else {
            commitMasterAttenuationPersistence()
            return
        }
        masterControlEditInProgress = false
        commitMasterAttenuationPersistence()
    }

    private func scheduleMasterTrimFlush() {
        guard !masterTrimFlushScheduled else { return }
        guard let masterTrimFlushTimer else {
            // The timer is created during init, but do not leave a changed
            // Master value pending forever if construction ever regresses.
            flushPendingMasterTrim()
            return
        }
        masterTrimFlushScheduled = true
        masterTrimFlushTimer.schedule(
            deadline: .now() + .milliseconds(16),
            repeating: .never,
            leeway: .milliseconds(2)
        )
    }

    /// Applies only the latest pending Master value.  This method is called
    /// on the main actor by the reusable timer or synchronously at commit.
    private func flushPendingMasterTrim() {
        guard masterTrimApplyPending else { return }
        masterTrimApplyPending = false
        masterTrimFlushCount &+= 1
        if let pendingSince = masterTrimPendingSinceNanoseconds {
            let now = DispatchTime.now().uptimeNanoseconds
            let latency = Double(now >= pendingSince ? now - pendingSince : 0) / 1_000_000
            masterTrimLastFlushLatencyMilliseconds = latency
            masterTrimMaximumFlushLatencyMilliseconds = max(
                masterTrimMaximumFlushLatencyMilliseconds,
                latency
            )
            masterTrimPendingSinceNanoseconds = nil
        }
        invalidateAttenuationDerivedState()
        let workStart = DispatchTime.now().uptimeNanoseconds
        if controller.state.isRunning {
            applyAttenuationOnlyOutputTrim(cause: .routerMaster)
        } else {
            // Keep stopped UI values coherent without attempting an AUHAL
            // command.  The next start will build the same snapshot again.
            ensureAttenuationDerivedState()
        }
        let workEnd = DispatchTime.now().uptimeNanoseconds
        let workLatency = Double(workEnd >= workStart ? workEnd - workStart : 0) / 1_000_000
        masterTrimLastFlushWorkMilliseconds = workLatency
        masterTrimMaximumFlushWorkMilliseconds = max(
            masterTrimMaximumFlushWorkMilliseconds,
            workLatency
        )
        // Hold this secondary notification during a drag. The local slider
        // preview remains responsive while the other Master observers stay
        // quiet; programmatic changes still publish at the end of a flush.
        if !masterControlEditInProgress {
            masterControl.notifyDerivedValuesChanged()
        } else {
            masterTrimSuppressedNotificationCount &+= 1
        }
    }

    /// A Master drag needs an immediate output trim, but a realtime loudness
    /// stage is a bank design/transaction operation. It is scheduled only
    /// after the UI commits a drag (or an explicit LAN/menu set), so pointer
    /// movement never creates or cancels a task. The short settle interval
    /// still lets the final output-trim ramp finish before bank work begins.
    private func scheduleLoudnessApplyAfterMasterChange() {
        loudnessMasterApplyTask?.cancel()
        loudnessMasterApplyTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(180))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.loudnessMasterApplyTask = nil
            self.applyRuntimeLoudness()
        }
    }

    /// Commits a Master change when a UI control reports that the user
    /// finished dragging. The hot path never allocates a persistence or
    /// logging task; button and LAN callers can use the set-and-commit helper.
    func commitMasterAttenuationPersistence() {
        flushPendingMasterTrim()
        UserDefaults.standard.set(masterAttenuationDB, forKey: masterAttenuationDefaultsKey)
        guard masterAttenuationDB != lastCommittedMasterAttenuationDB else { return }
        lastCommittedMasterAttenuationDB = masterAttenuationDB
        appendAudioFlowEvent(
            .info,
            String(format: L("Router Master 衰減設為 %.1f dB", "Router Master attenuation set to %.1f dB"), masterAttenuationDB)
        )
        if loudnessRuntimeConfiguration.enabled {
            scheduleLoudnessApplyAfterMasterChange()
        }
        // Intermediate drag notifications are suppressed; publish the
        // settled value once so the other controls and menu-bar label catch
        // up after the final trim snapshot is installed.
        masterControl.notifyDerivedValuesChanged()
    }

    func setAndCommitMasterAttenuationDB(_ value: Double) {
        setMasterAttenuationDB(value)
        commitMasterAttenuationPersistence()
    }

    var loudnessOutputRoles: [CalibrationChannelRole] {
        ensureRoutingDerivedState()
        return routingDerivedState.outputRoles
    }

    var loudnessEnabledOutputChannels: [Bool] {
        ensureRoutingDerivedState()
        return routingDerivedState.outputIsRouted
    }

    var loudnessEnabledOutputCount: Int {
        loudnessEnabledOutputChannels.reduce(into: 0) { count, enabled in
            if enabled { count += 1 }
        }
    }

    var loudnessAvailableHeadroomDB: Double {
        ensureAttenuationDerivedState()
        return attenuationDerivedState.availableHeadroomDB
    }

    var canToggleLoudnessRuntime: Bool { !calibrationAudioActive && controller.state != .starting }

    func setLoudnessRuntimeEnabled(_ enabled: Bool) {
        guard canToggleLoudnessRuntime, enabled != loudnessRuntimeConfiguration.enabled else { return }
        setLoudnessRuntimeConfiguration(loudnessRuntimeConfiguration.settingEnabled(enabled))
    }

    func retryLoudnessRuntimeApply() {
        guard canToggleLoudnessRuntime else { return }
        setLoudnessRuntimeConfiguration(loudnessRuntimeConfiguration)
    }

    func setLoudnessRuntimeConfiguration(_ configuration: LoudnessRuntimeConfiguration) {
        loudnessMasterApplyTask?.cancel()
        loudnessMasterApplyTask = nil
        let normalized = configuration.normalized
        loudnessRuntimeConfiguration = normalized
        UserDefaults.standard.set(normalized.enabled, forKey: "loudnessRuntimeEnabled")
        guard !calibrationAudioActive else { return }
        applyRuntimeLoudness()
    }

    private func applyRuntimeLoudness() {
        loudnessApplyGeneration &+= 1
        let generation = loudnessApplyGeneration
        loudnessApplyTask?.cancel()
        loudnessApplyTask = nil

        loudnessRuntimeApplyPhase = .idle
        loudnessRuntimeCommandBlockCount = nil

        guard controller.state.isRunning,
              !calibrationAudioActive,
              case .running(let sampleRate, _) = controller.state else {
            loudnessRuntimeStatus = loudnessRuntimeConfiguration.enabled
                ? L("等待 Router 運作後套用。", "Waiting for Router to start before applying.")
                : L("旁路。", "Bypassed.")
            return
        }
        guard loudnessOutputRoles.count == controller.matrixDSP.outputChannelCount else {
            loudnessRuntimeApplyPhase = .failed
            loudnessRuntimeStatus = L("等響度聲道與 Router 不符；未更新目前 stage，請檢查裝置並重試。", "Equal-loudness channel count does not match Router; current stage unchanged—check devices and retry.")
            return
        }
        var runtimeConfiguration = loudnessRuntimeConfiguration
        runtimeConfiguration.targetPhon = min(
            runtimeConfiguration.referencePhon,
            max(20, runtimeConfiguration.referencePhon + effectiveRouterMasterDB)
        )
        runtimeConfiguration.availableHeadroomDB = loudnessAvailableHeadroomDB

        let roles = loudnessOutputRoles
        let enabledOutputChannels = loudnessEnabledOutputChannels
        let outputHeadroomDB = (0..<roles.count).map { output in
            loudnessHeadroomDB(forOutput: output, finalTrimDB: effectiveOutputTrimDB(forOutput: output) ?? 0)
        }
        let bassLevelOffsets = (0..<roles.count).map {
            bassManagementSettings.requiresPlaybackStage ? controller.matrixDSP.bassTrimDB(output: $0) : 0
        }
        guard runtimeConfiguration.enabled else {
            let beforeBlock = controller.loudnessDiagnostics.processedBlockCount
            let applied = controller.applyLoudness(
                configuration: runtimeConfiguration,
                outputRoles: roles
            )
            loudnessRuntimeStatus = applied ? L("旁路。", "Bypassed.") : L("旁路尚未套用。", "Bypass not applied yet.")
            loudnessRuntimeApplyPhase = applied ? .idle : .failed
            if applied {
                loudnessRuntimeCommandBlockCount = beforeBlock
                pendingLFEPeakBudget = (Array(repeating: 0, count: roles.count), 0, nil, beforeBlock, nil)
            }
            if !applied {
                appendAudioFlowEvent(.warning, L("等響度 realtime stage 尚未旁路；保留目前播放路徑。", "Realtime equal-loudness stage not bypassed yet; keeping current playback path."))
            }
            return
        }

        // Do not stage a bank when Matrix has no active crosspoint. In that
        // state there may be no playback callback to consume the pending
        // transaction, so a later Router Master change would be rejected as
        // "bank busy" even though no routed output can use the stage.
        guard enabledOutputChannels.contains(true) else {
            var bypassConfiguration = runtimeConfiguration
            bypassConfiguration.enabled = false
            let beforeBlock = controller.loudnessDiagnostics.processedBlockCount
            let applied = controller.applyLoudness(
                configuration: bypassConfiguration,
                outputRoles: roles
            )
            loudnessRuntimeStatus = applied
                ? L("尚無 routed output；loudness 旁路 · 0 / \(configuration.matrixOutputCount) ch。", "No routed output; loudness bypassed · 0 / \(configuration.matrixOutputCount) ch.")
                : L("尚無 routed output，但旁路尚未套用。", "No routed output, and bypass is not applied yet.")
            loudnessRuntimeApplyPhase = applied ? .idle : .failed
            if applied { loudnessRuntimeCommandBlockCount = beforeBlock }
            if !applied {
                appendAudioFlowEvent(.warning, L("沒有 Matrix routing；等響度 stage 旁路失敗。", "No Matrix routing; failed to bypass equal-loudness stage."))
            }
            return
        }

        loudnessRuntimeStatus = L("背景設計中…", "Designing in background…")
        loudnessRuntimeApplyPhase = .pending
        loudnessApplyTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let filters = await Task.detached(priority: .userInitiated) {
                LoudnessFilterDesigner.design(
                    configuration: runtimeConfiguration,
                    outputRoles: roles,
                    sampleRate: sampleRate,
                    enabledOutputChannels: enabledOutputChannels,
                    availableHeadroomDBByOutput: outputHeadroomDB,
                    fixedLevelOffsetDBByOutput: bassLevelOffsets
                )
            }.value
            guard !Task.isCancelled else { return }
            let newPeakBudget = await Task.detached(priority: .userInitiated) {
                roles.indices.map {
                    enabledOutputChannels[$0]
                        ? filters.samplePeakBoundDB(output: $0, backend: runtimeConfiguration.backend) : 0
                }
            }.value
            guard !Task.isCancelled, let self,
                  self.loudnessApplyGeneration == generation else { return }
            let oldPeakBudget = self.lfeLoudnessPeakBudgetDB
            let oldPendingBudget = self.pendingLFEPeakBudget
            let backendID: UInt32 = runtimeConfiguration.backend == .fir ? 2 : 1
            let dormantBudget = self.loudnessPeakBudgetsByBackend[backendID] ?? []
            guard newPeakBudget.allSatisfy({ $0.isFinite && $0 <= 38 }) else {
                self.loudnessRuntimeStatus = L("LFE Loudness sample-peak 預算過大；保留上一份曲線。", "LFE Loudness sample-peak budget too large; keeping previous curve.")
                self.loudnessRuntimeApplyPhase = .failed
                return
            }
            self.lfeLoudnessPeakBudgetDB = LoudnessPeakBudgetPolicy.reservation(
                active: oldPeakBudget, dormant: dormantBudget, proposed: newPeakBudget)
            // A previous commit must not release this new reservation while
            // we are waiting for the final output ramp to settle.
            self.pendingLFEPeakBudget = nil
            self.invalidateAttenuationDerivedState()
            if self.dolbyLFEBoostActive && self.dolbyLFEHeadroomMode == .fullAlignment {
                self.applyAttenuationOnlyOutputTrim(cause: .dolbyLFE)
                // Do not publish a boosting bank before the attenuation ramp
                // actually completes. Silence/paused callbacks are not proof.
                var settled = false
                for _ in 0..<200 {
                    guard !Task.isCancelled, self.loudnessApplyGeneration == generation else { return }
                    if self.controller.outputLevelTrimsSettled { settled = true; break }
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                }
                guard settled else {
                    self.loudnessRuntimeStatus = L("等待 LFE trim ramp 超時；未發布新曲線，保留安全預算。", "Timed out waiting for LFE trim ramp; new curve not published, keeping safety reserve.")
                    self.loudnessRuntimeApplyPhase = .failed
                    return
                }
            }
            var applied = false
            var failure = L("未知原因", "Unknown error")
            for attempt in 0..<8 {
                guard !Task.isCancelled else { return }
                let outcome = await MainActor.run { () -> (Bool, String) in
                    guard self.loudnessApplyGeneration == generation,
                          self.controller.state.isRunning,
                          !self.calibrationAudioActive else {
                        return (false, L("套用要求已過期", "Apply request expired"))
                    }
                    let beforeBlock = self.controller.loudnessDiagnostics.processedBlockCount
                    let didApply = self.controller.applyLoudness(
                        configuration: runtimeConfiguration,
                        filters: filters,
                        enabledOutputChannels: enabledOutputChannels
                    )
                    if didApply {
                        self.recordedLoudnessDesigns.append(.init(generation: generation,
                            configuration: runtimeConfiguration, filters: filters))
                        let backend = runtimeConfiguration.backend
                        let keep = Set(self.recordedLoudnessDesigns.filter { $0.configuration.backend == backend }
                            .suffix(2).map(\.id))
                        self.recordedLoudnessDesigns.removeAll { $0.configuration.backend == backend && !keep.contains($0.id) }
                        self.programRecording.retainLoudness(self.recordedLoudnessDesigns)
                        self.loudnessRuntimeCommandBlockCount = beforeBlock
                        let prior = self.loudnessPeakBudgetsByBackend[backendID] ?? []
                        // Retain dormant backend history too: when switching
                        // back it can be mixed with the newly staged bank.
                        self.loudnessPeakBudgetsByBackend[backendID] = LoudnessPeakBudgetPolicy.reservation(
                            active: prior, dormant: [], proposed: newPeakBudget)
                        self.pendingLFEPeakBudget = (
                            newPeakBudget,
                            runtimeConfiguration.backend == .fir ? 2 : 1,
                            self.controller.loudnessLastCommittedBank,
                            self.controller.loudnessDiagnostics.processedBlockCount,
                            runtimeConfiguration.targetPhon
                        )
                    }
                    return (
                        didApply,
                        self.controller.loudnessLastApplyFailure ?? L("未知原因", "Unknown error")
                    )
                }
                applied = outcome.0
                failure = outcome.1
                if applied || !failure.contains("bank transaction") || attempt == 7 {
                    break
                }
                await MainActor.run {
                    guard self.loudnessApplyGeneration == generation else { return }
                    self.loudnessRuntimeStatus = L("等待 \(runtimeConfiguration.backend.shortTitle) bank transition…", "Waiting for \(runtimeConfiguration.backend.shortTitle) bank transition…")
                }
                do {
                    try await Task.sleep(for: .milliseconds(120))
                } catch {
                    return
                }
            }
            await MainActor.run {
                guard self.loudnessApplyGeneration == generation,
                      self.controller.state.isRunning,
                      !self.calibrationAudioActive else {
                    return
                }
                self.loudnessRuntimeStatus = applied
                    ? L("已套用 \(runtimeConfiguration.backend.shortTitle) · \(self.loudnessEnabledOutputCount) routed ch。", "Applied \(runtimeConfiguration.backend.shortTitle) · \(self.loudnessEnabledOutputCount) routed ch.")
                    : L("套用失敗：\(failure)；保留上一份 loudness stage。", "Apply failed: \(failure); keeping previous loudness stage.")
                self.loudnessRuntimeApplyPhase = applied ? .idle : .failed
                if !applied {
                    if self.controller.loudnessLastCommittedBank == nil {
                        self.lfeLoudnessPeakBudgetDB = oldPeakBudget
                        self.pendingLFEPeakBudget = oldPendingBudget
                        self.invalidateAttenuationDerivedState()
                    }
                    self.appendAudioFlowEvent(
                        .warning,
                        L("等響度 realtime stage 套用失敗：\(failure)；保留目前播放路徑。", "Realtime equal-loudness stage apply failed: \(failure); keeping current playback path.")
                    )
                }
            }
        }
    }

    private func cancelRuntimeLoudnessApply() {
        loudnessRuntimeApplyPhase = .idle
        loudnessRuntimeCommandBlockCount = nil
        loudnessApplyGeneration &+= 1
        loudnessApplyTask?.cancel()
        loudnessApplyTask = nil
        loudnessMasterApplyTask?.cancel()
        loudnessMasterApplyTask = nil
        loudnessRuntimeStatus = loudnessRuntimeConfiguration.enabled
            ? L("等待 Router 運作後套用。", "Waiting for Router to start before applying.")
            : L("旁路。", "Bypassed.")
    }

    func setLANControlEnabled(_ enabled: Bool) {
        if enabled {
            do {
                let urls = try lanControlServer.start()
                lanControlEnabled = true
                lanControlURLs = urls
                lanControlStatus = L("正在啟動內網控制頁面…", "Starting LAN control page…")
                appendAudioFlowEvent(.info, L("內網 LAN 控制頁面啟動中。", "LAN control page starting."))
            } catch {
                lanControlEnabled = false
                lanControlURLs.removeAll()
                lanControlStatus = L("內網控制啟動失敗：\(error.localizedDescription)", "Failed to start LAN control: \(error.localizedDescription)")
                appendAudioFlowEvent(.warning, lanControlStatus)
            }
        } else {
            lanControlServer.stop()
            lanControlEnabled = false
            lanControlURLs.removeAll()
            lanControlStatus = L("內網控制未啟用。", "LAN control disabled.")
            appendAudioFlowEvent(.info, L("內網 LAN 控制頁面已關閉。", "LAN control page stopped."))
        }
    }

    func lanControlResponse(for request: LANHTTPRequest) -> LANHTTPResponse {
        guard !lanControlServer.token.isEmpty,
              request.queryItems["token"] == lanControlServer.token else {
            return LANHTTPResponse.text("LAN control token required", statusCode: 401)
        }

        if request.method == "OPTIONS" {
            return LANHTTPResponse(
                statusCode: 204,
                contentType: "text/plain; charset=utf-8",
                body: Data(),
                extraHeaders: [
                    "Access-Control-Allow-Origin": "*",
                    "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
                    "Access-Control-Allow-Headers": "Content-Type"
                ]
            )
        }

        if request.method == "GET", request.path == "/mcp" {
            return LANHTTPResponse(contentType: "text/html; charset=utf-8", body: Data(mcpControlHTML.utf8))
        }
        if request.method == "GET", request.path == "/api/mcp" {
            guard let calibrationMCP else { return lanControlErrorResponse(L("Calibration 尚未準備完成。", "Calibration is not ready yet."), statusCode: 503) }
            if let id = request.queryItems["event"] {
                guard let event = calibrationMCP.events.first(where: { $0.id.uuidString == id }) else { return lanControlErrorResponse(L("找不到此操作紀錄。", "Activity event not found."), statusCode: 404) }
                return lanControlJSONResponse((try? MCPJSON.object(event) as? [String: Any]) ?? [:])
            }
            if let id = request.queryItems["job"] {
                guard let job = calibrationMCP.jobs.first(where: { $0.id.uuidString == id }) else { return lanControlErrorResponse(L("找不到此工作。", "Job not found."), statusCode: 404) }
                return lanControlJSONResponse((try? MCPJSON.object(job) as? [String: Any]) ?? [:])
            }
            var snapshot = calibrationMCP.snapshot(includeTools: request.queryItems["tools"] == "1")
            snapshot["language"] = AppLocalization.current.htmlLang
            return lanControlJSONResponse(snapshot)
        }
        // Stop remains reachable while a measurement holds the audio lock.
        if request.method == "POST", request.path == "/api/mcp/stop" {
            guard let calibrationMCP else { return lanControlErrorResponse(L("Calibration 尚未準備完成。", "Calibration is not ready yet."), statusCode: 503) }
            calibrationMCP.stopFromViewer()
            return lanControlJSONResponse(["state": "stopping"])
        }

        // Display disabling is not authorization: enforce locks server-side too.
        if request.method == "POST", calibrationAudioActive || controller.state == .starting {
            return lanControlErrorResponse(L("量測／Router 啟動中，遠端音訊控制暫時鎖定。", "Remote audio controls are temporarily locked while measuring or starting Router."), statusCode: 409)
        }
        switch (request.method, request.path) {
        case ("GET", "/"):
            return LANHTTPResponse(
                contentType: "text/html; charset=utf-8",
                body: Data(lanControlHTML.utf8)
            )
        case ("GET", "/api/state"):
            return lanControlStateResponse(includeMeters: request.queryItems["meters"] != "0")
        case ("GET", "/api/controls"):
            return lanControlJSONResponse(lanControlQuickSnapshot(includeMeters: request.queryItems["meters"] != "0"))
        case ("POST", "/api/quick"):
            guard let command = try? JSONDecoder().decode(LANQuickCommand.self, from: request.body) else {
                return lanControlErrorResponse(L("快捷指令無效；開關必須為 true／false，策略必須是已知選項。", "Invalid quick command; switches must be true/false and policies must be valid options."), statusCode: 400)
            }
            let wasRunning = controller.state.isRunning
            switch command {
            case .loudness(let enabled): setLoudnessRuntimeEnabled(enabled)
            case .retryLoudness: retryLoudnessRuntimeApply()
            case .bass(let enabled):
                setBassManagementEnabled(enabled)
                guard bassManagementSettings.enabled == enabled,
                      !wasRunning || controller.state.isRunning else {
                    return lanControlErrorResponse(bassManagementStatus, statusCode: 409)
                }
            case .bassComparison(let enabled):
                setBassComparisonLevelMatch(enabled)
                guard bassManagementSettings.comparisonLevelMatch == enabled,
                      !wasRunning || controller.state.isRunning else {
                    return lanControlErrorResponse(bassManagementStatus, statusCode: 409)
                }
            case .dolby(let enabled):
                guard !bassManagementSettings.requiresPlaybackStage || !wasRunning || bassRestartReady else {
                    return lanControlErrorResponse(L("請等待 FIR／A-B 切換穩定後再切換 Dolby。", "Wait for the FIR / A-B transition to settle before toggling Dolby."), statusCode: 409)
                }
                guard !enabled || dolbyLFEEligibleSourceInputs != nil else {
                    return lanControlErrorResponse(L("Dolby +10 需要專屬的 LFE 來源與輸出 routing。", "Dolby +10 requires dedicated LFE source and output routing."), statusCode: 409)
                }
                if enabled != dolbyLFEBoostRequested { setDolbyLFEBoostEnabled(enabled) }
                guard !wasRunning || controller.state.isRunning else {
                    return lanControlErrorResponse(L("Dolby 設定已保存，但 Router 重建失敗；請查看 App。", "Dolby setting saved, but Router rebuild failed; check the app."), statusCode: 409)
                }
            case .dolbyMode(let mode): setDolbyLFEHeadroomMode(mode)
            case .emergencySub: emergencyAttenuateLowFrequency()
            case .subEnabled(let enabled): setLowFrequencySafetyEnabled(enabled)
            case .subAttenuation(let db): setLowFrequencySafetyAttenuationDB(db)
            case .routingProfile(let id):
                guard applyMatrixRoutingProfile(id: id) else {
                    return lanControlErrorResponse(matrixRoutingProfileStatus, statusCode: 409)
                }
            }
            return lanControlStateResponse()
        case ("POST", "/api/master"):
            guard let object = lanControlJSONObject(from: request.body),
                  let number = object["db"] as? NSNumber,
                  number.doubleValue.isFinite else {
                return lanControlErrorResponse(L("db 必須是有限數值。", "db must be a finite number."), statusCode: 400)
            }
            setAndCommitMasterAttenuationDB(number.doubleValue)
            return lanControlStateResponse()
        case ("POST", "/api/router"):
            guard !calibrationAudioActive,
                  let object = lanControlJSONObject(from: request.body),
                  let running = object["running"] as? Bool else {
                return lanControlErrorResponse(
                    calibrationAudioActive
                        ? L("校準音訊進行中，暫不接受遠端啟停。", "Calibration audio is active; remote start/stop is temporarily unavailable.")
                        : L("running 必須是布林值。", "running must be a boolean."),
                    statusCode: 409
                )
            }
            if running != controller.state.isRunning {
                if running {
                    startMatrixRouter()
                } else {
                    stop()
                }
            }
            return lanControlStateResponse()
        case ("POST", "/api/matrix"):
            guard let object = lanControlJSONObject(from: request.body),
                  let input = object["input"] as? NSNumber,
                  let output = object["output"] as? NSNumber,
                  let gainDB = object["gainDB"] as? NSNumber,
                  gainDB.doubleValue.isFinite else {
                return lanControlErrorResponse(
                    L("input、output、gainDB 參數無效。", "Invalid input, output, or gainDB parameters."),
                    statusCode: 400
                )
            }
            guard setRemoteMatrixGain(
                input: input.intValue,
                output: output.intValue,
                gainDB: gainDB.doubleValue
            ) else {
                return lanControlErrorResponse(
                    L("Matrix crosspoint 被拒絕；請檢查聲道範圍、FIR headroom 或 Router 狀態。", "Matrix crosspoint rejected; check channel range, FIR headroom, or Router state."),
                    statusCode: 409
                )
            }
            return lanControlStateResponse()
        default:
            return LANHTTPResponse.text("Not found", statusCode: 404)
        }
    }

    private func lanControlStateResponse(includeMeters: Bool = false) -> LANHTTPResponse {
        let inputCount = inputChannelCount
        let outputCount = outputChannelCount
        var activeRoutes: [[String: Any]] = []
        for output in 0..<outputCount {
            for input in 0..<inputCount {
                let index = output * inputCount + input
                guard configuration.matrixGains.indices.contains(index) else { continue }
                let gain = configuration.matrixGains[index]
                guard abs(gain) > 0.001 else { continue }
                activeRoutes.append([
                    "input": input,
                    "output": output,
                    "gainDB": Double(GainScale.decibels(fromLinear: gain))
                ])
            }
        }

        var matrix: [String: Any] = [
            "inputCount": inputCount,
            "outputCount": outputCount,
            "inputLabels": inputLabels,
            "outputLabels": outputLabels,
            "activeRoutes": activeRoutes,
            "gainsDB": NSNull()
        ]
        if inputCount > 0,
           outputCount > 0,
           inputCount * outputCount <= 16_384 {
            matrix["gainsDB"] = configuration.matrixGains.map {
                Double(GainScale.decibels(fromLinear: $0))
            }
        }

        var snapshot = lanControlQuickSnapshot(includeMeters: includeMeters)
        snapshot.merge([
            "state": state.label,
            "running": state.isRunning,
            "sampleRate": configuration.sampleRate,
            "bufferFrames": configuration.bufferFrameSize,
            "masterDB": masterAttenuationDB,
            "masterUpperLimitDB": masterUpperLimitDB,
            "effectiveMasterDB": effectiveRouterMasterDB,
            "nightDB": nightAttenuationDB,
            "lowFrequencySafetyDB": lowFrequencySafetyAttenuationDB,
            "lowFrequencySafetyEnabled": lowFrequencySafetyEnabled,
            "effectiveLowFrequencySafetyDB": effectiveLowFrequencySafetyAttenuationDB,
            "safeSumEnabled": configuration.safeSumEnabled,
            "matrix": matrix
        ], uniquingKeysWith: { _, value in value })
        return lanControlJSONResponse(snapshot)
    }

    /// Small read-only payload; no matrix scan or reconciling FIR getter.
    /// Meters read atomic DSP values on demand, independent of foreground UI publication.
    private func lanControlQuickSnapshot(includeMeters: Bool) -> [String: Any] {
        let locked = calibrationAudioActive || controller.state == .starting
        let levels = LANMeterSnapshot.read(matrix: controller.matrixDSP,
            available: includeMeters && controller.state.isRunning && !calibrationAudioActive,
            inputCount: includeMeters ? inputChannelCount : 0, outputCount: includeMeters ? outputChannelCount : 0)
        let loudnessDiagnostics = (!NSApp.isActive && controller.state.isRunning)
            ? controller.loudnessDiagnostics
            : runtimeUI.loudnessDiagnostics
        let loudness = LoudnessQuickControlState.resolve(configuration: loudnessRuntimeConfiguration,
            running: controller.state.isRunning, measuring: calibrationAudioActive,
            routedOutputCount: loudnessEnabledOutputCount, phase: loudnessRuntimeApplyPhase,
            diagnostics: loudnessDiagnostics, afterCommandBlock: loudnessRuntimeCommandBlockCount)
        return [
            "language": AppLocalization.current.htmlLang,
            "state": state.label, "running": state.isRunning,
            "masterDB": masterAttenuationDB, "masterUpperLimitDB": masterUpperLimitDB,
            "effectiveMasterDB": effectiveRouterMasterDB,
            "inputMeters": levels.inputs, "outputMeters": levels.outputs,
            "metersIncluded": includeMeters,
            "metersAvailable": controller.state.isRunning && !calibrationAudioActive,
            "controlsLocked": locked,
            "routingProfiles": matrixRoutingProfileLibrary.profiles.map { ["id": $0.id.uuidString, "name": $0.name] },
            "routingProfileAppliedID": matrixRoutingAppliedProfileID?.uuidString ?? "",
            "routingProfileStatus": matrixRoutingProfileStatus,
            "routingProfilesAvailable": !matrixRoutingProfileLoadFailed,
            "lockReason": locked ? L("量測／Router 啟動中，控制暫時鎖定。", "Controls temporarily locked while measuring or starting Router.") : "",
            "quick": [
                "loudness": ["enabled": loudnessRuntimeConfiguration.enabled, "label": loudness.label,
                    "backend": loudnessRuntimeConfiguration.backend.shortTitle, "status": loudnessRuntimeStatus,
                    "needsAttention": loudness.needsAttention, "canToggle": canToggleLoudnessRuntime],
                "bass": ["enabled": bassManagementSettings.enabled,
                    "comparison": bassManagementSettings.comparisonLevelMatch,
                    "label": bassManagementQuickStateLabel, "status": bassManagementStatus,
                    "configured": bassManagementSettings.subEndpoint != nil,
                    "canToggle": canQuickToggleBassManagement],
                "dolby": ["enabled": dolbyLFEBoostRequested, "active": dolbyLFEBoostActive,
                    "eligible": dolbyLFEEligibleSourceInputs != nil,
                    "mode": dolbyLFEHeadroomMode.rawValue, "status": dolbyLFEProtectionStatus,
                    "canToggle": !locked && (!bassManagementSettings.requiresPlaybackStage || canQuickToggleBassManagement)],
                "subSafety": ["enabled": lowFrequencySafetyEnabled, "db": effectiveLowFrequencySafetyAttenuationDB,
                    "configuredDB": lowFrequencySafetyAttenuationDB]
            ]
        ]
    }

    private func lanControlJSONObject(from data: Data) -> [String: Any]? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            return nil
        }
        return dictionary
    }

    private func lanControlJSONResponse(
        _ object: [String: Any],
        statusCode: Int = 200
    ) -> LANHTTPResponse {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else {
            return LANHTTPResponse.text("Unable to encode state", statusCode: 500)
        }
        return LANHTTPResponse(
            statusCode: statusCode,
            body: data,
            extraHeaders: ["Access-Control-Allow-Origin": "*"]
        )
    }

    private func lanControlErrorResponse(
        _ message: String,
        statusCode: Int
    ) -> LANHTTPResponse {
        lanControlJSONResponse(["error": message], statusCode: statusCode)
    }

    func setNightAttenuationDB(_ value: Double) {
        guard let normalized = OutputSafetyGainPolicy.normalizedAttenuation(value) else { return }
        guard normalized != nightAttenuationDB else { return }
        nightAttenuationDB = normalized
        UserDefaults.standard.set(normalized, forKey: nightAttenuationDefaultsKey)
        invalidateAttenuationDerivedState()
        attenuationStaticBaseTrimStateDirty = true
        dolbyLFEStaticBaseMaximumDirty = true
        appendAudioFlowEvent(.info, String(format: L("夜間全域衰減設為 %.1f dB", "Night global attenuation set to %.1f dB"), normalized))
        applyAttenuationOnlyOutputTrim(cause: .nightMode)
        if loudnessRuntimeConfiguration.enabled { applyRuntimeLoudness() }
    }

    func setLowFrequencySafetyEnabled(_ enabled: Bool) {
        guard enabled != lowFrequencySafetyEnabled else { return }
        lowFrequencySafetyEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: lowFrequencySafetyEnabledDefaultsKey)
        invalidateAttenuationDerivedState()
        attenuationStaticBaseTrimStateDirty = true
        dolbyLFEStaticBaseMaximumDirty = true
        appendAudioFlowEvent(
            enabled ? .safety : .info,
            enabled
                ? String(
                    format: L("LFE / SUB 額外安全衰減已啟用（目前設定 %.1f dB）", "Extra LFE / SUB safety attenuation enabled (currently %.1f dB)"),
                    lowFrequencySafetyAttenuationDB
                )
                : String(
                    format: L("LFE / SUB 額外安全衰減已停用；保留設定值 %.1f dB", "Extra LFE / SUB safety attenuation disabled; keeping %.1f dB"),
                    lowFrequencySafetyAttenuationDB
                )
        )
        applyAttenuationOnlyOutputTrim(cause: .lowFrequencySafety)
        if loudnessRuntimeConfiguration.enabled { applyRuntimeLoudness() }
    }

    func setLowFrequencySafetyAttenuationDB(_ value: Double) {
        guard let normalized = OutputSafetyGainPolicy.normalizedAttenuation(value) else { return }
        guard normalized != lowFrequencySafetyAttenuationDB else { return }
        lowFrequencySafetyAttenuationDB = normalized
        UserDefaults.standard.set(normalized, forKey: lowFrequencySafetyDefaultsKey)
        invalidateAttenuationDerivedState()
        attenuationStaticBaseTrimStateDirty = true
        dolbyLFEStaticBaseMaximumDirty = true
        appendAudioFlowEvent(
            .safety,
            String(
                format: L("LFE / SUB 額外安全衰減設定為 %.1f dB（%@）", "Extra LFE / SUB safety attenuation set to %.1f dB (%@)"),
                normalized,
                lowFrequencySafetyEnabled ? L("作用中", "Active") : L("目前停用", "Disabled")
            )
        )
        applyAttenuationOnlyOutputTrim(cause: .lowFrequencySafety)
        if loudnessRuntimeConfiguration.enabled { applyRuntimeLoudness() }
    }

    func emergencyAttenuateLowFrequency() {
        if !lowFrequencySafetyEnabled {
            setLowFrequencySafetyEnabled(true)
        }
        setLowFrequencySafetyAttenuationDB(-48)
    }

    func resetAudioFlowHeldPeaks() {
        controller.resetOutputPostTrimHeldPeaks()
        audioFlowPeakResetDate = Date()
        previousBlockViolationCounts.removeAll()
        previousInputViolationCounts.removeAll()
        previousHighInputRingOccupancy.removeAll()
        appendAudioFlowEvent(.info, L("已重設 post-trim held peaks。", "Reset post-trim held peaks."))
        refreshRuntimeDiagnostics()
    }

    func markAudioFlowIncident() {
        appendAudioFlowEvent(.warning, L("使用者標記：目前正在發生隨機雜音。", "User marker: random noise occurring now."))
        let state = controller.incidentCaptureDiagnostics.state
        if state == .recording || state == .freezeRequested {
            if controller.freezeIncidentCapture() {
                incidentCaptureStatus = L("已標記事件，正在凍結最近 10 秒的雙點波形…", "Incident marked; freezing the last 10 seconds of two-point waveforms…")
            }
        } else if state != .frozen {
            incidentCaptureStatus = L("尚未啟動環形錄音；請先按「開始捕捉」。", "Ring capture is not running; click Start Capture first.")
        }
        refreshRuntimeDiagnostics()
    }

    func armLowFrequencyNoiseCapture() {
        guard controller.state.isRunning else {
            incidentCaptureStatus = L("Router 尚未運作，無法開始捕捉。", "Router is not running; cannot start capture.")
            return
        }
        guard !calibrationAudioActive else {
            incidentCaptureStatus = L("校準音訊進行中，暫不啟動雜音捕捉。", "Calibration audio is active; noise capture cannot start now.")
            return
        }
        guard let output = routedOutputIndices.first(where: {
            playbackCorrection(forOutput: $0)?.role.isLowFrequency == true
        }) ?? routedOutputIndices.first else {
            incidentCaptureStatus = L("Matrix 沒有啟用中的輸出路徑。", "Matrix has no active output route.")
            return
        }
        let activeInputs = matrixActiveInputIndices(forOutput: output)
        guard let input = activeInputs.first(where: {
            inputLabels.indices.contains($0)
                && inputLabels[$0].localizedCaseInsensitiveContains("BlackHole")
        }) ?? activeInputs.first else {
            incidentCaptureStatus = L("選定輸出沒有啟用中的 Matrix input。", "Selected output has no active Matrix input.")
            return
        }
        guard let processingContext = makeIncidentCaptureProcessingContext(
            input: input,
            output: output
        ) else {
            incidentCaptureStatus = L("無法凍結目前 routing／DSP 狀態；未啟動捕捉。", "Unable to snapshot current routing / DSP state; capture not started.")
            return
        }
        guard controller.startIncidentCapture(inputChannel: input, outputChannel: output) else {
            incidentCaptureStatus = L("捕捉器忙碌或尚未就緒；若已標記事件，請等待檔案保存完成。", "Capture buffer is busy or not ready; if an incident was marked, wait for the file to finish saving.")
            return
        }
        incidentCaptureProcessingContext = processingContext
        incidentCaptureExportedForCurrentArm = false
        latestIncidentCaptureURL = nil
        let inputName = inputLabels.indices.contains(input) ? inputLabels[input] : "IN \(input + 1)"
        let outputName = outputLabels.indices.contains(output) ? outputLabels[output] : "OUT \(output + 1)"
        let limitations = processingContext.scalarComparisonAmbiguities
        let classificationMode = limitations.isEmpty
            ? L("透明單一路徑，可做 Router 定責", "Transparent single path; eligible for Router attribution")
            : L("將保存證據，但定責受限：\(limitations.map(\.rawValue).joined(separator: ","))", "Evidence will be saved, but attribution is limited: \(limitations.map(\.rawValue).joined(separator: ","))")
        incidentCaptureStatus = L("環形錄音中：\(inputName) ↔ \(outputName) · \(classificationMode)。聽到雜音後立即按「標記並保存」。", "Ring recording: \(inputName) ↔ \(outputName) · \(classificationMode). Click Mark & Save as soon as you hear noise.")
        appendAudioFlowEvent(
            .info,
            L("已啟動 10 秒隨機雜音捕捉：IN \(input + 1)（Matrix 前／ASRC 後）與 OUT \(output + 1)（post-trim）· \(classificationMode)。", "Started 10 s random noise capture: IN \(input + 1) (pre-Matrix / post-ASRC) and OUT \(output + 1) (post-trim) · \(classificationMode).")
        )
    }

    private func makeIncidentCaptureProcessingContext(
        input: Int,
        output: Int
    ) -> AudioIncidentCaptureProcessingContext? {
        guard (0..<inputChannelCount).contains(input),
              (0..<outputChannelCount).contains(output) else { return nil }
        let matrixIndex = output * inputChannelCount + input
        guard configuration.matrixGains.indices.contains(matrixIndex) else { return nil }

        let correction = playbackOutputCorrectionEnabled
            ? playbackCorrection(forOutput: output)
            : nil
        let outputTrimTarget: Double
        if let snapshot = lastAppliedOutputTrimDB,
           snapshot.indices.contains(output) {
            outputTrimTarget = snapshot[output]
        } else if runtimeUI.outputTrimDiagnostics.indices.contains(output) {
            outputTrimTarget = runtimeUI.outputTrimDiagnostics[output].targetDecibels
        } else {
            outputTrimTarget = .nan
        }
        let fir = controller.playbackFIRDiagnostics
        let loudness = controller.loudnessDiagnostics
        return .init(
            activeMatrixInputCount: matrixActiveInputCount(forOutput: output),
            selectedMatrixGain: Double(configuration.matrixGains[matrixIndex]),
            outputTrimTargetDecibels: outputTrimTarget,
            outputPolarityInverted: correction?.invertPolarity ?? false,
            outputDelayMilliseconds: Double(correction?.delayMilliseconds ?? 0),
            outputPhaseAlignmentEnabled: correction?.phaseEnabled ?? false,
            playbackFIRInstalled: fir.installed,
            realtimeLoudnessEnabled: loudness.backendRawValue != 0
                && loudness.enabledChannelCount > 0,
            bassManagementEnabled: bassManagementSettings.requiresPlaybackStage
        )
    }
    var inputChannelCount: Int { configuration.matrixInputCount }
    var outputChannelCount: Int { configuration.matrixOutputCount }
    var selectedInputChannels: Set<Int> { Set(selectedCells.map(\.input)) }
    var selectedOutputChannels: Set<Int> { Set(selectedCells.map(\.output)) }

    var inputVisibilityGroups: [ChannelVisibilityGroup] {
        var groups: [ChannelVisibilityGroup] = []
        var offset = 0
        for uid in configuration.selectedInputDeviceUIDs {
            guard let device = catalog.devices.first(where: { $0.uid == uid }) else { continue }
            let end = min(inputChannelCount, offset + device.inputChannelCount)
            if offset < end {
                groups.append(.init(id: "input-device-\(uid)", name: device.name, channels: Array(offset..<end)))
            }
            offset = end
        }
        for bundleID in matrixAppBundleIDs where offset < inputChannelCount {
            let route = configuration.appRoutes.first(where: { $0.bundleID == bundleID })
            let name = catalog.processes.first(where: { $0.bundleID == bundleID })?.name
                ?? route?.displayName
                ?? bundleID
            let end = min(inputChannelCount, offset + 2)
            groups.append(.init(id: "input-app-\(bundleID)", name: name, channels: Array(offset..<end)))
            offset = end
        }
        return groups
    }

    var outputVisibilityGroups: [ChannelVisibilityGroup] {
        var groups: [ChannelVisibilityGroup] = []
        var offset = 0
        for uid in configuration.selectedOutputDeviceUIDs {
            guard let device = catalog.devices.first(where: { $0.uid == uid }) else { continue }
            let end = min(outputChannelCount, offset + device.outputChannelCount)
            if offset < end {
                groups.append(.init(id: "output-device-\(uid)", name: device.name, channels: Array(offset..<end)))
            }
            offset = end
        }
        return groups
    }

    var appRouteRows: [AppRouteRow] {
        var rows: [String: AppRouteRow] = [:]
        for route in configuration.appRoutes {
            rows[route.bundleID] = AppRouteRow(
                bundleID: route.bundleID,
                name: route.displayName,
                isProducingAudio: false
            )
        }
        for process in catalog.processes {
            rows[process.bundleID] = AppRouteRow(
                bundleID: process.bundleID,
                name: process.name,
                isProducingAudio: true
            )
        }
        return rows.values.sorted {
            if $0.isProducingAudio != $1.isProducingAudio { return $0.isProducingAudio }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    var inputLabels: [String] {
        paddedLabels(
            controller.state.isRunning ? controller.inputLabels : previewInputLabels(),
            count: inputChannelCount,
            prefix: "IN"
        )
    }

    var outputLabels: [String] {
        paddedLabels(
            controller.state.isRunning ? controller.outputLabels : previewOutputLabels(),
            count: outputChannelCount,
            prefix: "OUT"
        )
    }

    var selectedGain: Float {
        let index = selectedCell.output * inputChannelCount + selectedCell.input
        guard configuration.matrixGains.indices.contains(index) else { return 0 }
        return configuration.matrixGains[index]
    }

    var selectedDecibels: Float { GainScale.decibels(fromLinear: selectedGain) }
    var selectedIsInverted: Bool { selectedGain < 0 }

    func startOrStop() {
        if calibrationAudioActive {
            endCalibrationAudio()
            return
        }
        if controller.state.isRunning {
            cancelRuntimeLoudnessApply()
            controller.stop()
        } else {
            startMatrixRouter()
        }
    }

    func stop() {
        if calibrationAudioActive {
            endCalibrationAudio()
            return
        }
        cancelRuntimeLoudnessApply()
        controller.stop()
    }

    func beginCalibrationAudio(
        measurementInputUID: String,
        verificationFilterID: FIRFilterID? = nil,
        preserveCurrentOutputTrim: Bool = false,
        preserveActiveFIRHeadroom: Bool = false,
        preserveBassPlayback: Bool = false,
        preserveInstalledFIR: Bool = false,
        measurementFrameCapacity: Int? = nil
    ) throws {
        guard !programRecordingActive else { throw ProgramRecordingError(L("請先停止同步錄音，再開始發聲量測。", "Stop Program Recording before starting audible measurement.")) }
        guard !calibrationAudioActive else { return }
        guard let microphone = catalog.devices.first(where: {
            $0.uid == measurementInputUID && $0.inputChannelCount > 0
        }) else {
            throw NSError(
                domain: "AudioMatrixRouter.Calibration",
                code: 20,
                userInfo: [NSLocalizedDescriptionKey: L("找不到指定的量測麥克風。", "Selected measurement microphone not found.")]
            )
        }
        let outputs = configuration.selectedOutputDeviceUIDs.filter { uid in
            catalog.devices.contains { $0.uid == uid && $0.outputChannelCount > 0 }
        }
        guard !outputs.isEmpty else {
            throw NSError(
                domain: "AudioMatrixRouter.Calibration",
                code: 21,
                userInfo: [NSLocalizedDescriptionKey: L("Matrix 尚未選擇硬體輸出。", "No hardware output selected in Matrix.")]
            )
        }
        if let verificationFilterID {
            guard controller.stagedFIRPlaybackDeployment?.lanes.contains(where: {
                $0.lane.filterID == verificationFilterID
                    && $0.lane.mode == .correction
            }) == true else {
                throw NSError(
                    domain: "AudioMatrixRouter.Calibration",
                    code: 23,
                    userInfo: [NSLocalizedDescriptionKey:
                        L("目前 staged FIR bank 沒有指定的 correction filter。", "The staged FIR bank does not contain the requested correction filter.")]
                )
            }
        }

        let previousFIR = controller.playbackFIRDiagnostics
        if preserveInstalledFIR && (!commonTimingPlaybackStable || !bassRestartReady) {
            throw LFEInBandCalibration.Failure(L("請等待目前的 FIR A/B 切換完成，並確認播放未發生超界。", "Wait for the current FIR A/B transition to finish and confirm playback is free of overloads."))
        }
        let bassPlan: BassManagementPlaybackPlan?
        if preserveBassPlayback {
            guard controller.state.isRunning, bassRestartReady, commonTimingPlaybackStable,
                  previousFIR.currentWetMix <= 0.001 || previousFIR.currentWetMix >= 0.999 else {
                throw NSError(domain: "BassCapture", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    L("請先啟動 Router，並等待 FIR A/B 穩定於 A 或 B；不會驗證過渡狀態。", "Start Router first and wait for FIR A/B to settle on A or B; transitional states are not verified.")])
            }
            bassPlan = try makeBassPlaybackPlan(bassManagementSettings)
        } else { bassPlan = nil }
        // Snapshot before stopping: a restart begins at dry, so reading wet
        // from the temporary graph during restoration would lose user's A/B.
        calibrationRestoreFIRWetMix = previousFIR.installed && commonTimingPlaybackStable
            ? Double(previousFIR.targetWetMix) : nil
        let bassTrimSnapshot = preserveBassPlayback
            ? makeOutputTrimSnapshotDB(outputCount: configuration.matrixOutputCount) : nil
        if preserveBassPlayback && bassTrimSnapshot == nil {
            throw NSError(domain: "BassCapture", code: 2, userInfo: [NSLocalizedDescriptionKey: L("無法鎖定目前完整輸出音量。", "Unable to lock the complete current output trim snapshot.")])
        }
        calibrationBassTrimSnapshot = bassTrimSnapshot

        // The loudness measurement path intentionally bypasses the realtime
        // FIR bank. Capture its per-output verified pre-trim before stopping
        // the graph so the temporary graph has the same fixed level offset.
        let activeFIRHeadroomByOutput = preserveActiveFIRHeadroom
            ? (0..<configuration.matrixOutputCount).map {
                firHeadroomAttenuationDB(forOutput: $0)
            }
            : nil
        calibrationAdditionalAttenuationDBByOutput = activeFIRHeadroomByOutput

        calibrationRestoreRouterWasRunning = controller.state.isRunning
        appRoutingController.stop()
        cancelRuntimeLoudnessApply()
        controller.stop()

        var temporary = configuration
        temporary.selectedInputDeviceUIDs = [microphone.uid]
        temporary.selectedOutputDeviceUIDs = outputs
        temporary.appRoutes = []
        let outputCount = catalog.devices
            .filter { outputs.contains($0.uid) }
            .reduce(0) { $0 + $1.outputChannelCount }
        temporary.resizeMatrix(
            inputCount: max(1, microphone.inputChannelCount),
            outputCount: max(1, outputCount)
        )
        let initialOutputLevelTrimDB: [Double]?
        if let bassTrimSnapshot {
            initialOutputLevelTrimDB = bassTrimSnapshot
        } else if preserveCurrentOutputTrim {
            guard let snapshot = makeOutputTrimSnapshotDB(
                outputCount: max(1, outputCount),
                additionalAttenuationDBByOutput: activeFIRHeadroomByOutput,
                includeLFEContentGain: false
            ) else {
                restoreAfterCalibrationStartFailure()
                throw NSError(
                    domain: "AudioMatrixRouter.Calibration",
                    code: 26,
                    userInfo: [NSLocalizedDescriptionKey:
                        L("無法建立量測專用 Output trim snapshot；未啟動測試音。", "Unable to build measurement output trim snapshot; test signal not started.")]
                )
            }
            initialOutputLevelTrimDB = snapshot
        } else {
            initialOutputLevelTrimDB = nil
        }
        temporary.matrixGains = Array(
            repeating: 0,
            count: temporary.matrixInputCount * temporary.matrixOutputCount
        )
        controller.start(
            configuration: temporary,
            devices: catalog.devices,
            processes: catalog.processes,
            useStagedFIRPlayback: verificationFilterID != nil || ((preserveBassPlayback || preserveInstalledFIR) && previousFIR.installed),
            initialOutputLevelTrimDB: initialOutputLevelTrimDB,
            bassManagementPlan: bassPlan,
            measurementFrameCapacity: measurementFrameCapacity
        )
        controller.matrixDSP.clearOutputCorrections()
        guard controller.state.isRunning else {
            let message = controller.state.label
            restoreAfterCalibrationStartFailure()
            throw NSError(
                domain: "AudioMatrixRouter.Calibration",
                code: 22,
                userInfo: [NSLocalizedDescriptionKey: L("校準音訊引擎無法啟動：\(message)", "Calibration audio engine failed to start: \(message)")]
            )
        }
        controller.setAllGains(temporary.matrixGains)
        if preserveBassPlayback || preserveInstalledFIR {
            if previousFIR.installed {
                guard controller.playbackFIRDiagnostics.installed else {
                    restoreAfterCalibrationStartFailure()
                    throw NSError(domain: "BassCapture", code: 3, userInfo: [NSLocalizedDescriptionKey: L("無法重建原 FIR bank；未播放測試音。", "Unable to rebuild original FIR bank; test signal not played.")])
                }
                controller.setPlaybackFIRWetMix(Double(previousFIR.targetWetMix), rampMilliseconds: 0)
            }
        }
        if preserveBassPlayback {
            if playbackOutputCorrectionEnabled {
                for correction in playbackOutputCorrections {
                    if let output = matrixOutputIndex(for: correction.endpoint) {
                        controller.matrixDSP.setOutputCorrection(output: output,
                            delayMilliseconds: correction.delayMilliseconds, invertPolarity: correction.invertPolarity,
                            phaseEnabled: correction.phaseEnabled, phaseReferenceFrequencyHz: correction.phaseReferenceFrequencyHz,
                            phaseLagDegrees: correction.phaseLagDegrees)
                    }
                }
            }
        }
        if verificationFilterID != nil {
            guard controller.playbackFIRDiagnostics.installed else {
                restoreAfterCalibrationStartFailure()
                throw NSError(
                    domain: "AudioMatrixRouter.Calibration",
                    code: 24,
                    userInfo: [NSLocalizedDescriptionKey:
                        L("校準引擎啟動後沒有安裝 staged FIR bank。", "Staged FIR bank is not installed after starting the calibration engine.")]
                )
            }
            controller.setPlaybackFIRWetMix(1, rampMilliseconds: 0)
            let diagnostics = controller.playbackFIRDiagnostics
            // currentWetMix is advanced by the realtime callback. Reading it
            // synchronously here races the first callback after start even
            // with a zero-frame ramp. The verification caller performs the
            // settled current/target check after its 200 ms pre-roll wait.
            guard diagnostics.installed,
                  diagnostics.targetWetMix >= 0.999,
                  diagnostics.automaticDryFallbackCount == 0,
                  diagnostics.overloadSampleCount == 0,
                  diagnostics.nonFiniteSampleCount == 0 else {
                restoreAfterCalibrationStartFailure()
                throw NSError(
                    domain: "AudioMatrixRouter.Calibration",
                    code: 25,
                    userInfo: [NSLocalizedDescriptionKey: String(
                        format: L("FIR verification 啟動失敗：installed=%@ target=%.3f current=%.3f fallback=%llu overload=%llu nonFinite=%llu。", "FIR verification failed to start: installed=%@ target=%.3f current=%.3f fallback=%llu overload=%llu nonFinite=%llu."),
                        diagnostics.installed ? "true" : "false",
                        diagnostics.targetWetMix,
                        diagnostics.currentWetMix,
                        diagnostics.automaticDryFallbackCount,
                        diagnostics.overloadSampleCount,
                        diagnostics.nonFiniteSampleCount
                    )]
                )
            }
        }
        calibrationAudioActive = true
    }

    private func restoreAfterCalibrationStartFailure() {
        controller.stop()
        calibrationAdditionalAttenuationDBByOutput = nil
        calibrationBassTrimSnapshot = nil
        let shouldRestore = calibrationRestoreRouterWasRunning
        calibrationRestoreRouterWasRunning = false
        if shouldRestore { startMatrixRouter(restoredFIRWetMix: calibrationRestoreFIRWetMix) }
        calibrationRestoreFIRWetMix = nil
        applyAppRouting()
    }

    func setCalibrationSignal(output: Int, frequencyHz: Float, levelDBFS: Float) {
        guard calibrationAudioActive else { return }
        controller.matrixDSP.setCalibrationSignal(
            output: output,
            frequencyHz: frequencyHz,
            levelDBFS: levelDBFS,
            sampleRate: Float(configuration.sampleRate)
        )
    }

    func stopCalibrationSignal() {
        controller.matrixDSP.stopCalibrationSignal()
    }

    func startCalibrationSweep(
        output: Int,
        excitation: [Float],
        preRollFrames: Int,
        tailFrames: Int,
        referenceOutput: Int? = nil,
        targetRange: Range<Int>? = nil,
        bassComponent: BassAcousticComponent? = nil,
        bassSubOutput: Int? = nil
    ) throws {
        guard calibrationAudioActive else {
            throw NSError(
                domain: "AudioMatrixRouter.Calibration",
                code: 40,
                userInfo: [NSLocalizedDescriptionKey: L("校準音訊路徑尚未啟動。", "Calibration audio path is not active.")]
            )
        }
        controller.matrixDSP.stopCalibrationSignal()
        controller.matrixDSP.stopMeasurement()
        guard let requiredFrameCount = CalibrationMeasurementBufferSizing.requiredFrameCount(
            excitationFrameCount: excitation.count,
            preRollFrameCount: preRollFrames,
            tailFrameCount: tailFrames
        ) else {
            throw NSError(
                domain: "AudioMatrixRouter.Calibration",
                code: 42,
                userInfo: [NSLocalizedDescriptionKey: L("掃頻 frame count 無效或整數溢位。", "Sweep frame count is invalid or overflowed.")]
            )
        }
        guard requiredFrameCount <= controller.matrixDSP.measurementCapacityFrameCount else {
            throw NSError(
                domain: "AudioMatrixRouter.Calibration",
                code: 43,
                userInfo: [NSLocalizedDescriptionKey:
                    L("掃頻需要 \(requiredFrameCount) frames，但預配置容量只有 \(controller.matrixDSP.measurementCapacityFrameCount) frames。", "Sweep requires \(requiredFrameCount) frames, but preallocated capacity is only \(controller.matrixDSP.measurementCapacityFrameCount) frames.")]
            )
        }
        guard (0..<controller.matrixDSP.outputChannelCount).contains(output) else {
            throw NSError(
                domain: "AudioMatrixRouter.Calibration",
                code: 44,
                userInfo: [NSLocalizedDescriptionKey: L("校準 output \(output + 1) 已失效；請重新同步 Matrix 輸出。", "Calibration output \(output + 1) is no longer valid; re-sync Matrix outputs.")]
            )
        }
        guard controller.matrixDSP.startMeasurement(
            output: output,
            excitation: excitation,
            preRollFrames: preRollFrames,
            tailFrames: tailFrames,
            referenceOutput: referenceOutput, targetRange: targetRange,
            bassComponent: bassComponent, bassSubOutput: bassSubOutput
        ) else {
            throw NSError(
                domain: "AudioMatrixRouter.Calibration",
                code: 45,
                userInfo: [NSLocalizedDescriptionKey: L("DSP 拒絕啟動掃頻；已停止，不會自動重試固定配置錯誤。", "DSP rejected sweep start; stopped without auto-retrying a fixed configuration error.")]
            )
        }
    }

    /// Binds timing evidence to actual FIR/dry playback, not merely a stored
    /// filter. Changing banks or A/B wet state invalidates an unapplied plan.
    var commonTimingBankSignature: String {
        let bank = controller.stagedFIRPlaybackDeployment
        let diagnostics = controller.playbackFIRDiagnostics
        let lanes = bank?.lanes.map {
            "\($0.logicalOutputIndex):\($0.lane.filterID?.rawValue ?? "dry"):\($0.lane.headroomTrimDB)"
        }.joined(separator: "|") ?? "none"
        let alignments = playbackOutputCorrectionEnabled ? playbackOutputCorrections.compactMap { correction in
            correction.lowFrequencyAlignmentDB.map { "\(correction.endpoint.id)=\($0)" }
        }.sorted() : []
        let alignmentSignature = alignments.isEmpty ? "" : "/lf-level=" + alignments.joined(separator: "|")
        return "session=\(commonTimingSessionID)/\(bank?.id.uuidString ?? "none")/\(lanes)/installed=\(diagnostics.installed)/wet=\(diagnostics.currentWetMix >= 0.999 ? "1" : diagnostics.currentWetMix <= 0.001 ? "0" : "transition")/master=\(masterAttenuationDB)/night=\(nightAttenuationDB)/sub=\(lowFrequencySafetyEnabled):\(lowFrequencySafetyAttenuationDB)/dolby=\(dolbyLFEBoostRequested)/dolbyPolicy=\(dolbyLFEHeadroomMode.rawValue)/outputs=\(configuration.selectedOutputDeviceUIDs.joined(separator: ","))/buffer=\(configuration.bufferFrameSize)/\(bassPlaybackSignature)\(alignmentSignature)"
    }

    /// Persistent magnitude/level evidence must not depend on a process UUID
    /// or the Master value that a loudness ladder deliberately varies.
    var workbenchBankSignature: String {
        let bank = controller.stagedFIRPlaybackDeployment
        let diagnostics = controller.playbackFIRDiagnostics
        let lanes = bank?.lanes.map {
            "\($0.logicalOutputIndex):\($0.lane.filterID?.rawValue ?? "dry"):\($0.lane.headroomTrimDB):\($0.lane.mode)"
        }.joined(separator: "|") ?? "none"
        let wet = diagnostics.currentWetMix >= 0.999 ? "1" : diagnostics.currentWetMix <= 0.001 ? "0" : "transition"
        return "\(lanes)/installed=\(diagnostics.installed)/wet=\(wet)/dolbyPolicy=\(dolbyLFEHeadroomMode.rawValue)/\(bassPlaybackSignature)"
    }

    /// Readable receipt as well as a dependency in the Bass capture hash.
    /// During the temporary graph use its frozen final trims, not newly
    /// derived dry/Loudness budgets. FIR pre-trim remains owned by the bank.
    var bassAcousticPlaybackReceipt: String {
        let trims = calibrationBassTrimSnapshot
            ?? makeOutputTrimSnapshotDB(
                outputCount: configuration.matrixOutputCount,
                clampMasterIfNeeded: false
            ) ?? []
        let bank = controller.stagedFIRPlaybackDeployment
        let rows = (0..<configuration.matrixOutputCount).map { output in
            let correction = playbackOutputCorrections.first { matrixOutputIndex(for: $0.endpoint) == output }
            let lane = bank?.lanes.first { $0.logicalOutputIndex == output }
            return "OUT\(output+1) final=\(trims.indices.contains(output) ? String(trims[output]) : "missing") dB; Bass=\(controller.matrixDSP.bassTrimDB(output: output)) dB; correction=\(String(describing: correction)); FIR=\(lane?.lane.filterID?.rawValue ?? "dry") preTrim=\(lane?.lane.headroomTrimDB ?? 0) dryRef=\(lane?.dryReferenceGainDB ?? 0)"
        }
        return "\(BassAcousticMeasurement.protocolVersion) · dynamic Loudness bypassed · Profile DSP \(playbackOutputCorrectionEnabled) · FIR taps \(bank?.maximumTapCount ?? 0) partition \(bank?.partitionSize ?? 0)\n"
            + rows.joined(separator: "\n")
    }

    var commonTimingPlaybackStable: Bool {
        let diagnostics = controller.playbackFIRDiagnostics
        guard abs(diagnostics.targetWetMix - diagnostics.currentWetMix) < 0.001 else { return false }
        return !diagnostics.installed || (diagnostics.automaticDryFallbackCount == 0
            && diagnostics.overloadSampleCount == 0 && diagnostics.nonFiniteSampleCount == 0)
    }

    var commonTimingVerificationFilterID: FIRFilterID? {
        guard controller.playbackFIRDiagnostics.installed,
              controller.playbackFIRDiagnostics.currentWetMix >= 0.999 else { return nil }
        return controller.stagedFIRPlaybackDeployment?.lanes.first(where: {
            $0.lane.mode == .correction
        })?.lane.filterID
    }

    func setCommonTimingMeasurementCorrections(targets: [LevelCalibrationTarget],
                                               channels: [CalibrationChannel], after: Bool) {
        guard calibrationAudioActive else { return }
        for target in targets {
            guard let channel = channels.first(where: { $0.id == target.channelID }) else { continue }
            // Preserve full-range manual all-pass in both measurements, so the
            // delay/polarity model sees the same actual waveform. Low-frequency
            // all-pass is neutral for design, active only in After verification.
            controller.matrixDSP.setOutputCorrection(output: target.outputIndex,
                delayMilliseconds: after ? Float(channel.delayMilliseconds) : 0,
                invertPolarity: after && channel.invertPolarity,
                phaseEnabled: channel.phaseAlignmentEnabled == true && (after || !target.role.isLowFrequency),
                phaseReferenceFrequencyHz: Float(channel.phaseReferenceFrequencyHz ?? (target.role.isLowFrequency ? 80 : 1_000)),
                phaseLagDegrees: Float(channel.phaseLagDegrees ?? 0))
        }
    }

    var calibrationSweepIsComplete: Bool {
        calibrationAudioActive && controller.matrixDSP.measurementIsComplete
    }

    func copyCalibrationSweepCapture() -> [Float] {
        guard calibrationAudioActive else { return [] }
        return controller.matrixDSP.copyMeasurementCapture()
    }

    func stopCalibrationSweep() {
        controller.matrixDSP.stopMeasurement()
    }

    func calibrationInputRMS() -> Float {
        guard calibrationAudioActive else { return 0 }
        return controller.matrixDSP.inputRMS(channel: 0)
    }

    func endCalibrationAudio() {
        guard calibrationAudioActive else { return }
        controller.matrixDSP.stopCalibrationSignal()
        controller.matrixDSP.stopMeasurement()
        controller.stop()
        calibrationAudioActive = false
        calibrationAdditionalAttenuationDBByOutput = nil
        calibrationBassTrimSnapshot = nil
        if calibrationRestoreRouterWasRunning {
            startMatrixRouter(restoredFIRWetMix: calibrationRestoreFIRWetMix)
        }
        calibrationRestoreRouterWasRunning = false
        calibrationRestoreFIRWetMix = nil
        applyAppRouting()
    }

    func toggleInputDevice(_ uid: String) {
        toggle(uid, in: &configuration.selectedInputDeviceUIDs)
        reconcileMatrixTopology()
    }

    func applyCalibrationProfile(_ profile: CalibrationProfile) {
        let corrections = profile.channels.compactMap { channel -> OutputPlaybackCorrection? in
            guard channel.endpoint.sampleRate == configuration.sampleRate,
                  matrixOutputIndex(for: channel.endpoint) != nil else { return nil }
            let included = channel.isIncluded
            return OutputPlaybackCorrection(
                endpoint: channel.endpoint,
                role: channel.role ?? .unassigned,
                levelTrimDB: included ? Float(channel.levelTrimDB) : 0,
                lowFrequencyAlignmentDB: included ? channel.effectiveLowFrequencyAlignmentDB : nil,
                delayMilliseconds: included ? Float(channel.delayMilliseconds) : 0,
                invertPolarity: included && channel.invertPolarity,
                phaseEnabled: included && channel.phaseAlignmentEnabled == true,
                phaseReferenceFrequencyHz: Float(
                    channel.phaseReferenceFrequencyHz ?? ((channel.role ?? .unassigned).isLowFrequency ? 80 : 1_000)
                ),
                phaseLagDegrees: included ? Float(channel.phaseLagDegrees ?? 0) : 0
            )
        }
        setPlaybackOutputCorrections(
            corrections,
            enabled: profile.playbackDSPEnabled == true
        )
    }

    func setPlaybackOutputCorrections(
        _ corrections: [OutputPlaybackCorrection],
        enabled: Bool
    ) {
        let next = corrections.sorted { $0.endpoint.id < $1.endpoint.id }
        let roleMapChanged = next.map { "\($0.endpoint.id)=\($0.role.rawValue)" }
            != playbackOutputCorrections.map { "\($0.endpoint.id)=\($0.role.rawValue)" }
        playbackOutputCorrections = next
        playbackOutputCorrectionEnabled = enabled
        invalidateRoutingDerivedState()
        if roleMapChanged && bassManagementSettings.requiresPlaybackStage && controller.state.isRunning && !calibrationAudioActive {
            // Role edits can invalidate an endpoint or LFE ownership. Rebuild
            // before accepting any new mixed-output trim snapshot.
            startMatrixRouter(preserveFIRWetMix: true)
            return
        }
        if dolbyLFEBoostRequested && dolbyLFEEligibleSourceInputs == nil {
            dolbyLFEBoostRequested = false
            UserDefaults.standard.set(false, forKey: dolbyLFEBoostDefaultsKey)
            appendAudioFlowEvent(.warning, L("LFE 角色／routing 已變更，Dolby LFE +10 dB 自動關閉。", "LFE role / routing changed; Dolby LFE +10 dB automatically turned off."))
        }
        guard !calibrationAudioActive else { return }
        applyPlaybackOutputCorrections(cause: .playbackCalibration)
        applyRuntimeLoudness()
    }

    func toggleOutputDevice(_ uid: String) {
        toggle(uid, in: &configuration.selectedOutputDeviceUIDs)
        reconcileMatrixTopology()
    }

    func appRoute(for row: AppRouteRow) -> AppRouteConfiguration {
        configuration.appRoutes.first(where: { $0.bundleID == row.bundleID })
            ?? AppRouteConfiguration(bundleID: row.bundleID, displayName: row.name)
    }

    func setAppRouteEnabled(_ enabled: Bool, row: AppRouteRow) {
        updateAppRoute(row) { route in
            route.isEnabled = enabled
            if enabled, route.mode == .direct, route.outputDeviceUIDs.isEmpty,
               let defaultOutput = catalog.devices.first(where: { $0.isDefaultOutput && $0.outputChannelCount > 0 }) {
                route.outputDeviceUIDs = [defaultOutput.uid]
            }
        }
    }

    func setAppRoutingMode(_ mode: AppRoutingMode, row: AppRouteRow) {
        updateAppRoute(row) { $0.mode = mode }
    }

    func selectAppOutput(_ uid: String, row: AppRouteRow) {
        updateAppRoute(row) { route in
            route.outputDeviceUIDs = [uid]
        }
    }

    func setAppGainTrimDB(_ value: Double, row: AppRouteRow) {
        updateAppRoute(row) { route in
            route.gainTrimDB = min(12, max(-24, value))
        }
    }

    func isAppOutputSelected(_ uid: String, row: AppRouteRow) -> Bool {
        appRoute(for: row).outputDeviceUIDs.contains(uid)
    }

    func hideSelectedInputChannel() {
        guard hiddenInputChannels.count + 1 < inputChannelCount else { return }
        hiddenInputChannels.insert(selectedCell.input)
        moveSelectionToVisibleCell()
    }

    func hideSelectedOutputChannel() {
        guard hiddenOutputChannels.count + 1 < outputChannelCount else { return }
        hiddenOutputChannels.insert(selectedCell.output)
        moveSelectionToVisibleCell()
    }

    func hideInputChannel(_ channel: Int) {
        guard (0..<inputChannelCount).contains(channel),
              hiddenInputChannels.count + 1 < inputChannelCount else { return }
        hiddenInputChannels.insert(channel)
        moveSelectionToVisibleCell()
    }

    func hideOutputChannel(_ channel: Int) {
        guard (0..<outputChannelCount).contains(channel),
              hiddenOutputChannels.count + 1 < outputChannelCount else { return }
        hiddenOutputChannels.insert(channel)
        moveSelectionToVisibleCell()
    }

    func hideSelectedInputChannels() {
        hideInputChannels(selectedInputChannels)
    }

    func hideSelectedOutputChannels() {
        hideOutputChannels(selectedOutputChannels)
    }

    func hideSelectedInputAndOutputChannels() {
        hideInputChannels(selectedInputChannels)
        hideOutputChannels(selectedOutputChannels)
    }

    private func hideInputChannels(_ channels: Set<Int>) {
        let valid = channels.filter { (0..<inputChannelCount).contains($0) }
        let newlyHidden = valid.filter { !hiddenInputChannels.contains($0) }
        guard hiddenInputChannels.count + newlyHidden.count < inputChannelCount else { return }
        hiddenInputChannels.formUnion(valid)
        moveSelectionToVisibleCell()
    }

    private func hideOutputChannels(_ channels: Set<Int>) {
        let valid = channels.filter { (0..<outputChannelCount).contains($0) }
        let newlyHidden = valid.filter { !hiddenOutputChannels.contains($0) }
        guard hiddenOutputChannels.count + newlyHidden.count < outputChannelCount else { return }
        hiddenOutputChannels.formUnion(valid)
        moveSelectionToVisibleCell()
    }

    func isInputGroupVisible(_ group: ChannelVisibilityGroup) -> Bool {
        group.channels.contains { !hiddenInputChannels.contains($0) }
    }

    func isOutputGroupVisible(_ group: ChannelVisibilityGroup) -> Bool {
        group.channels.contains { !hiddenOutputChannels.contains($0) }
    }

    func setInputGroup(_ group: ChannelVisibilityGroup, visible: Bool) {
        if visible {
            hiddenInputChannels.subtract(group.channels)
        } else {
            let newlyHidden = group.channels.filter { !hiddenInputChannels.contains($0) }
            guard hiddenInputChannels.count + newlyHidden.count < inputChannelCount else { return }
            hiddenInputChannels.formUnion(group.channels)
        }
        moveSelectionToVisibleCell()
    }

    func setOutputGroup(_ group: ChannelVisibilityGroup, visible: Bool) {
        if visible {
            hiddenOutputChannels.subtract(group.channels)
        } else {
            let newlyHidden = group.channels.filter { !hiddenOutputChannels.contains($0) }
            guard hiddenOutputChannels.count + newlyHidden.count < outputChannelCount else { return }
            hiddenOutputChannels.formUnion(group.channels)
        }
        moveSelectionToVisibleCell()
    }

    func hideUnroutedChannels() {
        let gains = configuration.matrixGains
        hiddenInputChannels = Set((0..<inputChannelCount).filter { input in
            !(0..<outputChannelCount).contains { output in
                abs(gains[output * inputChannelCount + input]) > 0.001
            }
        })
        hiddenOutputChannels = Set((0..<outputChannelCount).filter { output in
            !(0..<inputChannelCount).contains { input in
                abs(gains[output * inputChannelCount + input]) > 0.001
            }
        })
        moveSelectionToVisibleCell()
    }

    func showAllChannels() {
        hiddenInputChannels.removeAll()
        hiddenOutputChannels.removeAll()
    }

    func isInputSelected(_ uid: String) -> Bool {
        configuration.selectedInputDeviceUIDs.contains(uid)
    }

    func isOutputSelected(_ uid: String) -> Bool {
        configuration.selectedOutputDeviceUIDs.contains(uid)
    }

    func select(input: Int, output: Int) {
        selectedCell = MatrixCoordinate(input: input, output: output)
        selectedCells = [selectedCell]
    }

    func selectRange(inputs: ClosedRange<Int>, outputs: ClosedRange<Int>) {
        selectCells(inputs: Array(inputs), outputs: Array(outputs))
    }

    func selectCells(inputs: [Int], outputs: [Int]) {
        var selection = Set<MatrixCoordinate>()
        for output in outputs where (0..<outputChannelCount).contains(output) {
            for input in inputs where (0..<inputChannelCount).contains(input) {
                selection.insert(MatrixCoordinate(input: input, output: output))
            }
        }
        guard let first = selection.sorted(by: {
            $0.output == $1.output ? $0.input < $1.input : $0.output < $1.output
        }).first else { return }
        selectedCell = first
        selectedCells = selection
    }

    func setSelectedGain(decibels: Float) {
        let gain = GainScale.linear(fromDecibels: decibels, inverted: selectedIsInverted)
        setSelectedLinearGain(gain)
    }

    func setSelectedLinearGain(_ gain: Float) {
        let clamped = min(2, max(-2, gain))
        var gains = configuration.matrixGains
        for cell in selectedCells {
            let index = cell.output * inputChannelCount + cell.input
            guard gains.indices.contains(index) else { continue }
            gains[index] = clamped
        }
        gains = gainsApplyingSafeSumPolicy(gains)
        if submitBassAwareMatrixGains(gains) {
            configuration.matrixGains = gains
            refreshLoudnessAfterMatrixMutation()
        }
    }

    func setSelectedPhaseInverted(_ inverted: Bool) {
        var gains = configuration.matrixGains
        for cell in selectedCells {
            let index = cell.output * inputChannelCount + cell.input
            guard gains.indices.contains(index) else { continue }
            let magnitude = abs(gains[index])
            let value: Float = magnitude == 0 ? 0 : (inverted ? -magnitude : magnitude)
            gains[index] = value
        }
        gains = gainsApplyingSafeSumPolicy(gains)
        if submitBassAwareMatrixGains(gains) {
            configuration.matrixGains = gains
            refreshLoudnessAfterMatrixMutation()
        }
    }

    @discardableResult
    func setGain(input: Int, output: Int, linear: Float) -> Bool {
        guard (0..<inputChannelCount).contains(input),
              (0..<outputChannelCount).contains(output) else { return false }
        let index = output * inputChannelCount + input
        let value = min(2, max(-2, linear))
        var gains = configuration.matrixGains
        guard gains.indices.contains(index) else { return false }
        gains[index] = value
        gains = gainsApplyingSafeSumPolicy(gains)
        if submitBassAwareMatrixGains(gains) {
            configuration.matrixGains = gains
            refreshLoudnessAfterMatrixMutation()
            return true
        }
        return false
    }

    @discardableResult
    func setRemoteMatrixGain(
        input: Int,
        output: Int,
        gainDB: Double
    ) -> Bool {
        guard gainDB.isFinite else { return false }
        let clampedDB = min(6, max(Double(GainScale.silenceDB), gainDB))
        let linear = GainScale.linear(fromDecibels: Float(clampedDB))
        return setGain(input: input, output: output, linear: linear)
    }

    func setSafeSumEnabled(_ enabled: Bool) {
        var gains = configuration.matrixGains
        if enabled {
            gains = RouterConfiguration.safeSummedMatrix(
                gains,
                inputCount: inputChannelCount,
                outputCount: outputChannelCount
            )
        }
        guard submitBassAwareMatrixGains(gains) else { return }
        configuration.safeSumEnabled = enabled
        configuration.matrixGains = gains
        refreshLoudnessAfterMatrixMutation()
        appendAudioFlowEvent(
            .info,
            enabled
                ? L("Safe Sum 已啟用；超過 unity 的每個 OUT 已按比例衰減。", "Safe Sum enabled; each output exceeding unity has been scaled down proportionally.")
                : L("Safe Sum 已關閉；既有 attenuation 保留，不會自動補回音量。", "Safe Sum disabled; existing attenuation is preserved and levels are not raised automatically.")
        )
    }

    // MARK: - In-app Matrix routing library (separate from calibration/FIR)

    func reloadMatrixRoutingProfiles() {
        do {
            let defaults = UserDefaults.standard
            if let object = defaults.object(forKey: MatrixRoutingProfileLibrary.preferencesKey) {
                guard let data = object as? Data else { throw MatrixRoutingProfileError(L("Profile 儲存格式錯誤。", "Invalid profile storage format.")) }
                matrixRoutingProfileLibrary = try .decode(data)
            } else { matrixRoutingProfileLibrary = .init() }
            let savedID = defaults.string(forKey: MatrixRoutingProfileLibrary.selectionKey).flatMap(UUID.init(uuidString:))
            selectedMatrixRoutingProfileID = matrixRoutingProfileLibrary.profiles.first(where: { $0.id == savedID })?.id
                ?? matrixRoutingProfileLibrary.profiles.first?.id
            matrixRoutingProfileLoadFailed = false
            matrixRoutingProfileStatus = L("已載入 \(matrixRoutingProfileLibrary.profiles.count) 個 Profile；選取後按套用。", "Loaded \(matrixRoutingProfileLibrary.profiles.count) profile(s); select one and click Apply.")
        } catch {
            matrixRoutingProfileLoadFailed = true
            matrixRoutingProfileStatus = L("無法讀取 Profile 清單：\(error.localizedDescription) 原始資料保留，暫停儲存以免覆蓋。", "Unable to read profile list: \(error.localizedDescription) Original data preserved; saving paused to prevent overwriting.")
        }
        matrixRoutingAppliedProfileID = nil
        matrixRoutingUndoSnapshot = nil; matrixRoutingUndoAppliedProfileID = nil; matrixRoutingCanUndo = false
    }

    private func persistMatrixRoutingLibrary(_ library: MatrixRoutingProfileLibrary) throws {
        guard !matrixRoutingProfileLoadFailed else { throw MatrixRoutingProfileError(L("原始 Profile 清單讀取失敗；請先還原有效備份。", "Failed to load the original profile list; restore a valid backup first.")) }
        let data = try library.encoded() // Validate the complete replacement before touching saved data.
        UserDefaults.standard.set(data, forKey: MatrixRoutingProfileLibrary.preferencesKey)
        matrixRoutingProfileLibrary = library
    }

    private func captureMatrixRoutingProfile(name: String) throws -> MatrixRoutingProfile {
        guard !calibrationAudioActive, controller.state != .starting else {
            throw MatrixRoutingProfileError(L("請等待量測／Router 啟動結束，不會儲存暫時量測路由。", "Wait for measurement or Router startup to finish; temporary measurement routing will not be saved."))
        }
        if controller.state.isRunning {
            try controller.validateMatrixRoutingConfiguration(configuration, checkingFIR: false)
        }
        return try .init(name: name,
            topology: MatrixRoutingTopology(configuration: configuration, devices: catalog.devices),
            gains: configuration.matrixGains, safeSumEnabled: configuration.safeSumEnabled)
    }

    @discardableResult
    func saveMatrixRoutingProfile(name: String, replacing id: UUID? = nil) -> Bool {
        do {
            var library = matrixRoutingProfileLibrary
            var profile = try captureMatrixRoutingProfile(name: name)
            if let id {
                guard let index = library.profiles.firstIndex(where: { $0.id == id }) else { throw MatrixRoutingProfileError(L("Profile 已不存在。", "Profile no longer exists.")) }
                profile.id = id; profile.createdAt = library.profiles[index].createdAt
                library.profiles[index] = profile
            } else { library.profiles.append(profile) }
            try persistMatrixRoutingLibrary(library)
            selectedMatrixRoutingProfileID = profile.id
            matrixRoutingAppliedProfileID = profile.id
            matrixRoutingProfileStatus = L("已儲存「\(profile.name)」：\(profile.connections.count) 條連線；音訊設定未改變。", "Saved \"\(profile.name)\": \(profile.connections.count) connection(s); audio settings unchanged.")
            return true
        } catch { matrixRoutingProfileStatus = L("未儲存：\(error.localizedDescription)", "Not saved: \(error.localizedDescription)"); return false }
    }

    @discardableResult
    func renameMatrixRoutingProfile(id: UUID, name: String) -> Bool {
        do {
            var library = matrixRoutingProfileLibrary
            guard let index = library.profiles.firstIndex(where: { $0.id == id }) else { throw MatrixRoutingProfileError(L("Profile 已不存在。", "Profile no longer exists.")) }
            library.profiles[index].name = try MatrixRoutingProfileLibrary.normalizedName(name)
            library.profiles[index].modifiedAt = Date()
            try persistMatrixRoutingLibrary(library)
            matrixRoutingProfileStatus = L("已重新命名；路由未改變。", "Renamed; routing unchanged.")
            return true
        } catch { matrixRoutingProfileStatus = L("未改名：\(error.localizedDescription)", "Not renamed: \(error.localizedDescription)"); return false }
    }

    func deleteMatrixRoutingProfile(id: UUID) {
        do {
            var library = matrixRoutingProfileLibrary
            guard library.profiles.contains(where: { $0.id == id }) else { throw MatrixRoutingProfileError(L("Profile 已不存在。", "Profile no longer exists.")) }
            library.profiles.removeAll { $0.id == id }
            try persistMatrixRoutingLibrary(library)
            if selectedMatrixRoutingProfileID == id { selectedMatrixRoutingProfileID = library.profiles.first?.id }
            if matrixRoutingAppliedProfileID == id { matrixRoutingAppliedProfileID = nil }
            matrixRoutingProfileStatus = L("已刪除 Profile；目前播放路由保留。", "Profile deleted; current playback routing preserved.")
        } catch { matrixRoutingProfileStatus = L("未刪除：\(error.localizedDescription)", "Not deleted: \(error.localizedDescription)") }
    }

    @discardableResult
    func applyMatrixRoutingProfile(id: UUID) -> Bool {
        do {
            guard !matrixRoutingProfileLoadFailed else { throw MatrixRoutingProfileError(L("Profile 清單讀取失敗；請先在 App 重新讀取。", "Failed to load profile list; reload in the app first.")) }
            guard let profile = matrixRoutingProfileLibrary.profiles.first(where: { $0.id == id }) else { throw MatrixRoutingProfileError(L("Profile 已不存在。", "Profile no longer exists.")) }
            let previous = try captureMatrixRoutingProfile(name: L("套用前路由", "Routing Before Apply"))
            let previousID = matrixRoutingAppliedProfileID
            try installMatrixRoutingProfile(profile)
            matrixRoutingUndoSnapshot = previous; matrixRoutingUndoAppliedProfileID = previousID; matrixRoutingCanUndo = true
            selectedMatrixRoutingProfileID = id; matrixRoutingAppliedProfileID = id
            finishMatrixRoutingApply(message: L("已套用「\(profile.name)」；FIR、校準與 Master 設定保留。", "Applied \"\(profile.name)\"; FIR, Calibration, and Master settings preserved."))
            return true
        } catch { matrixRoutingProfileStatus = L("未套用：\(error.localizedDescription)", "Not applied: \(error.localizedDescription)"); return false }
    }

    func undoMatrixRoutingProfile() {
        do {
            guard let previous = matrixRoutingUndoSnapshot else { return }
            try installMatrixRoutingProfile(previous)
            matrixRoutingAppliedProfileID = nil
            if let id = matrixRoutingUndoAppliedProfileID,
               let saved = matrixRoutingProfileLibrary.profiles.first(where: { $0.id == id }),
               let topology = try? MatrixRoutingTopology(configuration: configuration, devices: catalog.devices),
               (try? saved.resolvedGains(for: topology)) == configuration.matrixGains,
               saved.safeSumEnabled == configuration.safeSumEnabled {
                matrixRoutingAppliedProfileID = id
            }
            matrixRoutingUndoSnapshot = nil; matrixRoutingUndoAppliedProfileID = nil; matrixRoutingCanUndo = false
            finishMatrixRoutingApply(message: L("已還原套用前的路由；其他設定保留。", "Restored previous routing; other settings preserved."))
        } catch { matrixRoutingProfileStatus = L("未還原：\(error.localizedDescription)", "Not restored: \(error.localizedDescription)") }
    }

    private func installMatrixRoutingProfile(_ profile: MatrixRoutingProfile) throws {
        guard !calibrationAudioActive, controller.state != .starting else { throw MatrixRoutingProfileError(L("請等待量測／Router 啟動結束。", "Wait for measurement or Router startup to finish.")) }
        let topology = try MatrixRoutingTopology(configuration: configuration, devices: catalog.devices)
        let gains = try profile.resolvedGains(for: topology)
        var candidate = configuration
        candidate.matrixGains = gains; candidate.safeSumEnabled = profile.safeSumEnabled
        try controller.validateMatrixRoutingConfiguration(candidate)
        if bassManagementSettings.requiresPlaybackStage, bassManagementSettings.routeLFE, let sub = bassGainManagedSubOutputIndex,
           !BassManagementRouting.lfeRowIsExclusive(gains: gains, inputCount: inputChannelCount, outputCount: outputChannelCount, sub: sub) {
            throw MatrixRoutingProfileError(L("與目前 Bass Management／比較預留的獨立 LFE 來源衝突；請先停用 Bass 並取消比較預留，或調整 Profile。", "Conflicts with the exclusive LFE source required by current Bass Management / comparison headroom; disable Bass and comparison headroom first, or adjust the Profile."))
        }
        if dolbyLFEBoostRequested {
            ensureRoutingDerivedState()
            var roles = routingDerivedState.outputRoles
            if let sub = bassGainManagedSubOutputIndex, roles.indices.contains(sub), bassManagementSettings.routeLFE { roles[sub] = .lfe }
            guard DolbyLFEGainPolicy.eligibleSourceInputs(gains: gains, inputCount: inputChannelCount, outputRoles: roles) != nil else {
                throw MatrixRoutingProfileError(L("此路由不符合目前 Dolby +10 的獨立 LFE 條件；請先關閉 Dolby +10 再套用。", "This routing does not satisfy the exclusive LFE requirement for Dolby +10; disable Dolby +10 first."))
            }
        }
        // A stopped editor may have resized since the last running graph.
        if !controller.state.isRunning {
            try controller.matrixDSP.configure(inputCount: inputChannelCount, outputCount: outputChannelCount)
        }
        guard submitBassAwareMatrixGains(gains) else { throw MatrixRoutingProfileError(L("音訊引擎拒絕變更；原路由保留。", "Audio engine rejected the change; original routing preserved.")) }
        configuration = candidate
        refreshLoudnessAfterMatrixMutation()
    }

    private func finishMatrixRoutingApply(message: String) {
        do { try saveNow(); matrixRoutingProfileStatus = message }
        catch { matrixRoutingProfileStatus = L("\(message) 但目前路由寫入磁碟失敗：\(error.localizedDescription)", "\(message) However, saving current routing to disk failed: \(error.localizedDescription)") }
    }

    private func gainsApplyingSafeSumPolicy(_ gains: [Float]) -> [Float] {
        guard configuration.safeSumEnabled else { return gains }
        return RouterConfiguration.safeSummedMatrix(
            gains,
            inputCount: inputChannelCount,
            outputCount: outputChannelCount
        )
    }

    func toggleUnity(input: Int, output: Int) {
        let index = output * inputChannelCount + input
        guard configuration.matrixGains.indices.contains(index) else { return }
        let current = configuration.matrixGains[index]
        setGain(input: input, output: output, linear: abs(current) < 0.001 ? 1 : 0)
    }

    func clearMatrix() {
        let gains = Array(
            repeating: Float.zero,
            count: inputChannelCount * outputChannelCount
        )
        if submitBassAwareMatrixGains(gains) {
            configuration.matrixGains = gains
            refreshLoudnessAfterMatrixMutation()
        }
    }

    func resetIdentity() {
        let gains = RouterConfiguration.identityMatrix(
            inputCount: inputChannelCount,
            outputCount: outputChannelCount
        )
        if submitBassAwareMatrixGains(gains) {
            configuration.matrixGains = gains
            refreshLoudnessAfterMatrixMutation()
        }
    }

    private func refreshLoudnessAfterMatrixMutation() {
        if dolbyLFEBoostRequested {
            if dolbyLFEEligibleSourceInputs == nil {
                setDolbyLFEBoostEnabled(false)
            } else {
                applyPlaybackOutputCorrections(cause: .routingRefresh)
            }
        }
        if loudnessRuntimeConfiguration.enabled { applyRuntimeLoudness() }
    }

    func setSampleRate(_ value: Double) {
        configuration.sampleRate = value
        applyAppRouting()
    }

    func setBufferFrames(_ value: Int) {
        configuration.bufferFrameSize = value
        applyAppRouting()
    }

    func refreshCatalog() {
        catalog.refresh()
        applyDefaultDevicesIfNeeded()
        reconcileMatrixTopology()
        applyAppRouting()
    }

    private func toggle(_ value: String, in values: inout [String]) {
        if let index = values.firstIndex(of: value) {
            values.remove(at: index)
        } else {
            values.append(value)
        }
    }

    private func updateAppRoute(
        _ row: AppRouteRow,
        mutation: (inout AppRouteConfiguration) -> Void
    ) {
        guard !calibrationAudioActive else { return }
        let oldMatrixIDs = matrixAppBundleIDs
        var routes = configuration.appRoutes
        let index: Int
        if let existing = routes.firstIndex(where: { $0.bundleID == row.bundleID }) {
            index = existing
        } else {
            routes.append(AppRouteConfiguration(bundleID: row.bundleID, displayName: row.name))
            index = routes.count - 1
        }
        routes[index].displayName = row.name
        mutation(&routes[index])
        configuration.appRoutes = routes
        let matrixChanged = oldMatrixIDs != matrixAppBundleIDs
        if matrixChanged {
            reconcileMatrixTopology()
            if controller.state.isRunning {
                startMatrixRouter()
            }
        }
        applyAppRouting()
    }

    private var matrixAppBundleIDs: [String] {
        configuration.appRoutes
            .filter { $0.isEnabled && $0.mode == .matrix }
            .map(\.bundleID)
    }

    private func applyAppRouting() {
        appRoutingController.apply(
            routes: configuration.appRoutes,
            processes: catalog.processes,
            devices: catalog.devices,
            sampleRate: configuration.sampleRate,
            bufferFrames: configuration.bufferFrameSize
        ) { [weak self] statuses in
            self?.runtimeUI.appRouteStatuses = statuses
        }
    }

    var bassOutputEndpoints: [CalibrationEndpointID] {
        configuration.selectedOutputDeviceUIDs.flatMap { uid -> [CalibrationEndpointID] in
            guard let device = catalog.devices.first(where: { $0.uid == uid }) else { return [] }
            return (0..<device.outputChannelCount).map { .init(deviceUID: uid, channel: $0 + 1, sampleRate: configuration.sampleRate) }
        }
    }

    var bassManagedSubOutputIndex: Int? {
        guard bassManagementSettings.enabled,
              let endpoint = bassManagementSettings.subEndpoint else { return nil }
        return matrixOutputIndex(for: endpoint)
    }

    var bassPlaybackSignature: String {
        guard bassManagementSettings.requiresPlaybackStage else { return "bass=off" }
        return (try? makeBassPlaybackPlan(bassManagementSettings).signature) ?? "bass=invalid"
    }

    /// Includes the comparison dry graph. Routing still uses the wet-only
    /// bassManagedSubOutputIndex; LFE gain/Dolby remain owned by this stage.
    var bassGainManagedSubOutputIndex: Int? {
        guard bassManagementSettings.requiresPlaybackStage,
              let endpoint = bassManagementSettings.subEndpoint else { return nil }
        return matrixOutputIndex(for: endpoint)
    }

    private func makeBassPlaybackPlan(_ settings: BassManagementPlaybackSettings) throws -> BassManagementPlaybackPlan {
        let endpoints = bassOutputEndpoints
        guard let sub = settings.subEndpoint, let subIndex = endpoints.firstIndex(of: sub),
              playbackCorrection(forOutput: subIndex)?.role.isLowFrequency == true else {
            throw AudioRouterError.invalidConfiguration(L("請先在輸出校正將實體 SUB 指派為 LFE 或 SUB，並選擇該輸出。", "Assign a physical SUB output as LFE or SUB in Output Correction and select it first."))
        }
        for main in settings.mains {
            guard let index = endpoints.firstIndex(of: main.endpoint),
                  let role = playbackCorrection(forOutput: index)?.role, !role.isLowFrequency, role != .unassigned,
                  main.endpoint != sub else {
                throw AudioRouterError.invalidConfiguration(L("選取的主聲道缺少 routing／全頻角色，或實體 endpoint 已變更。", "Selected main channel is missing routing / full-range role, or its physical endpoint changed."))
            }
        }
        // The destination's existing matrix row represents ONLY LFE content.
        // Shared source inputs would redirect the same main bass twice.
        let subSources = Set(matrixActiveInputIndices(forOutput: subIndex))
        if settings.routeLFE && !subSources.isEmpty {
            for output in endpoints.indices where output != subIndex {
                guard subSources.isDisjoint(with: matrixActiveInputIndices(forOutput: output)) else {
                    throw AudioRouterError.invalidConfiguration(L("SUB 的 Matrix row 已含其他輸出的來源，會重複送低頻。請只保留獨立 LFE 來源；主聲道由 Bass Management 轉送。", "The SUB Matrix row shares inputs with other outputs, which would duplicate low-frequency audio. Keep only dedicated LFE inputs; main channels are redirected by Bass Management."))
                }
            }
        }
        return try BassManagementPlaybackPlan(settings: settings, sampleRate: configuration.sampleRate,
            outputEndpoints: endpoints, dolbyLFEGainDB: dolbyLFEBoostRequested && settings.routeLFE ? 10 : 0)
    }

    var bassManagementQuickStateLabel: String {
        guard bassManagementSettings.enabled else {
            guard bassManagementSettings.comparisonLevelMatch else { return L("關", "Off") }
            if calibrationAudioActive { return L("關 · 比較暫停（量測）", "Off · Comparison paused (measuring)") }
            return controller.state.isRunning
                ? L("關 · 比較乾路作用中", "Off · Comparison dry path active")
                : L("關 · 比較待啟動", "Off · Comparison standby")
        }
        if calibrationAudioActive { return L("開 · 量測流程中", "On · Measuring") }
        if controller.state.isRunning { return L("開 · 作用中", "On · Active") }
        if case .stopped = controller.state { return L("開 · 待啟動", "On · Standby") }
        return L("開 · 尚未作用", "On · Inactive")
    }

    var canQuickToggleBassManagement: Bool {
        guard !calibrationAudioActive, controller.state != .starting else { return false }
        guard controller.state.isRunning else { return true }
        let fir = runtimeUI.playbackFIRDiagnostics
        return !fir.installed || (runtimeUI.playbackFIRHotSwapDiagnostics.state == .stable
            && abs(fir.currentWetMix - fir.targetWetMix) < 0.001)
    }

    func setBassManagementEnabled(_ enabled: Bool) {
        guard enabled != bassManagementSettings.enabled else { return }
        var settings = bassManagementSettings
        settings.enabled = enabled
        // Same validation, persistence and controlled FIR-preserving restart
        // as the full page. A rejected change leaves the toggle unchanged.
        applyBassManagement(settings)
    }

    func setBassComparisonLevelMatch(_ enabled: Bool) {
        guard enabled != bassManagementSettings.comparisonLevelMatch else { return }
        var settings = bassManagementSettings
        settings.comparisonLevelMatch = enabled
        applyBassManagement(settings)
    }

    func applyBassManagement(_ settings: BassManagementPlaybackSettings) {
        guard !calibrationAudioActive else { bassManagementStatus = L("請等待量測結束再套用。", "Wait for measurement to finish before applying."); return }
        guard !controller.state.isRunning || bassRestartReady else {
            bassManagementStatus = L("請等待目前 FIR／A-B 切換穩定後再套用，編輯設定保留。", "Wait for the current FIR / A-B transition to settle before applying; edited settings are preserved."); return
        }
        do {
            if settings.requiresPlaybackStage { _ = try makeBassPlaybackPlan(settings) }
            let data = try JSONEncoder().encode(settings)
            bassManagementSettings = settings
            UserDefaults.standard.set(data, forKey: "bassManagementPlaybackSettings")
            invalidateRoutingDerivedState()
            if controller.state.isRunning { startMatrixRouter(preserveFIRWetMix: true) }
            else {
                bassManagementStatus = settings.requiresPlaybackStage
                    ? L("設定已保存；下次啟動 Router 時接入分頻或比較預留。", "Settings saved; crossover or comparison headroom will engage next time Router starts.")
                    : L("已停用，設定保留。", "Disabled; settings preserved.")
            }
        } catch { bassManagementStatus = L("未套用：\(error.localizedDescription)", "Not applied: \(error.localizedDescription)") }
    }

    private func submitBassAwareMatrixGains(_ gains: [Float]) -> Bool {
        // A temporary measurement graph has microphone inputs, not the
        // ordinary Matrix topology. Never route UI/LAN source rows into it.
        guard !calibrationAudioActive else { return false }
        if bassManagementSettings.requiresPlaybackStage, bassManagementSettings.routeLFE,
           let sub = bassGainManagedSubOutputIndex,
           !BassManagementRouting.lfeRowIsExclusive(gains: gains, inputCount: configuration.matrixInputCount,
                outputCount: configuration.matrixOutputCount, sub: sub) {
            bassManagementStatus = L("未修改 Matrix：SUB 來源必須是獨立 LFE。請先停用 Bass Management 並取消比較預留，再重排來源。", "Matrix unchanged: SUB source must be a dedicated LFE input. Disable Bass Management and comparison headroom before re-routing sources.")
            appendAudioFlowEvent(.warning, bassManagementStatus)
            return false
        }
        return controller.setAllGains(gains)
    }

    private var bassRestartReady: Bool {
        let diagnostics = controller.playbackFIRDiagnostics
        if !diagnostics.installed { return true }
        return controller.playbackFIRHotSwapDiagnostics.state == .stable
            && abs(diagnostics.currentWetMix - diagnostics.targetWetMix) < 0.001
    }

    private func startMatrixRouter(preserveFIRWetMix: Bool = false, restoredFIRWetMix: Double? = nil) {
        let previousFIR = controller.playbackFIRDiagnostics
        let restoredWet: Double = restoredFIRWetMix ?? (preserveFIRWetMix && previousFIR.installed
            && previousFIR.automaticDryFallbackCount == 0 && previousFIR.overloadSampleCount == 0
            && previousFIR.nonFiniteSampleCount == 0 ? Double(previousFIR.targetWetMix) : 0)
        let bassPlan: BassManagementPlaybackPlan?
        do { bassPlan = bassManagementSettings.requiresPlaybackStage ? try makeBassPlaybackPlan(bassManagementSettings) : nil }
        catch {
            bassManagementStatus = L("Bass Management 未啟動：\(error.localizedDescription)", "Bass Management did not start: \(error.localizedDescription)")
            cancelRuntimeLoudnessApply(); controller.stopWithFailure(bassManagementStatus); return
        }
        let outputCount = configuration.matrixOutputCount
        guard let initialTrimSnapshot = makeOutputTrimSnapshotDB(outputCount: outputCount) else {
            let message = L("輸出拓撲／校準 endpoint 尚未完整；未建立可能漏出 unity 的新 graph。", "Output topology / calibration endpoints are incomplete; skipped creating a new graph that could leak unity gain.")
            runtimeUI.outputTrimStatus = message
            if !controller.state.isRunning { controller.stopWithFailure(message) }
            return
        }
        outputTrimSnapshotAppliedToCurrentGraph = false
        lastAppliedOutputTrimDB = nil
        lastOutputTrimSubmissionCause = .none
        previousOutputTrimContractFailureSignature = nil
        controller.start(
            configuration: configuration,
            devices: catalog.devices,
            processes: catalog.processes,
            initialOutputLevelTrimDB: initialTrimSnapshot,
            initialLFEPlaybackModes: lfePlaybackModes(outputCount: outputCount),
            bassManagementPlan: bassPlan
        )
        // Reset only after start has stopped/replaced the prior graph. A
        // rejected startup request must not erase a still-playing budget.
        lfeLoudnessPeakBudgetDB = []
        loudnessPeakBudgetsByBackend = [:]
        pendingLFEPeakBudget = nil
        invalidateAttenuationDerivedState()
        if controller.state.isRunning {
            if (preserveFIRWetMix || restoredFIRWetMix != nil) && controller.playbackFIRDiagnostics.installed {
                controller.setPlaybackFIRWetMix(restoredWet, rampMilliseconds: 50)
                invalidateAttenuationDerivedState()
            }
            if let bassPlan, bassPlan.settings.integratedHeadroom {
                bassManagementStatus = bassPlan.settings.enabled
                    ? L("整合預留作用中 · \(bassPlan.mainOutputs.count) 個主聲道 → OUT \(bassPlan.subOutput + 1) · 各輸出套完音量後才執行峰值保護。", "Integrated headroom active · \(bassPlan.mainOutputs.count) main channel(s) → OUT \(bassPlan.subOutput + 1) · peak protection runs after each output's volume trim.")
                    : L("分頻關閉 · 比較乾路沿用整合預留與輸出峰值保護。", "Crossover off · Comparison dry path retains integrated headroom and output peak protection.")
            } else if let bassPlan, !bassPlan.settings.enabled {
                bassManagementStatus = String(format: L("分頻關閉 · 比較預留作用中 · %d 個主聲道保留各自預留，OUT %d 保留 %.1f dB · 無低頻轉送；LFE gain／Dolby 仍在 Bass 層執行一次。", "Crossover off · Comparison headroom active · %d main channel(s) keep individual headroom, OUT %d reserves %.1f dB · no bass redirection; LFE gain / Dolby still runs once in the Bass stage."),
                    bassPlan.mainOutputs.count, bassPlan.subOutput + 1,
                    controller.matrixDSP.bassTrimDB(output: bassPlan.subOutput))
            } else if let bassPlan {
                bassManagementStatus = String(format: L("作用中 · %d 個主聲道 → OUT %d · SUB 合流預留 %.1f dB · LFE 格式增益 +%.0f dB（僅 LFE）", "Active · %d main channel(s) → OUT %d · SUB summing headroom %.1f dB · LFE format gain +%.0f dB (LFE only)"),
                    bassPlan.mainOutputs.count, bassPlan.subOutput + 1,
                    controller.matrixDSP.bassTrimDB(output: bassPlan.subOutput), bassPlan.dolbyLFEGainDB)
            } else { bassManagementStatus = L("Bass Management 已停用。", "Bass Management disabled.") }
            outputTrimSnapshotAppliedToCurrentGraph = true
            recordAppliedOutputTrim(initialTrimSnapshot, cause: .graphStart)
            applyPlaybackOutputCorrections(cause: .graphStart)
            applyRuntimeLoudness()
        } else { bassManagementStatus = L("未接入：\(controller.state.label)", "Not attached: \(controller.state.label)") }
    }

    private func recordAppliedOutputTrim(
        _ decibels: [Double],
        cause: OutputTrimSubmissionCause
    ) {
        lastAppliedOutputTrimDB = decibels
        lastAppliedLFEPlaybackModes = lfePlaybackModes(outputCount: decibels.count)
        lastOutputTrimSubmissionCause = cause
    }

    /// Master, night and low-frequency safety controls only change the final
    /// attenuation snapshot. Rebuilding the Matrix correction graph here was
    /// unnecessary and made continuous slider input compete with the UI.
    private func applyAttenuationOnlyOutputTrim(cause: OutputTrimSubmissionCause) {
        // A non-Master control change can also force an immediate rebuild;
        // the pending drag is then already included in this snapshot.
        masterTrimApplyPending = false
        guard controller.state.isRunning else { return }
        let outputCount = controller.matrixDSP.outputChannelCount
        guard outputCount > 0 else { return }
        if masterControlEditInProgress,
           masterTrimCandidateIsUnchanged(outputCount: outputCount) {
            masterTrimUnchangedSnapshotCount &+= 1
            outputTrimSnapshotAppliedToCurrentGraph = true
            return
        }
        guard let trimDecibels = makeOutputTrimSnapshotDB(outputCount: outputCount) else {
            let message = L("無法套用獨立 Master／安全 trim；Router 已安全停止。", "Unable to apply independent Master / safety trim; Router stopped safely.")
            runtimeUI.outputTrimStatus = message
            controller.stopWithFailure(message)
            return
        }
        if let lastAppliedOutputTrimDB,
           lastAppliedLFEPlaybackModes == lfePlaybackModes(outputCount: trimDecibels.count),
           lastAppliedOutputTrimDB.count == trimDecibels.count,
           zip(lastAppliedOutputTrimDB, trimDecibels).allSatisfy({
               abs($0 - $1) <= 0.0001
           }) {
            masterTrimUnchangedSnapshotCount &+= 1
            outputTrimSnapshotAppliedToCurrentGraph = true
            return
        }
        guard submitPlaybackTrim(trimDecibels) else {
            let message = L("無法套用獨立 Master／安全 trim；Router 已安全停止。", "Unable to apply independent Master / safety trim; Router stopped safely.")
            runtimeUI.outputTrimStatus = message
            controller.stopWithFailure(message)
            return
        }
        masterTrimSnapshotSubmissionCount &+= 1
        recordAppliedOutputTrim(trimDecibels, cause: cause)
        outputTrimSnapshotAppliedToCurrentGraph = true
    }

    /// During a live Master gesture, avoid allocating a 40-channel trim
    /// array when Dolby's attenuation-only mapping produces the exact target
    /// already owned by the graph. This is only a no-op proof; any changed
    /// output falls through to the normal complete atomic snapshot path.
    private func masterTrimCandidateIsUnchanged(outputCount: Int) -> Bool {
        guard outputCount == configuration.matrixOutputCount,
              calibrationAdditionalAttenuationDBByOutput == nil,
              outputTrimSnapshotAppliedToCurrentGraph,
              let lastAppliedOutputTrimDB else { return false }
        ensureAttenuationDerivedState()
        let target = attenuationDerivedState.effectiveOutputTrimDB
        return attenuationDerivedState.isValid && routingDerivedState.correctionsValid
            && target.count == outputCount && lastAppliedOutputTrimDB.count == outputCount
            && lastAppliedLFEPlaybackModes == lfePlaybackModes(outputCount: outputCount)
            && zip(lastAppliedOutputTrimDB, target).allSatisfy { abs($0 - $1) <= 0.0001 }
    }

    private func applyPlaybackOutputCorrections(cause: OutputTrimSubmissionCause) {
        guard controller.state.isRunning else { return }
        let outputCount = controller.matrixDSP.outputChannelCount
        guard outputCount > 0 else { return }

        if !playbackOutputCorrectionEnabled {
            controller.matrixDSP.clearOutputCorrections()
            guard let trimDecibels = makeOutputTrimSnapshotDB(outputCount: outputCount),
                  submitPlaybackTrim(trimDecibels) else {
                controller.stopWithFailure(L("無法套用獨立 Master／安全 trim；Router 已安全停止。", "Unable to apply independent Master / safety trim; Router stopped safely."))
                return
            }
            recordAppliedOutputTrim(trimDecibels, cause: cause)
            outputTrimSnapshotAppliedToCurrentGraph = true
            runtimeUI.outputTrimStatus = L("Playback calibration 已旁路；Master／夜間／SUB 安全層仍保持作用。", "Playback calibration bypassed; Master / Night / SUB safety layers remain active.")
            appendAudioFlowEvent(.info, L("Playback calibration 已旁路；獨立安全 trim 保持作用。", "Playback calibration bypassed; independent safety trim remains active."))
            return
        }

        guard let trimDecibels = makeOutputTrimSnapshotDB(outputCount: outputCount) else {
            let message = L("輸出拓撲正在更新；已保留上一份完整 Output trim snapshot。", "Output topology is updating; keeping previous complete Output trim snapshot.")
            runtimeUI.outputTrimStatus = message
            if !outputTrimSnapshotAppliedToCurrentGraph {
                controller.stopWithFailure(L("\(message) 新 graph 尚無安全 snapshot，因此已停止。", "\(message) The new graph has no safety snapshot yet, so Router stopped."))
            }
            return
        }

        var mappedCorrections: [(output: Int, correction: OutputPlaybackCorrection)] = []
        var mappedOutputs = Set<Int>()
        for correction in playbackOutputCorrections {
            guard let output = matrixOutputIndex(for: correction.endpoint),
                  mappedOutputs.insert(output).inserted else {
                let message = L("校準 endpoint 暫時無法完整映射；已保留上一份 Output trim snapshot。", "Calibration endpoints cannot be fully mapped right now; keeping previous Output trim snapshot.")
                runtimeUI.outputTrimStatus = message
                if !outputTrimSnapshotAppliedToCurrentGraph {
                    controller.stopWithFailure(L("\(message) 新 graph 尚無安全 snapshot，因此已停止。", "\(message) The new graph has no safety snapshot yet, so Router stopped."))
                }
                return
            }
            mappedCorrections.append((output, correction))
        }

        guard submitPlaybackTrim(trimDecibels) else {
            controller.stopWithFailure(L("完整 Output trim snapshot 無效；Router 已停止，未回到 unity。", "Complete Output trim snapshot is invalid; Router stopped without reverting to unity."))
            return
        }
        recordAppliedOutputTrim(trimDecibels, cause: cause)

        controller.matrixDSP.clearOutputCorrections()
        for item in mappedCorrections {
            let output = item.output
            let correction = item.correction
            controller.matrixDSP.setOutputCorrection(
                output: output,
                delayMilliseconds: correction.delayMilliseconds,
                invertPolarity: correction.invertPolarity,
                phaseEnabled: correction.phaseEnabled,
                phaseReferenceFrequencyHz: correction.phaseReferenceFrequencyHz,
                phaseLagDegrees: correction.phaseLagDegrees
            )
        }
        outputTrimSnapshotAppliedToCurrentGraph = true
        runtimeUI.outputTrimStatus = L("已原子提交 \(outputCount) 聲道完整 snapshot；不會先清回 unity。", "Atomically submitted complete \(outputCount)-channel snapshot without clearing to unity.")
        appendAudioFlowEvent(.info, L("Output trim snapshot 已提交（\(outputCount) ch）。", "Output trim snapshot submitted (\(outputCount) ch)."))
    }

    private func makeOutputTrimSnapshotDB(
        outputCount: Int,
        additionalAttenuationDBByOutput: [Double]? = nil,
        includeLFEContentGain: Bool = true,
        clampMasterIfNeeded: Bool = true
    ) -> [Double]? {
        guard outputCount > 0 else { return nil }
        if clampMasterIfNeeded && includeLFEContentGain && !calibrationAudioActive && masterAttenuationDB > masterUpperLimitDB {
            appendAudioFlowEvent(.info, String(format: L("完整 Dolby +10：Master %.2f → %.2f dB，符合當前 LFE／Loudness sample-peak 預算；未加入共同 reserve。", "Full Dolby +10: Master %.2f → %.2f dB to stay within the current LFE / Loudness sample-peak budget; no common reserve added."), masterAttenuationDB, masterUpperLimitDB))
            masterControl.setAttenuationWithoutPublishing(masterUpperLimitDB)
            masterControl.notifyDerivedValuesChanged()
            UserDefaults.standard.set(masterAttenuationDB, forKey: masterAttenuationDefaultsKey)
            invalidateAttenuationDerivedState()
        }
        if let additionalAttenuationDBByOutput {
            guard additionalAttenuationDBByOutput.count == outputCount,
                  additionalAttenuationDBByOutput.allSatisfy({
                      $0.isFinite && (-24...0).contains($0)
                  }) else { return nil }
        }
        let selectedDevices = configuration.selectedOutputDeviceUIDs.compactMap { uid in
            catalog.devices.first(where: { $0.uid == uid && $0.outputChannelCount > 0 })
        }
        guard selectedDevices.count == configuration.selectedOutputDeviceUIDs.count,
              selectedDevices.reduce(0, { $0 + $1.outputChannelCount }) == outputCount else {
            return nil
        }
        if outputCount == configuration.matrixOutputCount,
           additionalAttenuationDBByOutput == nil,
           calibrationAdditionalAttenuationDBByOutput == nil,
           includeLFEContentGain && !calibrationAudioActive {
            ensureAttenuationDerivedState()
            guard routingDerivedState.correctionsValid,
                  attenuationDerivedState.isValid else { return nil }
            return attenuationDerivedState.effectiveOutputTrimDB
        }
        guard let baseAttenuation = OutputSafetyGainPolicy.composedDecibels(
            calibration: 0,
            master: masterAttenuationDB,
            night: nightAttenuationDB,
            lowFrequencySafety: effectiveLowFrequencySafetyAttenuationDB,
            isLowFrequency: false
        ) else { return nil }
        let additionalAttenuation = additionalAttenuationDBByOutput
            ?? calibrationAdditionalAttenuationDBByOutput
        var result = Array(repeating: baseAttenuation, count: outputCount)
        if let additionalAttenuation {
            for output in 0..<outputCount {
                result[output] = max(
                    OutputLevelTrimPolicy.minimumDecibels,
                    baseAttenuation + additionalAttenuation[output]
                )
            }
        }
        var mappedOutputs = Set<Int>()
        for correction in playbackOutputCorrections {
            guard let output = matrixOutputIndex(for: correction.endpoint),
                  (0..<outputCount).contains(output),
                  mappedOutputs.insert(output).inserted else { return nil }
            guard let composed = OutputSafetyGainPolicy.composedDecibels(
                calibration: playbackOutputCorrectionEnabled
                    ? Double(correction.levelTrimDB) : 0,
                master: masterAttenuationDB,
                night: nightAttenuationDB,
                lowFrequencySafety: effectiveLowFrequencySafetyAttenuationDB,
                isLowFrequency: correction.role.isLowFrequency
            ) else { return nil }
            let extra = additionalAttenuation?[output] ?? 0
            result[output] = LowFrequencyLevelAlignment.applying(
                playbackOutputCorrectionEnabled && correction.role.isLowFrequency
                    ? correction.lowFrequencyAlignmentDB : nil,
                toLegacyTrimDB: max(OutputLevelTrimPolicy.minimumDecibels, composed + extra)
            )
        }
        if dolbyLFEBoostActive && includeLFEContentGain && !calibrationAudioActive {
            for output in routingDerivedState.lfeOutputIndices
            where result.indices.contains(output) && routingDerivedState.outputIsRouted[output] && output != bassGainManagedSubOutputIndex {
                result[output] += DolbyLFEGainPolicy.alignmentDB
            }
        }
        return result
    }

    private func matrixOutputIndex(for endpoint: CalibrationEndpointID) -> Int? {
        guard abs(endpoint.sampleRate - configuration.sampleRate) < 0.5 else { return nil }
        var output = 0
        for uid in configuration.selectedOutputDeviceUIDs {
            guard let device = catalog.devices.first(where: { $0.uid == uid }) else { continue }
            if uid == endpoint.deviceUID,
               (1...device.outputChannelCount).contains(endpoint.channel) {
                return output + endpoint.channel - 1
            }
            output += device.outputChannelCount
        }
        return nil
    }

    private func applyDefaultDevicesIfNeeded() {
        if configuration.selectedInputDeviceUIDs.isEmpty,
           let device = catalog.devices.first(where: { $0.isDefaultInput && $0.inputChannelCount > 0 }) {
            configuration.selectedInputDeviceUIDs = [device.uid]
        }
        if configuration.selectedOutputDeviceUIDs.isEmpty,
           let device = catalog.devices.first(where: { $0.isDefaultOutput && $0.outputChannelCount > 0 }) {
            configuration.selectedOutputDeviceUIDs = [device.uid]
        }
    }

    private func loadPersistedPlaybackCalibration() {
        let workspace = CalibrationConfigurationStore().load()
        guard let profile = workspace.profiles.first(where: { $0.id == workspace.activeProfileID }) else {
            playbackOutputCorrections = []
            playbackOutputCorrectionEnabled = false
            invalidateRoutingDerivedState()
            return
        }
        playbackOutputCorrectionEnabled = profile.playbackDSPEnabled == true
        playbackOutputCorrections = profile.channels.compactMap { channel in
            guard configuration.selectedOutputDeviceUIDs.contains(channel.endpoint.deviceUID),
                  abs(channel.endpoint.sampleRate - configuration.sampleRate) < 0.5,
                  matrixOutputIndex(for: channel.endpoint) != nil else {
                return nil
            }
            let included = channel.isIncluded
            let role = channel.role ?? .unassigned
            return OutputPlaybackCorrection(
                endpoint: channel.endpoint,
                role: role,
                levelTrimDB: included ? Float(channel.levelTrimDB) : 0,
                lowFrequencyAlignmentDB: included ? channel.effectiveLowFrequencyAlignmentDB : nil,
                delayMilliseconds: included ? Float(channel.delayMilliseconds) : 0,
                invertPolarity: included && channel.invertPolarity,
                phaseEnabled: included && channel.phaseAlignmentEnabled == true,
                phaseReferenceFrequencyHz: Float(
                    channel.phaseReferenceFrequencyHz ?? (role.isLowFrequency ? 80 : 1_000)
                ),
                phaseLagDegrees: included ? Float(channel.phaseLagDegrees ?? 0) : 0
            )
        }
        invalidateRoutingDerivedState()
    }

    private func reconcileMatrixTopology() {
        let inputs = previewInputLabels()
        let outputs = previewOutputLabels()
        configuration.resizeMatrix(
            inputCount: max(1, inputs.count),
            outputCount: max(1, outputs.count)
        )
        meters.resize(
            inputCount: configuration.matrixInputCount,
            outputCount: configuration.matrixOutputCount
        )
        selectedCell.input = min(selectedCell.input, configuration.matrixInputCount - 1)
        selectedCell.output = min(selectedCell.output, configuration.matrixOutputCount - 1)
        selectedCells = Set(selectedCells.filter {
            $0.input < configuration.matrixInputCount && $0.output < configuration.matrixOutputCount
        })
        if selectedCells.isEmpty { selectedCells = [selectedCell] }
        hiddenInputChannels = hiddenInputChannels.filter { $0 < configuration.matrixInputCount }
        hiddenOutputChannels = hiddenOutputChannels.filter { $0 < configuration.matrixOutputCount }
    }

    private func previewInputLabels() -> [String] {
        var labels: [String] = []
        for uid in configuration.selectedInputDeviceUIDs {
            guard let device = catalog.devices.first(where: { $0.uid == uid }) else { continue }
            for channel in 0..<device.inputChannelCount {
                labels.append("\(device.name) · In \(channel + 1) · ASRC")
                if labels.count == routerMaximumChannelCount { return labels }
            }
        }
        for bundleID in matrixAppBundleIDs {
            let route = configuration.appRoutes.first(where: { $0.bundleID == bundleID })
            let name = catalog.processes.first(where: { $0.bundleID == bundleID })?.name
                ?? route?.displayName
                ?? bundleID
            labels.append(contentsOf: ["\(name) · L", "\(name) · R"])
            if labels.count >= routerMaximumChannelCount { break }
        }
        return Array(labels.prefix(routerMaximumChannelCount))
    }

    private func previewOutputLabels() -> [String] {
        var labels: [String] = []
        for uid in configuration.selectedOutputDeviceUIDs {
            guard let device = catalog.devices.first(where: { $0.uid == uid }) else { continue }
            for channel in 0..<device.outputChannelCount {
                labels.append("\(device.name) · Out \(channel + 1)")
                if labels.count == routerMaximumChannelCount { return labels }
            }
        }
        return labels
    }

    private func moveSelectionToVisibleCell() {
        if hiddenInputChannels.contains(selectedCell.input),
           let input = (0..<inputChannelCount).first(where: { !hiddenInputChannels.contains($0) }) {
            selectedCell.input = input
        }
        if hiddenOutputChannels.contains(selectedCell.output),
           let output = (0..<outputChannelCount).first(where: { !hiddenOutputChannels.contains($0) }) {
            selectedCell.output = output
        }
        selectedCells = [selectedCell]
    }

    private func refreshAppRouteStatuses() {
        appRoutingController.refreshStatuses { [weak self] runningStatuses in
            guard let self else { return }
            var merged = self.runtimeUI.appRouteStatuses
            for (bundleID, status) in runningStatuses { merged[bundleID] = status }
            if merged != self.runtimeUI.appRouteStatuses {
                self.runtimeUI.appRouteStatuses = merged
            }
        }
    }

    private func paddedLabels(_ labels: [String], count: Int, prefix: String) -> [String] {
        var result = Array(labels.prefix(count))
        while result.count < count {
            result.append(L("\(prefix) \(result.count + 1) · 未綁定", "\(prefix) \(result.count + 1) · Unassigned"))
        }
        return result
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let value = configuration
        let task = DispatchWorkItem { [persistence] in
            try? persistence.save(value)
        }
        saveTask = task
        persistenceQueue.asyncAfter(deadline: .now() + 0.25, execute: task)
    }

    func saveNow() throws {
        saveTask?.cancel()
        saveTask = nil
        let value = configuration
        try persistenceQueue.sync { try persistence.save(value) }
    }

    func installRestoredConfiguration(_ value: RouterConfiguration) throws {
        guard !topologyLocked, !calibrationAudioActive else {
            throw RouterBackupError.routerMustBeStopped
        }
        var restored = value
        restored.normalize()
        try controller.matrixDSP.configure(
            inputCount: restored.matrixInputCount,
            outputCount: restored.matrixOutputCount
        )
        controller.matrixDSP.setAllGains(
            restored.matrixGains,
            inputCount: restored.matrixInputCount,
            outputCount: restored.matrixOutputCount
        )

        configuration = restored
        meters.resize(
            inputCount: restored.matrixInputCount,
            outputCount: restored.matrixOutputCount
        )
        selectedCell.input = min(selectedCell.input, restored.matrixInputCount - 1)
        selectedCell.output = min(selectedCell.output, restored.matrixOutputCount - 1)
        selectedCells = Set(selectedCells.filter {
            $0.input < restored.matrixInputCount && $0.output < restored.matrixOutputCount
        })
        if selectedCells.isEmpty { selectedCells = [selectedCell] }
        hiddenInputChannels = Set(
            (UserDefaults.standard.array(forKey: "matrixHiddenInputChannels") as? [Int] ?? [])
                .filter { $0 < restored.matrixInputCount }
        )
        hiddenOutputChannels = Set(
            (UserDefaults.standard.array(forKey: "matrixHiddenOutputChannels") as? [Int] ?? [])
                .filter { $0 < restored.matrixOutputCount }
        )
        invalidateRoutingDerivedState()
        applyAppRouting()
    }

    func applyRestoredPersistentPreferences() {
        let defaults = UserDefaults.standard
        reloadMatrixRoutingProfiles()
        bassManagementSettings = defaults.data(forKey: "bassManagementPlaybackSettings")
            .flatMap { try? JSONDecoder().decode(BassManagementPlaybackSettings.self, from: $0) } ?? .init()
        invalidateRoutingDerivedState()
        setDolbyLFEHeadroomMode(DolbyLFEHeadroomMode(
            rawValue: defaults.string(forKey: "dolbyLFEHeadroomMode") ?? ""
        ) ?? .fullAlignment)
        let restoredMaster = defaults.object(forKey: "audioFlowMasterAttenuationDB") == nil
            ? 0 : defaults.double(forKey: "audioFlowMasterAttenuationDB")
        setNightAttenuationDB(
            defaults.object(forKey: "audioFlowNightAttenuationDB") == nil
                ? 0 : defaults.double(forKey: "audioFlowNightAttenuationDB")
        )
        setLowFrequencySafetyAttenuationDB(
            defaults.object(forKey: "audioFlowLowFrequencySafetyAttenuationDB") == nil
                ? OutputSafetyGainPolicy.defaultLowFrequencySafetyDecibels
                : defaults.double(forKey: "audioFlowLowFrequencySafetyAttenuationDB")
        )
        setLowFrequencySafetyEnabled(
            defaults.object(forKey: "audioFlowLowFrequencySafetyEnabled") == nil
                ? false : defaults.bool(forKey: "audioFlowLowFrequencySafetyEnabled")
        )

        let referencePhon = defaults.object(forKey: "loudnessPreviewReferencePhon") == nil
            ? 80.0 : defaults.double(forKey: "loudnessPreviewReferencePhon")
        let bassMaximum = defaults.object(forKey: "loudnessPreviewBassMaximumDB") == nil
            ? 10.0 : defaults.double(forKey: "loudnessPreviewBassMaximumDB")
        let trebleMaximum = defaults.object(forKey: "loudnessPreviewTrebleMaximumDB") == nil
            ? 3.0 : defaults.double(forKey: "loudnessPreviewTrebleMaximumDB")
        let lowMaximum = defaults.object(forKey: "loudnessRuntimeMaximumLowFrequencyDB") == nil
            ? 6.0 : defaults.double(forKey: "loudnessRuntimeMaximumLowFrequencyDB")
        let backend = LoudnessRuntimeBackend(
            rawValue: defaults.string(forKey: "loudnessRuntimeBackend") ?? ""
        ) ?? .sosBiquad
        let lfeMode = LoudnessLFEMode(
            rawValue: defaults.string(forKey: "loudnessRuntimeLFEMode") ?? ""
        ) ?? .independentLowFrequency
        setDolbyLFEBoostEnabled(defaults.bool(forKey: "dolbyLFEPlaybackAlignmentEnabled"))
        setAndCommitMasterAttenuationDB(restoredMaster)
        defaults.set(1, forKey: "dolbyLFEHeadroomPolicyVersion")
        setLoudnessRuntimeConfiguration(.init(
            enabled: defaults.bool(forKey: "loudnessRuntimeEnabled"),
            backend: backend,
            lfeMode: lfeMode,
            referencePhon: referencePhon,
            targetPhon: min(referencePhon, max(20, referencePhon + masterAttenuationDB)),
            maximumBassBoostDB: bassMaximum,
            maximumTrebleBoostDB: trebleMaximum,
            maximumLowFrequencyBoostDB: lowMaximum,
            availableHeadroomDB: loudnessAvailableHeadroomDB,
            firTapCount: 129
        ))
    }

    private func updateMeters() {
        // Matrix meters are secondary UI work. Do not publish a new Canvas
        // snapshot while the user is dragging the high-priority Master
        // control; the next tick after release resumes normal metering.
        // Meter rendering is only useful while the app is in the foreground;
        // Core Audio continues processing without these UI snapshots.
        guard NSApp.isActive else { return }
        if masterControlEditInProgress {
            masterGestureSuppressedMeterRefreshCount &+= 1
            return
        }
        guard controller.state.isRunning else {
            meters.decay(
                inputCount: inputChannelCount,
                outputCount: outputChannelCount,
                factor: 0.72
            )
            return
        }
        let inputs = (0..<inputChannelCount).map { controller.matrixDSP.inputPeak(channel: $0) }
        let outputs = (0..<outputChannelCount).map { controller.matrixDSP.outputPeak(channel: $0) }
        meters.update(inputValues: inputs, outputValues: outputs, decay: 0.80)
    }

    func refreshMasterControlDiagnostics() { refreshRuntimeDiagnostics() }

    private func refreshRuntimeDiagnostics() {
        let running = controller.state.isRunning
        let inputDiagnostics = running ? controller.inputDiagnostics : []
        let outputDiagnostics = running ? controller.outputDiagnostics : nil
        let deviceControlDiagnostics: [AudioDeviceControlRuntimeDiagnostics]
        if running {
            let now = ProcessInfo.processInfo.systemUptime
            if cachedDeviceControlDiagnostics.isEmpty
                || now >= deviceControlDiagnosticsNextRefreshUptime {
                cachedDeviceControlDiagnostics = controller.deviceControlDiagnostics
                deviceControlDiagnosticsNextRefreshUptime = now + 2.0
            }
            deviceControlDiagnostics = cachedDeviceControlDiagnostics
        } else {
            cachedDeviceControlDiagnostics.removeAll(keepingCapacity: true)
            deviceControlDiagnosticsNextRefreshUptime = 0
            deviceControlDiagnostics = []
        }
        if running { releaseRetiredLFEPeakBudgetIfSettled() }
        let outputTrimDiagnostics = running ? controller.outputLevelTrimDiagnostics : []
        let gatedCount = outputTrimDiagnostics
            .filter { !$0.integratedBassHeadroom }
            .reduce(UInt64(0)) { $0 + $1.lfeGatedBlockCount }
        if gatedCount > lastLFEGatedBlockCount {
            appendAudioFlowEvent(.safety, L("LFE overload gate 阻斷異常 block；請檢查 Loudness transition／上游峰值，並非完整 +10 校正成功。", "LFE overload gate blocked abnormal block(s); inspect Loudness transitions / upstream peaks—this is not a clean full +10 calibration."))
        }
        lastLFEGatedBlockCount = gatedCount
        let outputTrimContractAudit = OutputTrimContractAuditor.audit(
            expectedDecibels: running && !calibrationAudioActive
                ? lastAppliedOutputTrimDB
                : nil,
            runtimeDiagnostics: outputTrimDiagnostics,
            permittedLFELimitedOutputs: Set(lastAppliedLFEPlaybackModes.indices.filter {
                lastAppliedLFEPlaybackModes[$0] == 2
            })
        )
        let outputTrimSubmissionCause: String
        if calibrationAudioActive {
            outputTrimSubmissionCause = L("校準量測 graph（契約暫停）", "Calibration measurement graph (contract paused)")
        } else if running {
            outputTrimSubmissionCause = lastOutputTrimSubmissionCause.title
        } else {
            outputTrimSubmissionCause = L("Router 已停止", "Router stopped")
        }
        let playbackFIRDiagnostics = running
            ? controller.playbackFIRDiagnostics
            : FIRPlaybackRuntimeDiagnostics(
                installed: false,
                laneCount: 0,
                latencySamples: 0,
                currentWetMix: 0,
                targetWetMix: 0,
                automaticDryFallbackCount: 0,
                overloadSampleCount: 0,
                nonFiniteSampleCount: 0
            )
        let playbackFIRHotSwapDiagnostics = running
            ? controller.playbackFIRHotSwapDiagnostics
            : FIRPlaybackHotSwapRuntimeDiagnostics()
        runtimeUI.updateDiagnostics(
            inputDiagnostics: inputDiagnostics,
            outputDiagnostics: outputDiagnostics,
            deviceControlDiagnostics: deviceControlDiagnostics,
            outputTrimDiagnostics: outputTrimDiagnostics,
            outputTrimContractAudit: outputTrimContractAudit,
            outputTrimSubmissionCause: outputTrimSubmissionCause,
            playbackFIRDiagnostics: playbackFIRDiagnostics,
            playbackFIRHotSwapDiagnostics: playbackFIRHotSwapDiagnostics,
            loudnessDiagnostics: running ? controller.loudnessDiagnostics : LoudnessRuntimeDiagnostics()
        )
        let fallbackCount = runtimeUI.playbackFIRDiagnostics.automaticDryFallbackCount
        if fallbackCount > lastObservedFIRFallbackCount {
            appendAudioFlowEvent(
                .safety,
                L("FIR automatic dry fallback 增加至 \(fallbackCount)。", "FIR automatic dry fallback count increased to \(fallbackCount).")
            )
        }
        lastObservedFIRFallbackCount = fallbackCount
        let matrixProtection = controller.matrixHeadroomProtectionGeneration
        if matrixProtection > lastObservedMatrixHeadroomProtectionGeneration {
            appendAudioFlowEvent(
                .safety,
                controller.matrixHeadroomProtectionMessage
                    ?? L("Matrix／FIR headroom protection 已觸發。", "Matrix / FIR headroom protection triggered.")
            )
        }
        lastObservedMatrixHeadroomProtectionGeneration = matrixProtection
        observeOutputTrimContract(outputTrimContractAudit)
        observeInputViolations()
        observeBlockViolations()
        observeHardwareRuntimeFaults()
        observeDeviceControlChanges()
        refreshIncidentCaptureExport()
    }

    private func observeOutputTrimContract(_ audit: OutputTrimContractAudit) {
        guard audit.state == .failed else {
            if audit.state == .passed,
               previousOutputTrimContractFailureSignature != nil {
                appendAudioFlowEvent(
                    .info,
                    L("Output trim contract 已恢復：\(audit.observedOutputCount) ch target 與預期一致（gen \(audit.snapshotGeneration)）。", "Output trim contract restored: \(audit.observedOutputCount) ch targets match expected (gen \(audit.snapshotGeneration)).")
                )
            }
            if audit.state != .waiting {
                previousOutputTrimContractFailureSignature = nil
            }
            return
        }

        let mismatchedOutputs = audit.mismatches
            .prefix(8)
            .map { "OUT \($0.outputIndex + 1)" }
            .joined(separator: L("、", ", "))
        let signature = [
            audit.issue.rawValue,
            "\(audit.expectedOutputCount)",
            "\(audit.observedOutputCount)",
            audit.invalidExpectedOutputIndices.map(String.init).joined(separator: ","),
            audit.invalidRuntimeOutputIndices.map(String.init).joined(separator: ","),
            audit.mismatches.map { "\($0.outputIndex):\(String(format: "%.3f", $0.absoluteErrorDecibels))" }
                .joined(separator: ",")
        ].joined(separator: "|")
        guard signature != previousOutputTrimContractFailureSignature else { return }
        previousOutputTrimContractFailureSignature = signature

        let mismatchDetail = mismatchedOutputs.isEmpty
            ? ""
            : String(
                format: L("；%@ target 不一致，最大誤差 %.3f dB", "; %@ target mismatch, max error %.3f dB"),
                mismatchedOutputs,
                audit.maximumAbsoluteErrorDecibels
            )
        appendAudioFlowEvent(
            .safety,
            L("Output trim contract FAIL（\(audit.issue.rawValue)）：預期 \(audit.expectedOutputCount) ch／DSP \(audit.observedOutputCount) ch／gen \(audit.snapshotGeneration)\(mismatchDetail)。", "Output trim contract FAIL (\(audit.issue.rawValue)): expected \(audit.expectedOutputCount) ch / DSP \(audit.observedOutputCount) ch / gen \(audit.snapshotGeneration)\(mismatchDetail).")
        )
    }

    func setProgramRecordingActive(_ active: Bool) { programRecordingActive = active }
    func programRecordingLoudnessDesigns() -> [RecordedLoudnessDesign] { recordedLoudnessDesigns }

    func programRecordingParameterData() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func object<T: Encodable>(_ value: T) throws -> Any {
            try JSONSerialization.jsonObject(with: encoder.encode(value), options: [.fragmentsAllowed])
        }
        let fir = controller.programRecordingFIRDiagnostics
        let trims = controller.outputLevelTrimDiagnostics.enumerated().map { i, d -> [String: Any] in
            ["logicalOutput": i, "currentLinearGain": d.currentLinearGain, "targetLinearGain": d.targetLinearGain,
             "generation": d.snapshotGeneration, "lfeProtectionMode": d.lfeProtectionMode,
             "lfeReductionDB": d.lfeReductionDB, "integratedBassHeadroom": d.integratedBassHeadroom]
        }
        let prefs = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "com.example.AudioMatrixRouter") ?? [:]
        let audioPrefs = prefs.filter { key, _ in
            let name = key.lowercased()
            return ["loudness", "bass", "dolby", "router", "night", "lowfrequency", "firplayback"].contains { name.hasPrefix($0) }
                && !["token", "secret", "password", "auth"].contains { name.contains($0) }
        }.mapValues { value -> Any in (value as? Data).map { ["base64": $0.base64EncodedString()] } ?? value }
        let values: [String: Any] = [
            "schemaVersion": 1,
            "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            "appBuild": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            "routerState": controller.state.label,
            "inputLabels": controller.inputLabels, "outputLabels": controller.outputLabels,
            "appliedRoutingProfileID": matrixRoutingAppliedProfileID?.uuidString as Any,
            "configuration": try object(configuration), "bass": try object(bassManagementSettings),
            "loudness": try object(loudnessRuntimeConfiguration), "masterDB": masterAttenuationDB,
            "masterUpperLimitDB": masterUpperLimitDB, "nightDB": nightAttenuationDB,
            "subSafetyEnabled": lowFrequencySafetyEnabled, "subSafetyDB": lowFrequencySafetyAttenuationDB,
            "dolbyRequested": dolbyLFEBoostRequested, "dolbyActive": dolbyLFEBoostActive,
            "dolbyMode": dolbyLFEHeadroomMode.rawValue,
            "profileDSPEnabled": playbackOutputCorrectionEnabled,
            "outputCorrections": try object(playbackOutputCorrections),
            "outputGainLedger": try object(routedOutputIndices.compactMap { gainLedger(forOutput: $0) }),
            "observedFinalGains": trims,
            "firTelemetry": ["installed": fir.installed, "currentWetMix": fir.currentWetMix,
                "targetWetMix": fir.targetWetMix, "latencySamples": fir.latencySamples,
                "automaticDryFallbackCount": fir.automaticDryFallbackCount],
            "firBankIDs": controller.programRecordingFIRDeployments.map { $0.id.uuidString },
            "loudnessDesignIDs": recordedLoudnessDesigns.map(\.id),
            "audioPreferences": audioPrefs
        ]
        return try JSONSerialization.data(withJSONObject: programRecordingJSONSafe(values), options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
    }

    func programRecordingHardwareData() -> Data {
        let out = controller.outputDiagnostics
        let values: [String: Any] = [
            "observedAt": Date().formatted(.iso8601), "routerState": controller.state.label,
            "output": ["sampleRate": out?.sampleRate as Any, "callbacks": out?.callbackCount as Any,
                "actualCallbackFrames": out?.lastFrameCount as Any, "deadlineMisses": out?.deadlineMissCount as Any,
                "processorOverloads": out?.processorOverloadCount as Any],
            "inputs": controller.inputDiagnostics.map { d in
                ["id": d.id, "name": d.name, "sourceRate": d.sourceSampleRate,
                 "engineRate": d.engineSampleRate, "callbacks": d.callbackCount,
                 "droppedFrames": d.droppedFrameCount, "underruns": d.underrunCount] as [String: Any]
            },
            "devices": controller.deviceControlDiagnostics.map { d in
                ["uid": d.uid, "name": d.name, "input": d.selectedAsInput, "output": d.selectedAsOutput,
                 "nominalRate": d.nominalSampleRate as Any, "actualRate": d.actualSampleRate as Any,
                 "virtualMainVolume": d.virtualMainOutputVolume as Any,
                 "mainVolume": d.mainOutputVolume as Any, "muted": d.mainOutputMuted as Any] as [String: Any]
            }
        ]
        return (try? JSONSerialization.data(withJSONObject: programRecordingJSONSafe(values), options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
    }

    private func refreshIncidentCaptureExport() {
        let diagnostics = controller.incidentCaptureDiagnostics
        guard diagnostics.state == .frozen,
              !incidentCaptureExportInProgress,
              !incidentCaptureExportedForCurrentArm,
              let snapshot = controller.copyIncidentCapture() else { return }
        incidentCaptureExportedForCurrentArm = true
        incidentCaptureExportInProgress = true
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let fileName = "AudioMatrix-noise-incident-IN\(snapshot.inputChannel + 1)-OUT\(snapshot.outputChannel + 1)-\(formatter.string(from: Date())).wav"
        let directory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent("AudioMatrixRouter/IncidentCaptures", isDirectory: true)
        let url = directory.appendingPathComponent(fileName)
        let reportURL = url.deletingPathExtension().appendingPathExtension("txt")
        let captureDate = Date()
        let hardware = runtimeUI.outputDiagnostics
        let processingContext = incidentCaptureProcessingContext
        let currentProcessingContext = makeIncidentCaptureProcessingContext(
            input: snapshot.inputChannel,
            output: snapshot.outputChannel
        )
        let processingContextStable = processingContext != nil
            && processingContext == currentProcessingContext
        let diagnosticContext = ([
            "capturedAt=\(captureDate.formatted(.iso8601))",
            "outputTap=\(snapshot.outputCapturedFromHardwareBuffer ? "primary AUHAL client buffer after copy" : "post-trim logical output fallback")",
            "hardwareCallbacks=\(hardware?.callbackCount ?? 0)",
            "deadlineMiss=\(hardware?.deadlineMissCount ?? 0)",
            "processorOverload=\(hardware?.processorOverloadCount ?? 0)"
        ] + runtimeUI.inputDiagnostics.map {
            "input \($0.name) callbacks=\($0.callbackCount) drop=\($0.droppedFrameCount) underrun=\($0.underrunCount) ring=\($0.availableFrameCount)"
        }).joined(separator: "\n")
        incidentCaptureStatus = L("正在保存雙聲道 Float32 WAV…", "Saving stereo Float32 WAV…")
        Task { [weak self] in
            do {
                let classification = try await Task.detached(priority: .utility) {
                    try Float32WAVWriter.writeStereo(
                        input: snapshot.inputSamples,
                        output: snapshot.outputSamples,
                        sampleRate: snapshot.sampleRate,
                        to: url
                    )
                    let analysis = AudioIncidentCaptureAnalysis.analyze(
                        input: snapshot.inputSamples,
                        output: snapshot.outputSamples
                    )
                    let classification = AudioIncidentCaptureClassifier.classify(
                        analysis: analysis,
                        context: processingContext,
                        processingContextStable: processingContextStable
                    )
                    let report = Self.incidentAnalysisReport(
                        snapshot: snapshot,
                        analysis: analysis,
                        classification: classification,
                        processingContext: processingContext,
                        processingContextStable: processingContextStable,
                        diagnosticContext: diagnosticContext
                    )
                    try FileManager.default.createDirectory(
                        at: reportURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try report.write(to: reportURL, atomically: true, encoding: .utf8)
                    return classification
                }.value
                guard let self else { return }
                self.latestIncidentCaptureURL = url
                let outputTap = snapshot.outputCapturedFromHardwareBuffer
                    ? "AUHAL client buffer" : "post-trim fallback"
                let verdict: String
                let severity: AudioFlowEvent.Severity
                switch classification.verdict {
                case .digitalPathPreserved:
                    verdict = L("數位路徑為固定增益；捕捉範圍內 Router 未新增雜訊", "Digital path kept fixed gain; Router introduced no noise within the captured window")
                    severity = .warning
                case .routerPathDivergence:
                    verdict = L("透明單一路徑出現非預期差異；已標記 Router 數位路徑", "Unexpected divergence on transparent single path; Router digital path flagged")
                    severity = .safety
                case .indeterminate:
                    let reasons = classification.ambiguities
                        .map(\.rawValue)
                        .joined(separator: ",")
                    verdict = L("有刻意或變動中的處理，無法由雙點波形定責（\(reasons)）", "Active or changing processing prevents two-point waveform attribution (\(reasons))")
                    severity = .warning
                case .insufficientSignal:
                    verdict = L("捕捉訊號能量不足或分析無效，無法判定", "Captured signal level too low or analysis invalid; indeterminate")
                    severity = .warning
                }
                self.incidentCaptureStatus = L("已保存：\(url.lastPathComponent)（左＝IN \(snapshot.inputChannel + 1) Matrix 前；右＝OUT \(snapshot.outputChannel + 1) \(outputTap)）· \(verdict)", "Saved: \(url.lastPathComponent) (L=IN \(snapshot.inputChannel + 1) pre-Matrix; R=OUT \(snapshot.outputChannel + 1) \(outputTap)) · \(verdict)")
                self.appendAudioFlowEvent(
                    severity,
                    L("隨機雜音事件 WAV／分析已保存：\(url.path) · \(verdict)", "Random noise incident WAV / analysis saved: \(url.path) · \(verdict)")
                )
                self.incidentCaptureProcessingContext = nil
            } catch {
                guard let self else { return }
                self.incidentCaptureStatus = L("保存失敗：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)")
                self.incidentCaptureExportedForCurrentArm = false
                self.appendAudioFlowEvent(.safety, L("隨機雜音事件保存失敗：\(error.localizedDescription)", "Failed to save random noise incident: \(error.localizedDescription)"))
            }
            self?.incidentCaptureExportInProgress = false
        }
    }

    nonisolated private static func incidentAnalysisReport(
        snapshot: AudioIncidentCaptureSnapshot,
        analysis: AudioIncidentCaptureAnalysis?,
        classification: AudioIncidentCaptureClassification,
        processingContext: AudioIncidentCaptureProcessingContext?,
        processingContextStable: Bool,
        diagnosticContext: String
    ) -> String {
        func number(_ value: Double?) -> String {
            value.map { String(format: "%.15g", $0) } ?? "n/a"
        }
        let ambiguities = classification.ambiguities.isEmpty
            ? "none"
            : classification.ambiguities.map(\.rawValue).joined(separator: ",")
        return [
            "Audio Matrix Router incident capture analysis",
            "inputChannel=\(snapshot.inputChannel + 1)",
            "outputChannel=\(snapshot.outputChannel + 1)",
            "sampleRate=\(snapshot.sampleRate)",
            "sampleCount=\(analysis?.sampleCount ?? 0)",
            "inputPeak=\(number(analysis?.inputPeak))",
            "outputPeak=\(number(analysis?.outputPeak))",
            "fittedLinearGain=\(number(analysis?.fittedLinearGain))",
            "fittedGainDB=\(number(analysis?.fittedGainDecibels))",
            "correlation=\(number(analysis?.correlation))",
            "residualPeak=\(number(analysis?.residualPeak))",
            "residualRMS=\(number(analysis?.residualRMS))",
            "maximumInputStep=\(number(analysis?.maximumInputStep))",
            "classification=\(classification.verdict.rawValue)",
            "ambiguities=\(ambiguities)",
            "processingContextStable=\(processingContextStable)",
            "activeMatrixInputCount=\(processingContext?.activeMatrixInputCount.description ?? "n/a")",
            "selectedMatrixGain=\(number(processingContext?.selectedMatrixGain))",
            "outputTrimTargetDB=\(number(processingContext?.outputTrimTargetDecibels))",
            "outputPolarityInverted=\(processingContext?.outputPolarityInverted.description ?? "n/a")",
            "outputDelayMilliseconds=\(number(processingContext?.outputDelayMilliseconds))",
            "outputPhaseAlignmentEnabled=\(processingContext?.outputPhaseAlignmentEnabled.description ?? "n/a")",
            "playbackFIRInstalled=\(processingContext?.playbackFIRInstalled.description ?? "n/a")",
            "realtimeLoudnessEnabled=\(processingContext?.realtimeLoudnessEnabled.description ?? "n/a")",
            "verdictScope=two-point digital capture only; analogue DAC/amplifier/cable/speaker faults remain outside this verdict",
            diagnosticContext
        ].joined(separator: "\n") + "\n"
    }

    private func observeInputViolations() {
        for input in runtimeUI.inputDiagnostics {
            let previous = previousInputViolationCounts[input.id] ?? (0, 0, 0, 0, 0, 0)
            if input.capturedOverRangeCount > previous.capturedOver {
                appendAudioFlowEvent(
                    .safety,
                    L("\(input.name) 在進入 App 前已超過 0 dBFS（累計 \(input.capturedOverRangeCount) samples）。", "\(input.name) exceeded 0 dBFS before entering the app (\(input.capturedOverRangeCount) samples total).")
                )
            }
            if input.capturedNonFiniteCount > previous.capturedNonFinite {
                appendAudioFlowEvent(
                    .safety,
                    L("\(input.name) 在進入 App 前出現 NaN／Infinity。", "\(input.name) produced NaN / Infinity before entering the app.")
                )
            }
            if input.engineOverRangeCount > previous.engineOver {
                appendAudioFlowEvent(
                    .safety,
                    L("\(input.name) 經 ring／ASRC 後超過 0 dBFS。", "\(input.name) exceeded 0 dBFS after ring / ASRC.")
                )
            }
            if input.engineNonFiniteCount > previous.engineNonFinite {
                appendAudioFlowEvent(
                    .safety,
                    L("\(input.name) 經 ring／ASRC 後出現 NaN／Infinity。", "\(input.name) produced NaN / Infinity after ring / ASRC.")
                )
            }
            if input.droppedFrameCount > previous.dropped {
                appendAudioFlowEvent(
                    .safety,
                    L("\(input.name) input ring overflow：新增 dropped frames \(input.droppedFrameCount - previous.dropped)，累計 \(input.droppedFrameCount)。", "\(input.name) input ring overflow: +\(input.droppedFrameCount - previous.dropped) dropped frames (\(input.droppedFrameCount) total).")
                )
            }
            if input.underrunCount > previous.underrun {
                appendAudioFlowEvent(
                    .safety,
                    L("\(input.name) input ring underrun：新增 \(input.underrunCount - previous.underrun) 次，累計 \(input.underrunCount)。", "\(input.name) input ring underrun: +\(input.underrunCount - previous.underrun) (\(input.underrunCount) total).")
                )
            }
            let highOccupancy = input.ringCapacityFrameCount > 0
                && input.availableFrameCount * 10 >= input.ringCapacityFrameCount * 9
            if highOccupancy && previousHighInputRingOccupancy.insert(input.id).inserted {
                appendAudioFlowEvent(
                    .warning,
                    L("\(input.name) input ring 已達 \(input.availableFrameCount)/\(input.ringCapacityFrameCount) frames（≥90%）；裝置時鐘正在逼近 overflow。", "\(input.name) input ring reached \(input.availableFrameCount)/\(input.ringCapacityFrameCount) frames (≥90%); device clock is approaching overflow.")
                )
            } else if !highOccupancy {
                previousHighInputRingOccupancy.remove(input.id)
            }
            previousInputViolationCounts[input.id] = (
                input.capturedOverRangeCount,
                input.capturedNonFiniteCount,
                input.engineOverRangeCount,
                input.engineNonFiniteCount,
                input.droppedFrameCount,
                input.underrunCount
            )
        }
    }

    private func observeHardwareRuntimeFaults() {
        guard let hardware = runtimeUI.outputDiagnostics else {
            previousHardwareDeadlineMissCount = 0
            previousHardwareOverloadCount = 0
            return
        }
        if hardware.deadlineMissCount > previousHardwareDeadlineMissCount {
            appendAudioFlowEvent(
                .warning,
                L("Core Audio callback deadline miss 增加至 \(hardware.deadlineMissCount)。", "Core Audio callback deadline misses increased to \(hardware.deadlineMissCount).")
            )
        }
        if hardware.processorOverloadCount > previousHardwareOverloadCount {
            appendAudioFlowEvent(
                .safety,
                L("Core Audio 回報硬體 processor overload 增加至 \(hardware.processorOverloadCount)。", "Core Audio reported hardware processor overloads increased to \(hardware.processorOverloadCount).")
            )
        }
        previousHardwareDeadlineMissCount = hardware.deadlineMissCount
        previousHardwareOverloadCount = hardware.processorOverloadCount
    }

    private func observeDeviceControlChanges() {
        for device in runtimeUI.deviceControlDiagnostics {
            defer { previousDeviceControlDiagnostics[device.id] = device }
            guard let previous = previousDeviceControlDiagnostics[device.id] else { continue }
            var changes: [String] = []
            if scalarChanged(previous.virtualMainOutputVolume, device.virtualMainOutputVolume) {
                changes.append("virtual volume \(optionalScalarText(previous.virtualMainOutputVolume)) → \(optionalScalarText(device.virtualMainOutputVolume))")
            }
            if scalarChanged(previous.mainOutputVolume, device.mainOutputVolume) {
                changes.append("main volume \(optionalScalarText(previous.mainOutputVolume)) → \(optionalScalarText(device.mainOutputVolume))")
            }
            if previous.mainOutputMuted != device.mainOutputMuted {
                changes.append("mute \(String(describing: previous.mainOutputMuted)) → \(String(describing: device.mainOutputMuted))")
            }
            if previous.isDefaultOutput != device.isDefaultOutput {
                changes.append("default output \(previous.isDefaultOutput) → \(device.isDefaultOutput)")
            }
            if doubleChanged(previous.nominalSampleRate, device.nominalSampleRate, tolerance: 0.5) {
                changes.append("nominal rate \(String(describing: previous.nominalSampleRate)) → \(String(describing: device.nominalSampleRate))")
            }
            let actualRateTolerance = max(
                10,
                (device.nominalSampleRate ?? previous.nominalSampleRate ?? 0) * 0.000_5
            )
            if doubleChanged(
                previous.actualSampleRate,
                device.actualSampleRate,
                tolerance: actualRateTolerance
            ) {
                changes.append("actual rate \(String(describing: previous.actualSampleRate)) → \(String(describing: device.actualSampleRate))")
            }
            if !changes.isEmpty {
                appendAudioFlowEvent(
                    .warning,
                    L("Core Audio device state：\(device.name) · \(changes.joined(separator: "；"))", "Core Audio device state: \(device.name) · \(changes.joined(separator: "; "))")
                )
            }
        }
    }

    private func scalarChanged(_ lhs: Float?, _ rhs: Float?) -> Bool {
        switch (lhs, rhs) {
        case let (.some(left), .some(right)): return abs(left - right) > 0.000_01
        case (.none, .none): return false
        default: return true
        }
    }

    private func doubleChanged(_ lhs: Double?, _ rhs: Double?, tolerance: Double) -> Bool {
        switch (lhs, rhs) {
        case let (.some(left), .some(right)): return abs(left - right) > tolerance
        case (.none, .none): return false
        default: return true
        }
    }

    private func optionalScalarText(_ value: Float?) -> String {
        value.map { String(format: "%.5f", $0) } ?? "n/a"
    }

    private func observeBlockViolations() {
        for output in routedOutputIndices
        where runtimeUI.outputTrimDiagnostics.indices.contains(output) {
            let diagnostic = runtimeUI.outputTrimDiagnostics[output]
            let previous = previousBlockViolationCounts[output] ?? (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            if !diagnostic.integratedBassHeadroom && diagnostic.matrixOverRangeCount > previous.matrix {
                appendAudioFlowEvent(
                    .safety,
                    L("OUT \(output + 1) Matrix sum 超過 0 dBFS；請對照 Bass 預留與 Timing／Phase 峰值確認後續是否 clipping。", "OUT \(output + 1) Matrix sum exceeded 0 dBFS; check Bass headroom and Timing/Phase peaks to confirm whether downstream clipping occurred.")
                )
            }
            if diagnostic.firBypassMismatchCount > previous.fir {
                appendAudioFlowEvent(
                    .safety,
                    L("OUT \(output + 1) FIR 顯示 bypass，但 block 前後 samples 不一致。", "OUT \(output + 1) FIR reports bypassed, yet pre- and post-block samples differ.")
                )
            }
            if diagnostic.timingOverRangeCount > previous.timing {
                appendAudioFlowEvent(
                    .safety,
                    diagnostic.integratedBassHeadroom
                        ? L("OUT \(output + 1) 超過 Timing 浮點邊界或含非有限值。", "OUT \(output + 1) exceeded Timing floating-point bounds or contained non-finite values.")
                        : L("OUT \(output + 1) Timing／Phase block 在 clipping 前超過 0 dBFS。", "OUT \(output + 1) Timing/Phase block exceeded 0 dBFS prior to clipping.")
                )
            }
            if diagnostic.integratedBassHeadroom {
                if diagnostic.lfeLimitedSampleCount > 0 && previous.peakLimited == 0 {
                    appendAudioFlowEvent(.warning, L("OUT \(output + 1) 整合預留的輸出峰值保護已介入。", "OUT \(output + 1) integrated-headroom output peak protection engaged."))
                }
                if diagnostic.lfeGatedBlockCount > 0 && previous.peakGated == 0 {
                    appendAudioFlowEvent(.safety, L("OUT \(output + 1) 輸出峰值保護已阻斷含非有限值的 block。", "OUT \(output + 1) output peak protection blocked a block containing non-finite values."))
                }
            }
            if diagnostic.trimViolationCount > previous.trim {
                appendAudioFlowEvent(
                    .safety,
                    L("OUT \(output + 1) Trim block 輸出超過輸入 × realtime gain 上界。", "OUT \(output + 1) Trim block output exceeded input × realtime gain upper bound.")
                )
            }
            if diagnostic.hardwareCopyMismatchCount > previous.hardware {
                appendAudioFlowEvent(
                    .safety,
                    L("OUT \(output + 1) 寫入 AUHAL buffer 後與來源 samples 不一致或聲道 buffer 無效。", "OUT \(output + 1) AUHAL buffer mismatch after write or invalid channel buffer.")
                )
            }
            if diagnostic.hardwareOverRangeCount > previous.hardwareOver {
                appendAudioFlowEvent(
                    .safety,
                    L("OUT \(output + 1) AUHAL buffer 出現超過 0 dBFS 的 samples（累計 \(diagnostic.hardwareOverRangeCount)）。", "OUT \(output + 1) AUHAL buffer contained samples above 0 dBFS (\(diagnostic.hardwareOverRangeCount) total).")
                )
            }
            if diagnostic.hardwareNonFiniteCount > previous.hardwareNonFinite {
                appendAudioFlowEvent(
                    .safety,
                    L("OUT \(output + 1) AUHAL buffer 出現 NaN／Infinity（累計 \(diagnostic.hardwareNonFiniteCount)）。", "OUT \(output + 1) AUHAL buffer contained NaN / Infinity (\(diagnostic.hardwareNonFiniteCount) total).")
                )
            }
            if diagnostic.outputUnderrunCount > previous.underrun {
                appendAudioFlowEvent(
                    .safety,
                    L("OUT \(output + 1) 次輸出 ring underrun；缺少的 frames 已輸出靜音。", "OUT \(output + 1) secondary output ring underrun; missing frames filled with silence.")
                )
            }
            if diagnostic.outputDroppedFrameCount > previous.dropped {
                appendAudioFlowEvent(
                    .safety,
                    L("OUT \(output + 1) 次輸出 ring overflow；累計 dropped frames \(diagnostic.outputDroppedFrameCount)。", "OUT \(output + 1) secondary output ring overflow; \(diagnostic.outputDroppedFrameCount) dropped frames total.")
                )
            }
            previousBlockViolationCounts[output] = (
                diagnostic.matrixOverRangeCount,
                diagnostic.timingOverRangeCount,
                diagnostic.firBypassMismatchCount,
                diagnostic.trimViolationCount,
                diagnostic.hardwareCopyMismatchCount,
                diagnostic.hardwareOverRangeCount,
                diagnostic.hardwareNonFiniteCount,
                diagnostic.outputUnderrunCount,
                diagnostic.outputDroppedFrameCount,
                diagnostic.lfeLimitedSampleCount,
                diagnostic.lfeGatedBlockCount
            )
        }
    }

    private func appendAudioFlowEvent(
        _ severity: AudioFlowEvent.Severity,
        _ message: String
    ) {
        audioFlowEvents.insert(.init(date: Date(), severity: severity, message: message), at: 0)
        if audioFlowEvents.count > 100 {
            audioFlowEvents.removeLast(audioFlowEvents.count - 100)
        }
    }

    deinit {
        meterTimer?.invalidate()
        appStatusTimer?.invalidate()
        masterTrimFlushTimer?.cancel()
        saveTask?.cancel()
        loudnessApplyTask?.cancel()
        loudnessMasterApplyTask?.cancel()
        appRoutingController.stop()
        lanControlServer.stop()
    }
}
