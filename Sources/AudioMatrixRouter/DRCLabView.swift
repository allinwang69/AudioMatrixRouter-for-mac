import AudioMatrixCore
import Foundation
import SwiftUI

struct DRCLabView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var router: RouterStore
    @ObservedObject var firPlaybackSoakMonitor: FIRPlaybackSoakMonitor
    @ObservedObject var workspaceSession: DRCWorkspaceSession
    /// CalibrationView keeps the workbench alive as a stable session, but the
    /// diagnostics poll must still stop when another Calibration section is
    /// visible.  This flag is UI lifecycle state only; it never gates audio.
    let isVisible: Bool
    @AppStorage("drcLabShowUnassignedSpeakers") private var showUnassignedSpeakers = false
    @AppStorage("synchronousDRCExitLayout") private var synchronousDRCExitLayoutRaw =
        SynchronousDRCStandardLayout.fiveOneFour.rawValue
    @AppStorage("loudnessPreviewReferencePhon") private var loudnessReferencePhon = 80.0
    @AppStorage("loudnessPreviewBassMaximumDB") private var loudnessBassMaximumDB = 10.0
    @AppStorage("loudnessPreviewTrebleMaximumDB") private var loudnessTrebleMaximumDB = 3.0
    @AppStorage("drcAutoEqualLoudnessEnabled") private var drcAutoEqualLoudnessEnabled = false
    @State private var firLaboratoryReport: FIRLaboratoryReport?
    @State private var firBenchmarkReport: FIRPerformanceBenchmarkReport?
    @State private var firBenchmarkIsRunning = false
    @State private var firBenchmarkSeconds = 5
    @State private var firLongRunReport: FIRLongRunValidationReport?
    @State private var dualBankCrossfadeReport: FIRDualBankCrossfadeLaboratoryReport?
    @State private var firLongRunIsRunning = false
    @State private var firLongRunSeconds = 5
    @ObservedObject private var firControlSession: FIRControlLaboratorySession
    @ObservedObject private var firBankSession: FIRBankLaboratorySession
    @State private var firBankInputTrimDB = -6.0
    @State private var firBankMaximumBoostDB = 6.0
    @State private var firSummedHeadroomReport: FIRSummedHeadroomReport?
    @State private var firSummedHeadroomPlan: FIRBankPlan?
    @State private var firSummedHeadroomIsRunning = false
    @State private var firSummedHeadroomError: String?
    @State private var firAssetValidations: [FIRCoefficientAssetValidation] = []
    @State private var firAssetValidationIsRunning = false
    @State private var firBankActivationReport: FIRBankActivationValidationReport?
    @State private var firBankActivationHistory: [FIRBankActivationValidationReport] = []
    @State private var firBankActivationValidationIsRunning = false
    @State private var firBankCostReport: FIRBankRealtimeCostReport?
    @State private var firBankCostHistory: [FIRBankRealtimeCostReport] = []
    @State private var firBankCostIsRunning = false
    @State private var firBankCostSeconds = 2
    @State private var firComplexMACABReport: FIRComplexMACABReport?
    @State private var firComplexMACABIsRunning = false
    @State private var firObservedCallbackFrames: Int?
    @State private var firShadowProbeBackend: FIRShadowProbeBackend = .scalar
    @State private var firShadowProbeSnapshot: FIRShadowIOProcProbeSnapshot?
    @State private var firShadowProbeIsRunning = false
    @State private var firShadowProbeMessage = L(
        "Router 運行後可手動啟動 bounded shadow probe。",
        "After the Router is running, you can manually start a bounded shadow probe."
    )
    @State private var firAdmissionEvidence: FIRAdmissionEvidence?
    @State private var firAdmissionEvidenceURL: URL?
    @State private var firPlaybackStagedID: UUID?
    @State private var firPlaybackDiagnostics: FIRPlaybackRuntimeDiagnostics?
    @State private var firPlaybackHotSwapDiagnostics = FIRPlaybackHotSwapRuntimeDiagnostics()
    @AppStorage("firPlaybackABMode") private var firPlaybackABModeRaw = FIRPlaybackABMode.dry.rawValue
    @AppStorage("firPlaybackBChoice") private var firPlaybackBChoiceRaw = FIRPlaybackABMode.dry.rawValue
    @State private var firPlaybackComparisonBankIsActive = false
    @State private var firPlaybackHotSwapMilliseconds = 250
    @State private var firPlaybackMessage = L(
        "先完成 PASS evidence；停止 Router 後才可 Stage。",
        "Complete PASS evidence first; stop the Router before staging."
    )
    @State private var firPlaybackSoakSeconds = 60
    @State private var firPlaybackCustomSoakSeconds = 300
    @State private var showFIRPlaybackSoakSettings = false
    @State private var showDRCAutomaticOptimization = false
    @State private var showDRCAdvancedControls = false
    @State private var firValidationFixtureMessage = L(
        "Correction = 0 時可建立 validation-only unity FIR。",
        "When Correction = 0, you can create a validation-only unity FIR."
    )
    @State private var showFIRBankCostDetails = false
    @State private var matrixMixBenchmarkReport: MatrixMixMicrobenchmarkReport?
    @State private var matrixMixBenchmarkIsRunning = false
    @State private var showMatrixMixBenchmarkDetails = false
    @State private var showFIRPlaybackAdvancedControls = false
    @State private var workspaceSection: WorkspaceSection = .singlePoint
    @State private var workflowScope: DRCWorkflowScope = .singlePoint
    @State private var singlePointStep = 1
    @State private var drcRegularizationEnabled = true
    @State private var drcLowStrength = 1.0
    @State private var drcLowMidStrength = 0.75
    @State private var drcMidStrength = 0.50
    @State private var drcHighStrength = 0.25
    @State private var drcSolverSpeakerID: PhysicalSpeakerID?
    @State private var singlePointPlaybackFilterID: FIRFilterID?
    @State private var useAllDesignedFIRPlaybackPlan = false
    @State private var drcSolverSessionID: MeasurementSessionID?
    @State private var drcSolverTapCount = 4_096
    @State private var drcSolverLowerFrequency = 20.0
    @State private var drcSolverUpperFrequency = 500.0
    @State private var drcSolverMaximumBoostDB = 0.0
    @AppStorage("drcAutoBoostCeilingDB") private var drcAutoBoostCeilingDB = 8.0
    @State private var drcSolverMaximumCutDB = 10.0
    @State private var drcSolverDeepNullDB = 8.0
    @State private var drcSolverBassLiftDB = 3.0
    @State private var drcSolverTrebleDB = -2.0
    @State private var drcSolverResult: MinimumPhaseDRCResult?
    @State private var drcSolverResultConfiguration: MinimumPhaseDRCConfiguration?
    @State private var drcSolverGainLedger: OutputGainLedger?
    @State private var drcSolverResultSessionID: MeasurementSessionID?
    @State private var drcAutoOptimizationResult: DRCAutoFIROptimizationResult?
    @State private var drcSolverError: String?
    @State private var drcSolverSaveMessage: String?
    @State private var drcSolverIsRunning = false
    @State private var drcVerificationDelaySeconds = 10
    @State private var batchFIRVerificationQueue: [FIRFilterID] = []
    @State private var batchFIRVerificationCompletedCount = 0
    @State private var batchFIRVerificationFailedCount = 0
    @State private var batchFIRVerificationTotalCount = 0
    @State private var batchFIRVerificationCurrentFilterID: FIRFilterID?
    @State private var batchFIRVerificationHandledFilterID: FIRFilterID?
    @State private var batchFIRVerificationFailures: [String] = []
    @State private var batchFIRVerificationMode = false
    @State private var selectedMultiPositionCampaignID: UUID?
    @AppStorage("multiPositionCaptureStartDelaySeconds")
    private var multiPositionCaptureStartDelaySeconds = 10
    @AppStorage("multiPositionCaptureSweepLevelDBFS")
    private var multiPositionCaptureSweepLevelDBFS = -30.0
    @State private var useSynchronousDRCPlaybackPlan = false
    @State private var selectedSynchronousDRCPlaybackPlan: FIRBankPlan?
    @State private var correctionOwnershipPreviewState: OutputCorrectionRuntimeState = .wet

    init(
        calibration: CalibrationWorkspaceStore,
        router: RouterStore,
        firPlaybackSoakMonitor: FIRPlaybackSoakMonitor,
        workspaceSession: DRCWorkspaceSession,
        isVisible: Bool = true
    ) {
        self.calibration = calibration
        self.router = router
        self.firPlaybackSoakMonitor = firPlaybackSoakMonitor
        self.workspaceSession = workspaceSession
        self.isVisible = isVisible
        _firControlSession = ObservedObject(wrappedValue: workspaceSession.firControlSession)
        _firBankSession = ObservedObject(wrappedValue: workspaceSession.firBankSession)
    }

    private enum WorkspaceSection: String, CaseIterable, Identifiable {
        case singlePoint
        case setup
        case measurements
        case firValidation

        var id: String { rawValue }

        var title: String {
            switch self {
            case .singlePoint: return L("單點 DRC", "Single-Point DRC")
            case .setup: return L("設定與設備", "Setup & Devices")
            case .measurements: return L("量測工具", "Measurement Tools")
            case .firValidation: return L("播放與 Soak", "Playback & Soak")
            }
        }

        var icon: String {
            switch self {
            case .singlePoint: return "scope"
            case .setup: return "speaker.wave.2"
            case .measurements: return "waveform.and.mic"
            case .firValidation: return "waveform.path.ecg.rectangle"
            }
        }

        static var visibleCases: [WorkspaceSection] {
            allCases
        }
    }

    private enum DRCWorkflowScope: String, CaseIterable, Identifiable {
        case singlePoint
        case laboratory

        var id: String { rawValue }

        var title: String {
            switch self {
            case .singlePoint: return L("單點 Campaign", "Single-Point Campaign")
            case .laboratory: return L("全部資料／工具", "All Data / Tools")
            }
        }

        static var visibleCases: [DRCWorkflowScope] {
            allCases
        }
    }

    private struct RepeatabilityGroupSummary: Identifiable {
        var id: ESSRepeatabilityGroupID
        var sessions: [MeasurementProvenance]
    }


    private var outputDevices: [AudioDeviceDescriptor] {
        router.catalog.devices.filter { $0.outputChannelCount > 0 }
    }

    private var assignableOutputDevices: [AudioDeviceDescriptor] {
        let selected = Set(router.configuration.selectedOutputDeviceUIDs)
        return outputDevices.filter { selected.contains($0.uid) }
    }

    private var visibleSpeakers: [PhysicalSpeaker] {
        guard !showUnassignedSpeakers else { return calibration.workspace.physicalSpeakers }
        return calibration.workspace.physicalSpeakers.filter {
            $0.endpointBinding != nil && ($0.role ?? .unassigned) != .unassigned
        }
    }

    private var repeatabilityGroups: [RepeatabilityGroupSummary] {
        let grouped = Dictionary(grouping: calibration.workspace.measurementSessions) {
            ESSRepeatabilityAnalyzer.groupID(for: $0)
        }
        return grouped.compactMap { key, sessions in
            guard let key, sessions.count >= 2 else { return nil }
            return .init(id: key, sessions: ESSRepeatabilityAnalyzer.latestPair(in: sessions))
        }
        .sorted { ($0.sessions.first?.createdAt ?? .distantPast) < ($1.sessions.first?.createdAt ?? .distantPast) }
    }

    private var rawESSExitGateReports: [RawESSExitGateReport] {
        calibration.rawESSExitGateReports
    }

    private var drcEligibleSessions: [MeasurementProvenance] {
        let eligibleIDs = Set(rawESSExitGateReports.filter(\.magnitudePassed).flatMap(\.sessionIDs))
        return calibration.workspace.measurementSessions.filter {
            eligibleIDs.contains($0.id)
                && $0.appliedFIRFilterID == nil
                && calibration.rawESSReanalysisReports[$0.id] != nil
                && sessionMatchesWorkflowScope($0)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    private var drcEligibleSpeakers: [PhysicalSpeaker] {
        let ids = Set(drcEligibleSessions.map(\.physicalSpeakerID))
        return calibration.workspace.physicalSpeakers.filter { ids.contains($0.id) }
            .sorted { ($0.endpointBinding?.channel ?? .max) < ($1.endpointBinding?.channel ?? .max) }
    }

    private var selectedSpeakerDRCSessions: [MeasurementProvenance] {
        guard let speakerID = drcSolverSpeakerID else { return [] }
        return drcEligibleSessions.filter { $0.physicalSpeakerID == speakerID }
    }

    private var selectedDRCSpeaker: PhysicalSpeaker? {
        guard let sessionID = drcSolverSessionID,
              let session = drcEligibleSessions.first(where: { $0.id == sessionID }) else {
            return nil
        }
        return calibration.workspace.physicalSpeakers.first {
            $0.id == session.physicalSpeakerID
        }
    }

    private var selectedDRCOutputIndex: Int? {
        guard let endpoint = selectedDRCSpeaker?.endpointBinding else { return nil }
        var offset = 0
        for uid in router.configuration.selectedOutputDeviceUIDs {
            guard let device = router.catalog.devices.first(where: { $0.uid == uid }) else {
                continue
            }
            if uid == endpoint.deviceUID,
               (1...device.outputChannelCount).contains(endpoint.channel) {
                return offset + endpoint.channel - 1
            }
            offset += device.outputChannelCount
        }
        return nil
    }

    private var currentDRCHeadroomBudget: DRCHeadroomBudget? {
        guard let output = selectedDRCOutputIndex,
              let speaker = selectedDRCSpeaker else { return nil }
        return drcHeadroomBudget(for: speaker, output: output)
    }

    private func drcHeadroomBudget(
        for speaker: PhysicalSpeaker,
        output: Int
    ) -> DRCHeadroomBudget? {
        return router.gainLedger(forOutput: output)?.designBudget(
            requestedMaximumBoostDB: drcAutoBoostCeilingDB)
    }


    private var currentDRCNullClassification: DRCNullClassificationReport? {
        guard let sessionID = drcSolverSessionID,
              let report = calibration.rawESSReanalysisReports[sessionID] else { return nil }
        let role = calibration.workspace.physicalSpeakers.first {
            $0.id == drcEligibleSessions.first(where: { $0.id == sessionID })?.physicalSpeakerID
        }?.role
        let configuration = currentMinimumPhaseConfiguration(
            sampleRate: report.captureSampleRate,
            role: role
        )
        return DRCNullClassifier.classify(
            response: report.repeatabilityFrequencyResponse,
            targetCurve: configuration.targetCurve,
            configuration: .init(
                minimumNullDepthDB: 3,
                deepNullDepthDB: drcSolverDeepNullDB,
                spatialVarianceLimitDB: 3,
                localWindowOctaves: 0.5
            )
        )
    }

    private var currentEqualLoudnessConfiguration: EqualLoudnessCompensationConfiguration {
        equalLoudnessConfiguration(for: nil)
    }

    private func equalLoudnessConfiguration(
        for role: CalibrationChannelRole?
    ) -> EqualLoudnessCompensationConfiguration {
        .init(
            enabled: !StaticDRCISOPolicy.archived && drcAutoEqualLoudnessEnabled && role?.isLowFrequency != true,
            referencePhon: loudnessReferencePhon,
            targetPhon: EqualLoudnessPreviewModel.targetPhon(
                referencePhon: loudnessReferencePhon,
                masterAttenuationDB: router.masterAttenuationDB
            ),
            maximumBassBoostDB: loudnessBassMaximumDB,
            maximumTrebleBoostDB: loudnessTrebleMaximumDB
        )
    }

    private var minimumPhaseFilters: [FIRFilterProvenance] {
        calibration.workspace.firFilters.filter {
            $0.trialRunID == nil && $0.solverVersion == MinimumPhaseFIRAdmission.solverVersion
                && $0.minimumPhaseDesign != nil
        }.sorted { $0.createdAt > $1.createdAt }
    }

    private var singlePointMinimumPhaseFilters: [FIRFilterProvenance] {
        minimumPhaseFilters.filter { !$0.isMultiPositionDesign }
    }

    private func latestEligibleSinglePointPlaybackFilter(
        validatedFilterIDs: Set<FIRFilterID>
    ) -> FIRFilterProvenance? {
        let eligibleSessionIDs = Set(
            rawESSExitGateReports.filter(\.magnitudePassed).flatMap(\.sessionIDs)
        )
        let selectedOutputUIDs = Set(router.configuration.selectedOutputDeviceUIDs)
        return minimumPhaseFilters.first { filter in
            !filter.isValidationFixture
                && !filter.isMultiPositionDesign
                && validatedFilterIDs.contains(filter.id)
                && eligibleSessionIDs.contains(filter.measurementSessionID)
                && abs(filter.sampleRate - router.configuration.sampleRate) < 0.5
                && selectedOutputUIDs.contains(filter.endpointBinding.deviceUID)
                && calibration.workspace.physicalSpeakers.contains { speaker in
                    speaker.id == filter.physicalSpeakerID
                        && speaker.endpointBinding == filter.endpointBinding
                        && (speaker.role ?? .unassigned) != .unassigned
                }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heading
                if workspaceSection == .singlePoint {
                    HStack(spacing: 8) {
                        Label(
                            L("日常工作流", "Daily Workflow", language: appLanguage),
                            systemImage: "list.number"
                        )
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L(
                            "1 Before 量測  ›  2 FIR 設計  ›  3 播放／Soak  ›  4 After 驗證",
                            "1 Before Measurement  ›  2 FIR Design  ›  3 Playback / Soak  ›  4 After Verification",
                            language: appLanguage
                        ))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
                } else {
                    workflowScopeControl
                    workspaceNavigation
                }
                workspaceContent
            }
            .padding(20)
            .frame(maxWidth: 1_360, alignment: .leading)
        }
        .onAppear {
            restoreWorkspaceState()
            if firAssetValidations.isEmpty { refreshFIRCoefficientAssets() }
            firPlaybackStagedID = router.controller.stagedFIRPlaybackDeployment?.id
            firPlaybackDiagnostics = router.controller.playbackFIRDiagnostics
            firPlaybackHotSwapDiagnostics = router.controller.playbackFIRHotSwapDiagnostics
            resumeBatchFIRVerificationIfNeeded()
        }
        .onDisappear {
            persistWorkspaceState()
        }
        .onChange(of: isVisible) { _, visible in
            if visible {
                restoreWorkspaceState()
                resumeBatchFIRVerificationIfNeeded()
            } else {
                persistWorkspaceState()
            }
        }
        .onChange(of: workspaceSession.profileGeneration) { _, _ in
            restoreWorkspaceState()
        }
        .onChange(of: workspaceSession.navigationGeneration) { _, _ in
            restoreWorkspaceState()
        }
        .task(id: "\(router.state.isRunning)-\(isVisible)") {
            guard isVisible else { return }
            while !Task.isCancelled {
                let diagnostics = router.controller.playbackFIRDiagnostics
                let hotSwap = router.controller.playbackFIRHotSwapDiagnostics
                firPlaybackDiagnostics = diagnostics
                firPlaybackHotSwapDiagnostics = hotSwap
                firPlaybackStagedID = router.controller.stagedFIRPlaybackDeployment?.id
                let observedFrames = observedFIRCallbackFrames()
                if observedFrames != firObservedCallbackFrames {
                    firObservedCallbackFrames = observedFrames
                    if let evidence = firAdmissionEvidence, evidence.admitted,
                       let observedFrames, observedFrames != evidence.callbackFrames {
                        firPlaybackMessage = L(
                            "實際回呼 \(observedFrames) frames，與驗證的 \(evidence.callbackFrames) frames 不相符。請重新量測播放效能。",
                            "Observed callback is \(observedFrames) frames, which does not match the verified \(evidence.callbackFrames) frames. Re-measure playback performance."
                        )
                    }
                }
                if diagnostics.installed,
                   hotSwap.state == .stable,
                   !firPlaybackComparisonBankIsActive,
                   diagnostics.targetWetMix < 0.5 {
                    firPlaybackABModeRaw = FIRPlaybackABMode.dry.rawValue
                    firPlaybackBChoiceRaw = FIRPlaybackABMode.dry.rawValue
                }
                // This is display-only polling. The parent also gates it by
                // top-level Calibration-tab visibility; one update per
                // second is enough for bank state and avoids repeatedly
                // diffing the large DRC workbench while it is idle.
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: calibration.firVerificationPhase) { _, phase in
            continueBatchFIRVerification(after: phase)
        }
        .sheet(isPresented: $showFIRBankCostDetails) {
            if let report = firBankCostReport {
                FIRBankRealtimeCostSheet(
                    report: report,
                    previousReport: firBankCostHistory.dropFirst().first,
                    abReport: firComplexMACABReport,
                    shadowSnapshot: firShadowProbeSnapshot,
                    admissionEvidence: firAdmissionEvidence
                )
            }
        }
        .sheet(isPresented: $showMatrixMixBenchmarkDetails) {
            if let report = matrixMixBenchmarkReport {
                MatrixMixMicrobenchmarkSheet(report: report)
            }
        }
    }

    private func restoreWorkspaceState() {
        workspaceSection = WorkspaceSection(rawValue: workspaceSession.workspaceSectionRaw)
            ?? .singlePoint
        workflowScope = DRCWorkflowScope(rawValue: workspaceSession.workflowScopeRaw)
            ?? .singlePoint
        // P4 merged the old playback step (3) and admission step (5).  Keep
        // a saved old workspace usable by mapping step 5 to the new playback
        // page instead of silently opening an invalid empty step.
        let savedStep = workspaceSession.singlePointStep == 5
            ? 3 : workspaceSession.singlePointStep
        singlePointStep = min(max(savedStep, 1), 4)
        drcRegularizationEnabled = workspaceSession.drcRegularizationEnabled
        drcLowStrength = workspaceSession.drcLowStrength
        drcLowMidStrength = workspaceSession.drcLowMidStrength
        drcMidStrength = workspaceSession.drcMidStrength
        drcHighStrength = workspaceSession.drcHighStrength
        drcSolverSpeakerID = workspaceSession.drcSolverSpeakerID
        singlePointPlaybackFilterID = workspaceSession.singlePointPlaybackFilterID
        useAllDesignedFIRPlaybackPlan = workspaceSession.useAllDesignedFIRPlaybackPlan
        drcSolverSessionID = workspaceSession.drcSolverSessionID
        drcSolverTapCount = workspaceSession.drcSolverTapCount
        drcSolverLowerFrequency = workspaceSession.drcSolverLowerFrequency
        drcSolverUpperFrequency = workspaceSession.drcSolverUpperFrequency
        drcSolverMaximumBoostDB = workspaceSession.drcSolverMaximumBoostDB
        drcSolverMaximumCutDB = workspaceSession.drcSolverMaximumCutDB
        drcSolverDeepNullDB = workspaceSession.drcSolverDeepNullDB
        drcSolverBassLiftDB = workspaceSession.drcSolverBassLiftDB
        drcSolverTrebleDB = workspaceSession.drcSolverTrebleDB
        drcSolverResult = workspaceSession.drcSolverResult
        drcSolverResultConfiguration = workspaceSession.drcSolverResultConfiguration
        drcSolverGainLedger = workspaceSession.drcSolverGainLedger
        drcSolverResultSessionID = workspaceSession.drcSolverResultSessionID
        drcAutoOptimizationResult = workspaceSession.drcAutoOptimizationResult
        drcSolverError = workspaceSession.drcSolverError
        drcSolverSaveMessage = workspaceSession.drcSolverSaveMessage
        drcVerificationDelaySeconds = workspaceSession.drcVerificationDelaySeconds
        batchFIRVerificationQueue = workspaceSession.batchFIRVerificationQueue
        batchFIRVerificationCompletedCount = workspaceSession.batchFIRVerificationCompletedCount
        batchFIRVerificationFailedCount = workspaceSession.batchFIRVerificationFailedCount
        batchFIRVerificationTotalCount = workspaceSession.batchFIRVerificationTotalCount
        batchFIRVerificationCurrentFilterID = workspaceSession.batchFIRVerificationCurrentFilterID
        batchFIRVerificationHandledFilterID = workspaceSession.batchFIRVerificationHandledFilterID
        batchFIRVerificationFailures = workspaceSession.batchFIRVerificationFailures
        batchFIRVerificationMode = workspaceSession.batchFIRVerificationMode
        selectedMultiPositionCampaignID = workspaceSession.selectedMultiPositionCampaignID
        useSynchronousDRCPlaybackPlan = workspaceSession.useSynchronousDRCPlaybackPlan
        selectedSynchronousDRCPlaybackPlan = workspaceSession.selectedSynchronousDRCPlaybackPlan
        correctionOwnershipPreviewState = workspaceSession.correctionOwnershipPreviewState
        firBankInputTrimDB = workspaceSession.firBankInputTrimDB
        firBankMaximumBoostDB = workspaceSession.firBankMaximumBoostDB
        firPlaybackHotSwapMilliseconds = workspaceSession.firPlaybackHotSwapMilliseconds
        firPlaybackSoakSeconds = workspaceSession.firPlaybackSoakSeconds
        firPlaybackCustomSoakSeconds = workspaceSession.firPlaybackCustomSoakSeconds
        firPlaybackMessage = workspaceSession.firPlaybackMessage
        // A detached design task is not restarted merely because the page was
        // reopened; the visible runtime state must be conservative.
        drcSolverIsRunning = false
    }

    private func persistWorkspaceState() {
        workspaceSession.workspaceSectionRaw = workspaceSection.rawValue
        workspaceSession.workflowScopeRaw = workflowScope.rawValue
        workspaceSession.singlePointStep = min(max(singlePointStep, 1), 4)
        workspaceSession.drcRegularizationEnabled = drcRegularizationEnabled
        workspaceSession.drcLowStrength = drcLowStrength
        workspaceSession.drcLowMidStrength = drcLowMidStrength
        workspaceSession.drcMidStrength = drcMidStrength
        workspaceSession.drcHighStrength = drcHighStrength
        workspaceSession.drcSolverSpeakerID = drcSolverSpeakerID
        workspaceSession.singlePointPlaybackFilterID = singlePointPlaybackFilterID
        workspaceSession.useAllDesignedFIRPlaybackPlan = useAllDesignedFIRPlaybackPlan
        workspaceSession.drcSolverSessionID = drcSolverSessionID
        workspaceSession.drcSolverTapCount = drcSolverTapCount
        workspaceSession.drcSolverLowerFrequency = drcSolverLowerFrequency
        workspaceSession.drcSolverUpperFrequency = drcSolverUpperFrequency
        workspaceSession.drcSolverMaximumBoostDB = drcSolverMaximumBoostDB
        workspaceSession.drcSolverMaximumCutDB = drcSolverMaximumCutDB
        workspaceSession.drcSolverDeepNullDB = drcSolverDeepNullDB
        workspaceSession.drcSolverBassLiftDB = drcSolverBassLiftDB
        workspaceSession.drcSolverTrebleDB = drcSolverTrebleDB
        workspaceSession.drcSolverResult = drcSolverResult
        workspaceSession.drcSolverResultConfiguration = drcSolverResultConfiguration
        workspaceSession.drcSolverGainLedger = drcSolverGainLedger
        workspaceSession.drcSolverResultSessionID = drcSolverResultSessionID
        workspaceSession.drcAutoOptimizationResult = drcAutoOptimizationResult
        workspaceSession.drcSolverError = drcSolverError
        workspaceSession.drcSolverSaveMessage = drcSolverSaveMessage
        workspaceSession.drcVerificationDelaySeconds = drcVerificationDelaySeconds
        workspaceSession.batchFIRVerificationQueue = batchFIRVerificationQueue
        workspaceSession.batchFIRVerificationCompletedCount = batchFIRVerificationCompletedCount
        workspaceSession.batchFIRVerificationFailedCount = batchFIRVerificationFailedCount
        workspaceSession.batchFIRVerificationTotalCount = batchFIRVerificationTotalCount
        workspaceSession.batchFIRVerificationCurrentFilterID = batchFIRVerificationCurrentFilterID
        workspaceSession.batchFIRVerificationHandledFilterID = batchFIRVerificationHandledFilterID
        workspaceSession.batchFIRVerificationFailures = batchFIRVerificationFailures
        workspaceSession.batchFIRVerificationMode = batchFIRVerificationMode
        workspaceSession.selectedMultiPositionCampaignID = selectedMultiPositionCampaignID
        workspaceSession.useSynchronousDRCPlaybackPlan = useSynchronousDRCPlaybackPlan
        workspaceSession.selectedSynchronousDRCPlaybackPlan = selectedSynchronousDRCPlaybackPlan
        workspaceSession.correctionOwnershipPreviewState = correctionOwnershipPreviewState
        workspaceSession.firBankInputTrimDB = firBankInputTrimDB
        workspaceSession.firBankMaximumBoostDB = firBankMaximumBoostDB
        workspaceSession.firPlaybackHotSwapMilliseconds = firPlaybackHotSwapMilliseconds
        workspaceSession.firPlaybackSoakSeconds = firPlaybackSoakSeconds
        workspaceSession.firPlaybackCustomSoakSeconds = firPlaybackCustomSoakSeconds
        workspaceSession.firPlaybackMessage = firPlaybackMessage
    }

    private var workflowScopeControl: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("資料範圍", "Data Scope"))
                    .font(.interfaceCallout.weight(.semibold))
                Text(workflowScopeDescription)
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
            Picker(L("資料範圍", "Data Scope"), selection: $workflowScope) {
                ForEach(DRCWorkflowScope.visibleCases) { scope in
                    Text(scope.title).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 560)
            .onChange(of: workflowScope) { _, newScope in
                if newScope == .singlePoint {
                    workspaceSection = .singlePoint
                } else if workspaceSection == .singlePoint {
                    workspaceSection = .measurements
                }
                persistWorkspaceState()
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
    }

    private var workflowScopeDescription: String {
        switch workflowScope {
        case .singlePoint:
            return L(
                "只使用目前單點 Campaign 的 MLP 與合格 session。",
                "Use only the MLP and qualified sessions from the current single-point Campaign."
            )
        case .laboratory:
            return L(
                "開發工具可查看目前 Profile 的全部資料；不代表可部署。",
                "Developer tools can inspect all data in the current Profile; this does not imply deployment readiness."
            )
        }
    }

    private func openSinglePointWorkflow() {
        workspaceSession.openSinglePointWorkflow()
        workflowScope = .singlePoint
        workspaceSection = .singlePoint
        persistWorkspaceState()
    }

    private var heading: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text(workspaceSection == .singlePoint ? L("單點 DRC", "Single-Point DRC") : L("DRC 工具", "DRC Tools"))
                    .font(.interfaceTitle2.weight(.semibold))
                Text(
                    workspaceSection == .singlePoint
                        ? L("固定同一個 MLP，依序完成 Before、FIR 設計、播放／Soak 與 After。", "Keep the mic fixed at the same MLP and complete Before, FIR Design, Playback / Soak, and After in order.")
                        : L("設定、量測、FIR 播放驗證與開發工具集中於此；切換工具不會自動發聲。", "Setup, measurement, FIR playback verification, and developer tools are gathered here; switching tools never emits audio automatically.")
                )
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if workspaceSection == .singlePoint {
                Button {
                    workspaceSection = .firValidation
                } label: {
                    Label(L("更多 DRC 工具", "More DRC Tools"), systemImage: "wrench.and.screwdriver")
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    openSinglePointWorkflow()
                } label: {
                    Label(L("返回單點 DRC", "Back to Single-Point DRC"), systemImage: "scope")
                }
                .buttonStyle(.bordered)
            }
            if workspaceSection != .firValidation && workspaceSection != .singlePoint {
                Button {
                    workspaceSection = .firValidation
                } label: {
                    Label(L("前往 FIR Playback", "Go to FIR Playback"), systemImage: "play.circle")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var workspaceNavigation: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(WorkspaceSection.visibleCases) { item in
                    Button {
                        workspaceSection = item
                    } label: {
                        Label(item.title, systemImage: item.icon)
                            .font(.interfaceCallout.weight(workspaceSection == item ? .semibold : .regular))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(
                                workspaceSection == item
                                    ? Color.accentColor : Color.primary.opacity(0.055),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                            .foregroundStyle(workspaceSection == item ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(7)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var workspaceContent: some View {
        switch workspaceSection {
        case .singlePoint:
            singlePointWorkflow
        case .setup:
            workspaceStepHeading(
                L("先建立穩定的實體輸出身分", "Establish Stable Physical Output Identities First"),
                detail: L("確認每顆實體喇叭的角色、Core Audio 裝置／聲道與量測位置；這些身分會綁定後續 raw measurement 和 FIR。", "Confirm each physical speaker's role, Core Audio device/channel, and measurement positions; these identities bind subsequent raw measurements and FIR filters."),
                next: .measurements
            )
            identitySummary
            speakers
            positions
        case .measurements:
            workspaceStepHeading(
                L("確認量測資料可追溯", "Verify Measurement Traceability"),
                detail: L("成功的 ESS session 應包含 excitation、未正規化 microphone capture 與 raw impulse，並綁定位置、麥克風方向及校正檔。", "A valid ESS session must include excitation, unnormalized microphone capture, and raw impulse, bound to position, microphone orientation, and calibration file."),
                next: .firValidation
            )
            provenance
            minimumPhaseSolverLab
            beforeAfterVerificationLab
        case .firValidation:
            workspaceStepHeading(
                L("FIR 驗證、接入播放與 Soak 集中在同一頁", "FIR Validation, Playback Integration & Soak on One Page"),
                detail: L("先檢查 FIR assets 與數值，再 Stage／Routing／Soak；下方保留成本 benchmark，不必在兩頁之間反覆切換。", "Verify FIR assets and numerical accuracy first, then Stage, Route, and Soak; cost benchmarks remain below so you do not have to switch pages."),
                next: firValidationNextSection
            )
            synchronousDRCBankAdmissionLab
            outputCorrectionOwnershipContractLab
            dualBankCrossfadeLaboratory
            firPlaybackBoundary(
                plan: selectedPlaybackFIRBankPlan,
                planReady: selectedPlaybackFIRBankPlanReady
            )
            firBankLaboratory(
                plan: selectedPlaybackFIRBankPlan,
                planReady: selectedPlaybackFIRBankPlanReady,
                isSynchronousPlan: useSynchronousDRCPlaybackPlan
            )
            synchronousDRCExitEvidenceLab
            firLaboratory
            matrixMixPerformanceLab
        }
    }

    private var firValidationNextSection: WorkspaceSection? {
        nil
    }

    private func workspaceStepHeading(
        _ title: String,
        detail: String,
        next: WorkspaceSection?
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.interfaceHeadline)
                Text(detail).font(.interfaceCaption).foregroundStyle(.secondary)
            }
            Spacer()
            if let next {
                Button {
                    workspaceSection = next
                } label: {
                    Label(L("下一步：\(next.title)", "Next: \(next.title)"), systemImage: "chevron.right")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
    }

    private var matrixMixPerformanceLab: some View {
        GroupBox("Matrix Microbenchmark · backend crossover") {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("比較 C dense、預壓縮 C sparse、vDSP_mmul 與 BLAS sgemm", "Compare C dense, pre-compressed C sparse, vDSP_mmul, and BLAS sgemm"))
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L("使用目前聲道數、Buffer 與 routing，另測 5%／25%／100% 密度；只在背景執行，不改播放 backend。", "Uses current channel counts, buffer size, and routing, plus 5% / 25% / 100% densities; runs in the background without changing the playback backend."))
                            .font(.interfaceCaption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        runMatrixMixMicrobenchmark()
                    } label: {
                        Label(
                            matrixMixBenchmarkIsRunning ? L("量測中…", "Measuring…") : L("執行 Matrix A/B", "Run Matrix A/B"),
                            systemImage: "square.grid.3x3.middle.filled"
                        )
                    }
                    .disabled(
                        matrixMixBenchmarkIsRunning
                            || router.inputChannelCount <= 0
                            || router.outputChannelCount <= 0
                    )
                    Button(L("詳細圖表", "Detailed Charts")) { showMatrixMixBenchmarkDetails = true }
                        .disabled(matrixMixBenchmarkReport == nil)
                }
                if matrixMixBenchmarkIsRunning {
                    ProgressView()
                }
                if let report = matrixMixBenchmarkReport,
                   let actual = report.scenarios.first(where: { $0.id == "actual" }) {
                    HStack(spacing: 12) {
                        Text("\(report.inputChannelCount) IN × \(report.outputChannelCount) OUT")
                        Text(String(format: "actual %.1f%% active", actual.densityPercent))
                        Text("P99 winner \(actual.fastestP99Backend?.title ?? "REJECT")")
                        Spacer()
                    }
                    .font(.interfaceCaption.monospacedDigit())
                    Text(report.recommendation)
                        .font(.interfaceCaption2.weight(.semibold))
                        .foregroundStyle(actual.numericalTolerancePassed ? .cyan : .red)
                }
            }
            .padding(8)
        }
    }


    private var identitySummary: some View {
        HStack(spacing: 12) {
            metric("Schema", "v\(calibration.workspace.schemaVersion)", icon: "cylinder.split.1x2")
            metric("Physical Speakers", "\(calibration.workspace.physicalSpeakers.count)", icon: "hifispeaker.2")
            metric("Positions", "\(calibration.workspace.measurementPositions.count)", icon: "person.crop.circle")
            metric("Measurements", "\(calibration.workspace.measurementSessions.count)", icon: "waveform")
            metric("FIR Assets", "\(calibration.workspace.firFilters.count)", icon: "waveform.path.ecg")
        }
    }

    private var firLaboratory: some View {
        GroupBox(L("FIR Reference Laboratory · 不接播放鏈", "FIR Reference Laboratory · Isolated from Playback")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Scalar reference convolver")
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L("作為未來 partitioned realtime FIR 的數值 oracle；process 無 allocation／lock，但此 O(N×taps) 版本不會用於正式播放。", "Serves as the numerical oracle for partitioned realtime FIR; allocation- and lock-free during processing, though this O(N×taps) implementation is never used for live playback."))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { firLaboratoryReport = FIRLaboratory.run() } label: {
                        Label(L("執行 Delta／Known-delay", "Run Delta / Known-Delay"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
                if let report = firLaboratoryReport {
                    HStack(spacing: 12) {
                        labResult("Delta residual", value: String(format: "%.2e RMS", report.deltaResidualRMS), passed: report.deltaPassed)
                        labResult(
                            "Known delay",
                            value: L(
                                "預期 \(report.knownDelaySamples) · 實際 \(report.detectedDelaySamples ?? -1) samples",
                                "Expected \(report.knownDelaySamples) · Actual \(report.detectedDelaySamples ?? -1) samples"
                            ),
                            passed: report.delayPassed
                        )
                        labResult(
                            "Callback boundaries",
                            value: report.callbackFramePattern.map(String.init).joined(separator: " / "),
                            passed: report.allPassed
                        )
                        labResult(
                            "Partitioned vs reference",
                            value: String(
                                format: "%.2e RMS · %d samples · %llu blocks",
                                report.partitionedResidualRMS,
                                report.partitionedLatencySamples,
                                report.partitionedBlockCount
                            ),
                            passed: report.partitionedPassed
                        )
                    }
                    FIRImpulseGraph(samples: report.impulseOutput)
                        .frame(height: 110)
                } else {
                    Text(L("按下執行後，這裡會顯示 delta null residual、已知延遲偵測與任意 callback frame pattern。", "Press Run to view delta null residual, known-delay detection, and arbitrary callback frame patterns."))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                Divider().padding(.vertical, 3)
                firBenchmark
                Divider().padding(.vertical, 3)
                firLifecycleAndReliability
            }
            .padding(8)
        }
    }

    private var dualBankCrossfadeLaboratory: some View {
        GroupBox(L("0.12.12 Dual-bank Crossfade · 不接播放鏈", "0.12.12 Dual-Bank Crossfade · Isolated from Playback")) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("A／B bank sample-accurate transaction oracle")
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L("先驗證共同 latency、互補線性 ramp、不同 callback 切割、途中取消、rollback、非有限值 fail-closed 與峰值界線。此處只處理兩個已渲染 bank 的輸出，不會 Stage、Restart 或改變聲音。", "Verifies common latency, complementary linear ramp, varied callback segmentation, mid-flight cancellation, rollback, non-finite fail-closed behavior, and peak bounds. Processes two pre-rendered bank outputs only—never stages, restarts, or alters audio."))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        dualBankCrossfadeReport = FIRDualBankCrossfadeLaboratory.run()
                    } label: {
                        Label(L("執行 0.12.12 驗證", "Run 0.12.12 Verification"), systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.borderedProminent)
                }
                if let report = dualBankCrossfadeReport {
                    HStack(spacing: 10) {
                        labResult(
                            "Identical A/B null",
                            value: String(format: "max %.2e", report.identicalBankMaximumResidual),
                            passed: report.identicalBankMaximumResidual <= 0.000_001
                        )
                        labResult(
                            "Callback segmentation",
                            value: String(format: "max %.2e", report.segmentationMaximumResidual),
                            passed: report.segmentationMaximumResidual <= 0.000_001
                        )
                        labResult(
                            "Convex peak bound",
                            value: String(format: "%.3f ≤ %.3f", report.differentBankPeak, report.differentBankPeakBound),
                            passed: report.differentBankPeak <= report.differentBankPeakBound + 0.000_002
                        )
                    }
                    HStack(spacing: 10) {
                        labResult(L("途中取消", "Mid-Flight Cancel"), value: L("返回 Bank A", "Returned to Bank A"), passed: report.cancelReturnedToA)
                        labResult("Rollback", value: "Bank B → A", passed: report.rollbackReturnedToA)
                        labResult("Non-finite", value: L("回 last stable", "Reverted to Last Stable"), passed: report.nonFiniteFailedClosed)
                        labResult("Latency mismatch", value: L("拒絕 transaction", "Transaction Rejected"), passed: report.incompatibleLatencyRejected)
                    }
                    FIRCrossfadeGraph(
                        output: report.transitionOutput,
                        bankBMix: report.transitionBankBMix
                    )
                    .frame(height: 130)
                    Label(
                        report.allPassed
                            ? L("Deterministic gates PASS；這還不是實際播放 click-free 證據。", "Deterministic gates PASS; this is not yet live click-free playback evidence.")
                            : L("至少一項 deterministic gate FAIL；禁止進入 live hot-swap。", "At least one deterministic gate FAILED; live hot-swap is blocked."),
                        systemImage: report.allPassed
                            ? "checkmark.seal.fill" : "xmark.octagon.fill"
                    )
                    .font(.interfaceCaption.weight(.semibold))
                    .foregroundStyle(report.allPassed ? .green : .red)
                } else {
                    Text(L("藍線顯示不同 Bank 的輸出過渡，橙線顯示 Bank B mix 0→100%；每個點都使用相同的逐 sample 狀態機。", "Blue shows the output transition across banks, and orange shows Bank B mix from 0→100%; every point uses the same per-sample state machine."))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
        }
    }

    private var firBenchmark: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("48／96 kHz 持續效能與控制契約", "48 / 96 kHz Sustained Performance & Control Contract"))
                        .font(.interfaceCallout.weight(.semibold))
                    Text(L("32,768 taps、256-sample partition；在背景執行單輸出壓力測試，不接 Matrix，也不變更聲音裝置。", "32,768 taps, 256-sample partition; runs a single-output stress test in the background without connecting to the Matrix or changing audio devices."))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker(L("模擬長度", "Simulated Duration"), selection: $firBenchmarkSeconds) {
                    ForEach([1, 5, 10], id: \.self) { Text(L("\($0) 秒", "\($0) s")).tag($0) }
                }
                .frame(width: 145)
                Button {
                    runFIRBenchmark()
                } label: {
                    Label(firBenchmarkIsRunning ? L("測試中", "Testing") : L("執行效能測試", "Run Performance Test"), systemImage: "gauge.with.dots.needle.67percent")
                }
                .buttonStyle(.borderedProminent)
                .disabled(firBenchmarkIsRunning)
            }

            if firBenchmarkIsRunning {
                ProgressView()
                Text(L("正在背景模擬 callback；UI 仍可操作。濾波器載入控制目前鎖定為 Running。", "Simulating callbacks in the background; UI remains responsive. Filter load controls are locked while Running."))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            } else if let report = firBenchmarkReport {
                HStack(spacing: 10) {
                    labResult(
                        "Stopped-only filter loading",
                        value: report.controlContractPassed ? L("Running 時載入已拒絕", "Load rejected while Running") : L("控制契約失敗", "Control contract failed"),
                        passed: report.controlContractPassed
                    )
                    labResult(
                        "Engine configuration",
                        value: "\(report.tapCount) taps · P\(report.partitionSize) · latency \(report.latencySamples) samples",
                        passed: true
                    )
                }
                VStack(spacing: 7) {
                    ForEach(report.results) { result in
                        firBenchmarkRow(result)
                    }
                }
                Text(L("Deadline miss 是一般背景執行緒依 callback 音訊時間計算的模擬值，不等於 Core Audio 裝置 underrun；正式整合仍須在真實 IOProc 再量一次。Peak 會包含執行緒被 macOS 暫停的排程尖峰。", "Deadline misses are simulated on a normal background thread against callback audio duration and do not equal Core Audio device underruns; final integration must still be measured in a real IOProc. Peak includes macOS thread-scheduling preemptions."))
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                Text(L("效能測試在每個情境結束後會自動 Stop；下方控制沙盒可手動演練停止後重新載入。", "The benchmark stops automatically after each scenario; use the control sandbox below to rehearse stopped-only reloads manually."))
                    .font(.interfaceCaption2.weight(.semibold))
                    .foregroundStyle(.cyan)
            } else {
                Text(L("測試 48/96 kHz × 64/256 frames，顯示平均／尖峰 deadline 使用率、模擬 miss 與 realtime 倍速。", "Tests 48/96 kHz × 64/256 frames, reporting average/peak deadline utilization, simulated misses, and realtime speedup."))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func runFIRBenchmark() {
        let seconds = Double(firBenchmarkSeconds)
        firBenchmarkIsRunning = true
        firBenchmarkReport = nil
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                FIRPerformanceBenchmark.run(simulatedDurationSeconds: seconds)
            }.value
            firBenchmarkReport = report
            firBenchmarkIsRunning = false
        }
    }

    private func runMatrixMixMicrobenchmark() {
        guard !matrixMixBenchmarkIsRunning else { return }
        let sampleRate = router.configuration.sampleRate
        let callbackFrames = router.configuration.bufferFrameSize
        let inputCount = router.inputChannelCount
        let outputCount = router.outputChannelCount
        let gains = router.configuration.matrixGains
        guard inputCount > 0,
              outputCount > 0,
              gains.count == inputCount * outputCount else { return }
        matrixMixBenchmarkIsRunning = true
        matrixMixBenchmarkReport = nil
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                MatrixMixMicrobenchmark.run(
                    sampleRate: sampleRate,
                    callbackFrames: callbackFrames,
                    inputChannelCount: inputCount,
                    outputChannelCount: outputCount,
                    actualGains: gains
                )
            }.value
            matrixMixBenchmarkReport = report
            matrixMixBenchmarkIsRunning = false
            if report != nil { showMatrixMixBenchmarkDetails = true }
        }
    }

    private func firBenchmarkRow(_ result: FIRBenchmarkResult) -> some View {
        let passed = result.metEverySimulatedDeadline
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Int(result.sampleRate / 1_000)) kHz · \(result.callbackFrames) frames")
                    .font(.interfaceCaption.weight(.bold).monospacedDigit())
                Text("\(result.callbackCount) callbacks · \(result.processedPartitionCount) partitions")
                    .font(.interfaceCaption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(width: 185, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: min(result.peakDeadlineUtilizationPercent, 100), total: 100)
                    .tint(passed ? .green : .orange)
                Text(String(
                    format: L("平均 %.1f%% · peak %.1f%%", "Avg %.1f%% · peak %.1f%%"),
                    result.averageDeadlineUtilizationPercent,
                    result.peakDeadlineUtilizationPercent
                ))
                .font(.interfaceCaption2.monospacedDigit())
            }
            Text("\(result.simulatedDeadlineMissCount) misses")
                .font(.interfaceCaption.monospacedDigit().weight(.semibold))
                .foregroundStyle(passed ? .green : .orange)
                .frame(width: 82, alignment: .trailing)
            Text(String(format: "%.1f× RT", result.realtimeFactor))
                .font(.interfaceCaption.monospacedDigit())
                .frame(width: 68, alignment: .trailing)
        }
        .padding(8)
        .background((passed ? Color.green : Color.orange).opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
    }

    private var firLifecycleAndReliability: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("FIR 載入／停止控制沙盒", "FIR Load / Stop Control Sandbox"))
                        .font(.interfaceCallout.weight(.semibold))
                    Text(L("這裡可以實際操作停止後重新載入；沙盒不連接 Matrix 或硬體。", "Practice stopped-only reloads here; this sandbox does not connect to the Matrix or hardware."))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(firControlSession.state.label)
                    .font(.interfaceCaption.monospaced().weight(.bold))
                    .foregroundStyle(firControlSession.state == .running ? .orange : .cyan)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        (firControlSession.state == .running ? Color.orange : Color.cyan).opacity(0.10),
                        in: Capsule()
                    )
            }
            HStack(spacing: 8) {
                Button(firControlSession.loadGeneration == 0 ? L("1. 載入濾波器", "1. Load Filter") : L("3. 重新載入", "3. Reload")) {
                    firControlSession.loadOrReload()
                }
                .disabled(
                    firControlSession.state == .running
                        || firControlSession.state == .unavailable
                )
                Button(L("2. 開始", "2. Start")) { firControlSession.start() }
                    .disabled(firControlSession.state != .stoppedLoaded)
                Button(L("停止", "Stop")) { firControlSession.stop() }
                    .disabled(firControlSession.state != .running)
                Spacer()
                Text("load #\(firControlSession.loadGeneration) · blocks \(firControlSession.processedBlockCount)")
                    .font(.interfaceCaption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(firControlSession.lastMessage)
                .font(.interfaceCaption)
                .foregroundStyle(firControlSession.state == .running ? .orange : .secondary)

            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("長時間 callback 邊界／null 驗證", "Long-Run Callback Boundary / Null Verification"))
                        .font(.interfaceCallout.weight(.semibold))
                    Text(L("同一串 96 kHz 音訊分別用固定 256 frames 與不規則 callback 切割，逐 sample 比較是否出現缺口、重複或非有限值。", "Splits the same 96 kHz stream into fixed 256-frame and irregular callbacks, comparing sample-by-sample for gaps, duplicates, or non-finite values."))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker(L("模擬長度", "Simulated Duration"), selection: $firLongRunSeconds) {
                    ForEach([1, 5, 10], id: \.self) { Text(L("\($0) 秒", "\($0) s")).tag($0) }
                }
                .frame(width: 145)
                Button {
                    runFIRLongRunValidation()
                } label: {
                    Label(firLongRunIsRunning ? L("驗證中", "Verifying") : L("執行長時間驗證", "Run Long-Run Validation"), systemImage: "waveform.badge.magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(firLongRunIsRunning)
            }
            if firLongRunIsRunning {
                ProgressView()
                Text(L("正在背景比較固定與不規則 callback 輸出。", "Comparing fixed and irregular callback outputs in the background."))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            } else if let report = firLongRunReport {
                HStack(spacing: 10) {
                    labResult(
                        "Callback-boundary null",
                        value: String(format: "%.2e RMS · max %.2e", report.residualRMS, report.maximumResidual),
                        passed: report.passed
                    )
                    labResult(
                        "Continuity",
                        value: "\(report.discontinuityCount) discontinuities · \(report.nonFiniteSampleCount) non-finite",
                        passed: report.discontinuityCount == 0 && report.nonFiniteSampleCount == 0
                    )
                    labResult(
                        "Partition accounting",
                        value: "fixed \(report.fixedBlockCount) · irregular \(report.irregularBlockCount)",
                        passed: report.fixedBlockCount == report.irregularBlockCount
                    )
                }
                Text(String(
                    format: L("不規則 pattern：%@ frames", "Irregular pattern: %@ frames"),
                    report.irregularCallbackPattern.map(String.init).joined(separator: " / ")
                ))
                    .font(.interfaceCaption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func runFIRLongRunValidation() {
        let seconds = Double(firLongRunSeconds)
        firLongRunIsRunning = true
        firLongRunReport = nil
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                FIRLongRunValidation.run(simulatedDurationSeconds: seconds)
            }.value
            firLongRunReport = report
            firLongRunIsRunning = false
        }
    }

    private var currentFIRBankPlan: FIRBankPlan {
        let plan = FIRBankPlanner.makePlan(
            speakers: calibration.workspace.physicalSpeakers,
            filters: calibration.workspace.firFilters.filter {
                singlePointPlaybackFilterID == nil || $0.id == singlePointPlaybackFilterID
            },
            availableCoefficientAssetIDs: Set(
                firAssetValidations.compactMap { $0.validatedAsset?.calibrationAssetID }
            ),
            allowedOutputDeviceUIDs: Set(router.configuration.selectedOutputDeviceUIDs),
            sampleRate: router.configuration.sampleRate,
            headroomPolicy: .init(
                inputTrimDB: firBankInputTrimDB,
                maximumDesignedBoostDB: firBankMaximumBoostDB
            ),
            maximumTapCount: FIRDesignTapLimits.maximumTapCount,
            rightSizeAllocation: true
        )
        if let id = singlePointPlaybackFilterID {
            // Explicit selection survives tab switches. No other saved filter
            // may silently join the first-speaker verification bank.
            let filter = calibration.workspace.firFilters.first { $0.id == id }
            return SingleSpeakerDRCPlaybackPlanner.makePlan(base: plan, filter: filter,
                assetValidated: validatedFIRAssetsByFilterID[id] != nil,
                sourceEligible: rawESSExitGateReports.contains {
                    $0.magnitudePassed && $0.sessionIDs.contains(where: { $0 == filter?.measurementSessionID })
                })
        }
        return plan
    }

    private var currentSynchronousDRCBankAdmissionPlan: SynchronousDRCBankAdmissionPlan {
        var evidence: [FIRFilterID: SingleSpeakerDRCExitGateReport] = [:]
        for filter in singlePointMinimumPhaseFilters {
            if let report = singleSpeakerDRCExitGateReport(filter) {
                evidence[filter.id] = report
            }
        }
        return SynchronousDRCBankAdmissionPlanner.makePlan(
            speakers: calibration.workspace.physicalSpeakers,
            filters: calibration.workspace.firFilters,
            exitEvidenceByFilterID: evidence,
            availableCoefficientAssetIDs: Set(
                firAssetValidations.compactMap { $0.validatedAsset?.calibrationAssetID }
            ),
            allowedOutputDeviceUIDs: Set(router.configuration.selectedOutputDeviceUIDs),
            sampleRate: router.configuration.sampleRate,
            bufferFrames: router.configuration.bufferFrameSize,
            perLaneCompensationSupported: true
        )
    }

    private var currentSynchronousPlaybackFIRBankPlan: FIRBankPlan? {
        try? SynchronousDRCBankDeploymentPlanBuilder.makeFIRBankPlan(
            from: currentSynchronousDRCBankAdmissionPlan
        )
    }

    private var currentOutputCorrectionOwnershipPlans: [OutputCorrectionOwnershipPlan] {
        let admission = currentSynchronousDRCBankAdmissionPlan
        let selectedDevices = Set(router.configuration.selectedOutputDeviceUIDs)
        return calibration.workspace.physicalSpeakers
            .filter { speaker in
                guard let endpoint = speaker.endpointBinding,
                      (speaker.role ?? .unassigned) != .unassigned else { return false }
                return selectedDevices.contains(endpoint.deviceUID)
            }
            .map { speaker in
                let lane = admission.lanes.first { $0.speakerID == speaker.id }
                let channel = calibration.activeProfile.channels.first { channel in
                    channel.physicalSpeakerID == speaker.id
                        || (channel.endpoint.deviceUID == speaker.endpointBinding?.deviceUID
                            && channel.endpoint.channel == speaker.endpointBinding?.channel
                            && abs(channel.endpoint.sampleRate
                                - router.configuration.sampleRate) < 0.5)
                }
                return OutputCorrectionOwnershipContract.makePlan(.init(
                    speakerID: speaker.id,
                    speakerName: speaker.name,
                    runtimeState: correctionOwnershipPreviewState,
                    hasMinimumPhaseFIR: lane != nil,
                    firRequiredInputTrimDB: lane?.requiredInputTrimDB ?? 0,
                    legacyDelayMilliseconds: channel?.delayMilliseconds ?? 0,
                    legacyInvertPolarity: channel?.invertPolarity ?? false,
                    legacyAllPassEnabled: channel?.phaseAlignmentEnabled == true,
                    requestedLevelTrimDB: channel?.levelTrimDB ?? 0,
                    liveLevelTrimEnabled:
                        calibration.activeProfile.playbackDSPEnabled == true,
                    legacyRealtimePEQEnabled: false,
                    firClaimsTiming: false,
                    firIncludesLevelMatching: false
                ))
            }
    }

    private var selectedPlaybackFIRBankPlan: FIRBankPlan {
        if useSynchronousDRCPlaybackPlan,
           let plan = selectedSynchronousDRCPlaybackPlan {
            return plan
        }
        let plan = currentFIRBankPlan
        guard !plan.lanes.contains(where: \.isValidationFixture),
              let recommendation = FIRCommonPreTrimPlanner.recommend(
                plan: plan,
                validatedAssets: validatedFIRAssetsByFilterID,
                safetyMarginDB: 1
              ) else { return plan }
        return FIRCommonPreTrimPlanner.applying(recommendation, to: plan)
    }

    private func automaticCommonPreTrimRecommendation(
        for plan: FIRBankPlan
    ) -> FIRCommonPreTrimRecommendation? {
        guard !useSynchronousDRCPlaybackPlan,
              !plan.lanes.contains(where: \.isValidationFixture) else { return nil }
        return FIRCommonPreTrimPlanner.recommend(
            plan: plan,
            validatedAssets: validatedFIRAssetsByFilterID,
            safetyMarginDB: 1
        )
    }

    private var selectedPlaybackFIRBankPlanReady: Bool {
        if workflowScope == .singlePoint && !useSynchronousDRCPlaybackPlan
            && singlePointPlaybackFilterID == nil && !useAllDesignedFIRPlaybackPlan
            && !batchFIRVerificationMode { return false }
        return !useSynchronousDRCPlaybackPlan || (
            selectedSynchronousDRCPlaybackPlan != nil
                && selectedSynchronousDRCPlaybackPlan
                    == currentSynchronousPlaybackFIRBankPlan
        )
    }

    private var synchronousDRCBankAdmissionLab: some View {
        let plan = currentSynchronousDRCBankAdmissionPlan
        return GroupBox(L("0.12 · Synchronous Multichannel DRC Admission（預覽）", "0.12 · Synchronous Multichannel DRC Admission (Preview)")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("只接受每顆喇叭最新、已通過 0.11 雙次實機證據的 FIR", "Accepts only each speaker's latest FIR that passed dual on-device 0.11 verification"))
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L("目前只產生相容性 plan，不 Stage、不啟用播放；較新的未驗證 FIR 不會被舊 PASS 靜默取代。", "Generates a compatibility plan only without staging or enabling playback; a newer unverified FIR is never silently replaced by an older PASS."))
                            .font(.interfaceCaption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(
                        plan.compatibilityPassed ? "COMPATIBILITY PASS" : "BLOCKED",
                        systemImage: plan.compatibilityPassed
                            ? "checkmark.shield.fill" : "lock.trianglebadge.exclamationmark.fill"
                    )
                    .font(.interfaceCaption.weight(.bold))
                    .foregroundStyle(plan.compatibilityPassed ? Color.green : Color.orange)
                }
                HStack(spacing: 8) {
                    Label(
                        useSynchronousDRCPlaybackPlan
                            ? L("下方 Playback／Benchmark／Soak 正使用 0.12 同步 plan", "Playback / Benchmark / Soak below are using the 0.12 synchronous plan")
                            : L("下方仍使用一般 FIR plan", "Below is still using the general FIR plan"),
                        systemImage: useSynchronousDRCPlaybackPlan
                            ? "arrow.down.circle.fill" : "arrow.down.circle"
                    )
                    .font(.interfaceCaption.weight(.semibold))
                    .foregroundStyle(useSynchronousDRCPlaybackPlan ? .cyan : .secondary)
                    Spacer()
                    Button(
                        useSynchronousDRCPlaybackPlan
                            ? L("改回一般 FIR Plan", "Revert to General FIR Plan")
                            : L("交給下方 Playback Boundary", "Send to Playback Boundary Below")
                    ) {
                        selectSynchronousDRCPlaybackPlan(!useSynchronousDRCPlaybackPlan)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        router.state.isRunning
                            || firBankSession.state == .running
                            || firPlaybackSoakMonitor.isRunning
                            || (!useSynchronousDRCPlaybackPlan && !plan.compatibilityPassed)
                    )
                }
                if useSynchronousDRCPlaybackPlan
                    && !selectedPlaybackFIRBankPlanReady {
                    Label(
                        L("0.12 plan 的 filters、evidence、assets 或 topology 已改變；下方 Stage／benchmark 已鎖定。請改回一般 plan，再重新選取最新同步 plan。", "Filters, evidence, assets, or topology for the 0.12 plan changed; Stage and benchmarks below are locked. Switch back to the general plan, then re-select the latest synchronous plan."),
                        systemImage: "exclamationmark.lock.fill"
                    )
                    .font(.interfaceCaption2.weight(.semibold))
                    .foregroundStyle(.red)
                }
                HStack(spacing: 10) {
                    metric(
                        "Proven lanes",
                        "\(plan.lanes.count) / \(plan.assignedSpeakerCount)",
                        icon: "speaker.wave.3.fill"
                    )
                    metric(
                        "Common latency",
                        String(
                            format: "%d smp · %.2f ms",
                            plan.commonLatencySamples,
                            plan.commonLatencyMilliseconds
                        ),
                        icon: "timer"
                    )
                    metric(
                        "Bank trim",
                        String(format: "%.2f dB", plan.bankInputTrimDB),
                        icon: "dial.low.fill"
                    )
                    metric(
                        "Max taps",
                        "\(plan.maximumTapCount)",
                        icon: "waveform.path.ecg"
                    )
                }
                Label(plan.correctionOwner.title, systemImage: "person.badge.key.fill")
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
                if plan.lanes.isEmpty {
                    empty(L(
                        "先讓至少兩顆已指派輸出各自完成 0.11 FIR 與兩次 After sweep。",
                        "Complete a 0.11 FIR and two After sweeps on at least two assigned outputs first."
                    ))
                } else {
                    VStack(spacing: 0) {
                        ForEach(plan.lanes) { lane in
                            HStack(spacing: 9) {
                                Text(lane.role.shortLabel)
                                    .font(.interfaceCaption.monospaced().weight(.bold))
                                    .frame(width: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(lane.speakerName)
                                        .font(.interfaceCallout.weight(.semibold))
                                    Text(
                                        "\(firBankEndpointLabel(lane.endpointBinding)) · FIR \(lane.filterID.rawValue.prefix(8)) · \(lane.tapCount) taps"
                                    )
                                    .font(.interfaceCaption2.monospaced())
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("evidence \(lane.evidenceAfterSessionIDs.count)×")
                                    .font(.interfaceCaption2.monospacedDigit())
                                    .foregroundStyle(.green)
                                Text(String(
                                    format: "required %.2f · lane comp +%.2f dB",
                                    lane.requiredInputTrimDB,
                                    lane.requiredLaneCompensationDB
                                ))
                                .font(.interfaceCaption2.monospacedDigit())
                                .foregroundStyle(
                                    lane.requiredLaneCompensationDB <= 0.10
                                        ? Color.secondary : Color.cyan
                                )
                            }
                            .padding(.vertical, 7)
                            if lane.id != plan.lanes.last?.id { Divider() }
                        }
                    }
                    .padding(.horizontal, 8)
                    .background(Color.black.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }
                ForEach(plan.issues) { issue in
                    Label(
                        issue.message,
                        systemImage: issue.isBlocking
                            ? "xmark.octagon.fill" : "info.circle.fill"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(issue.isBlocking ? Color.red : Color.orange)
                }
                Text(
                    plan.usesPerLaneCompensation
                        ? L("逐 lane correction gain 已可建立 stopped-only FIR plan；每條 lane 使用自身 0.11 實測時的有效 trim，dry path 仍為 unity。", "Per-lane correction gain can now build a stopped-only FIR plan; each lane uses its effective trim from 0.11 verification while the dry path remains unity.")
                        : L("所有 lane 的 required trim 一致，不需要額外 per-lane compensation。", "All lanes have the same required trim; no extra per-lane compensation is needed.")
                )
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private var synchronousDRCExitEvidenceLab: some View {
        let layout = SynchronousDRCStandardLayout(
            rawValue: synchronousDRCExitLayoutRaw
        ) ?? .fiveOneFour
        let admission = currentSynchronousDRCBankAdmissionPlan
        let playback = currentSynchronousPlaybackFIRBankPlan
        let matchedHeadroom = playback != nil && firSummedHeadroomPlan == playback
            ? firSummedHeadroomReport : nil
        let report = SynchronousDRCExitGateAnalyzer.evaluate(.init(
            layout: layout,
            admissionPlan: admission,
            playbackPlan: playback,
            playbackDeployment: router.controller.stagedFIRPlaybackDeployment,
            outputDeviceUIDs: router.configuration.selectedOutputDeviceUIDs,
            validatedFilterIDs: Set(validatedFIRAssetsByFilterID.keys),
            admissionEvidence: firAdmissionEvidence,
            admissionEvidenceIntegrityPassed: firAdmissionEvidence.map {
                FIRAdmissionEvidenceStore().verify($0)
            } ?? false,
            soakEvidence: firPlaybackSoakMonitor.evidence,
            soakEvidenceIntegrityPassed: firPlaybackSoakMonitor.evidence.map {
                FIRPlaybackSoakEvidenceStore().verify($0)
            } ?? false,
            summedHeadroomReport: matchedHeadroom,
            deterministicTransitionLaboratoryPassed:
                dualBankCrossfadeReport?.allPassed == true
        ))
        return GroupBox("0.12.15 · Synchronous DRC Exit Evidence") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("把 topology、asset、Shadow、Soak、headroom 與聲學結果綁到同一個 bank", "Bind topology, assets, Shadow, Soak, headroom, and acoustic evidence to the same bank"))
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L("缺少或不相符的 receipt 一律維持未通過；steady-state Soak 不會被當成 switch／bypass 證據。", "Any missing or mismatched receipt remains failed; steady-state Soak is never counted as switch/bypass evidence."))
                            .font(.interfaceCaption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker(
                        "Layout",
                        selection: Binding(
                            get: { layout },
                            set: { synchronousDRCExitLayoutRaw = $0.rawValue }
                        )
                    ) {
                        ForEach(SynchronousDRCStandardLayout.allCases) {
                            Text($0.title).tag($0)
                        }
                    }
                    .frame(width: 125)
                    Button(L("執行自動 Gates", "Run Automated Gates")) {
                        dualBankCrossfadeReport = FIRDualBankCrossfadeLaboratory.run()
                        if let playback { runSummedHeadroomAnalysis(plan: playback) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        playback == nil
                            || firSummedHeadroomIsRunning
                            || router.state.isRunning
                    )
                }

                HStack(spacing: 10) {
                    exitGateSummary(
                        "Deterministic",
                        passed: report.deterministicPassed,
                        detail: report.deterministicPassed ? "PASS" : "BLOCKED"
                    )
                    exitGateSummary(
                        "Performance",
                        passed: report.performancePassed,
                        detail: report.performancePassed ? "PASS" : L("需實機", "HW Required")
                    )
                    exitGateSummary(
                        "Acoustic",
                        passed: report.acousticPassed,
                        detail: report.acousticPassed ? "PASS" : L("需 UMIK", "UMIK Required")
                    )
                    exitGateSummary(
                        "0.12 Exit",
                        passed: report.passed,
                        detail: report.passed
                            ? "CLOSED"
                            : (report.readyForManualEvidence ? "MANUAL BREAKPOINT" : "NOT READY")
                    )
                }

                ForEach(SynchronousDRCExitCheckCategory.allCases, id: \.rawValue) { category in
                    let categoryChecks = report.checks.filter { $0.category == category }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(category.title)
                            .font(.interfaceCaption.weight(.bold))
                            .foregroundStyle(.secondary)
                        ForEach(categoryChecks) { check in
                            HStack(alignment: .top, spacing: 9) {
                                Image(systemName: check.passed
                                      ? "checkmark.circle.fill"
                                      : (check.requiresManualAction
                                         ? "person.crop.circle.badge.clock"
                                         : "xmark.octagon.fill"))
                                    .foregroundStyle(
                                        check.passed ? Color.green
                                            : (check.requiresManualAction ? Color.orange : Color.red)
                                    )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(check.title)
                                        .font(.interfaceCaption.weight(.semibold))
                                    Text(check.detail)
                                        .font(.interfaceCaption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(check.passed ? "PASS" : (check.requiresManualAction ? "MANUAL" : "BLOCK"))
                                    .font(.interfaceCaption2.monospaced().weight(.bold))
                                    .foregroundStyle(
                                        check.passed ? Color.green
                                            : (check.requiresManualAction ? Color.orange : Color.red)
                                    )
                            }
                        }
                    }
                    .padding(9)
                    .background(Color.black.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }

                if report.readyForManualEvidence && !report.passed {
                    Label(
                        L("自動檢查完成後的停點：依序跑 matching Shadow Probe、同 deployment 30 分鐘 Soak、bank switch／bypass 擷取，以及整個 bank 100% wet 的共同 timing／polarity 重測。", "Manual breakpoint after automated checks: run a matching Shadow Probe, a 30-minute Soak on the same deployment, bank switch/bypass capture, and a full-bank 100% wet common timing/polarity re-check."),
                        systemImage: "hand.raised.fill"
                    )
                    .font(.interfaceCaption.weight(.semibold))
                    .foregroundStyle(.orange)
                }
            }
            .padding(8)
        }
    }

    private func exitGateSummary(
        _ title: String,
        passed: Bool,
        detail: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(
                title,
                systemImage: passed ? "checkmark.shield.fill" : "shield.lefthalf.filled"
            )
            .font(.interfaceCaption.weight(.semibold))
            .foregroundStyle(passed ? .green : .orange)
            Text(detail)
                .font(.interfaceCaption2.monospaced().weight(.bold))
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (passed ? Color.green : Color.orange).opacity(0.07),
            in: RoundedRectangle(cornerRadius: 8)
        )
    }

    private var outputCorrectionOwnershipContractLab: some View {
        let plans = currentOutputCorrectionOwnershipPlans
        let passed = !plans.isEmpty && plans.allSatisfy(\.passed)
        return GroupBox("0.12.10–0.12.11.1 · Output Correction Ownership") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("每項校正只能有一個 realtime owner", "Each correction domain can have only one realtime owner"))
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L("合約表本身不操作播放；Profile 啟用後，Level trim 由核准的最終 realtime stage 執行。", "This contract table does not alter playback; once the Profile is enabled, level trim executes in the approved final realtime stage."))
                            .font(.interfaceCaption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(
                        passed ? "CONTRACT PASS" : "BLOCKED",
                        systemImage: passed ? "checkmark.shield.fill"
                            : "lock.trianglebadge.exclamationmark.fill"
                    )
                    .font(.interfaceCaption.weight(.bold))
                    .foregroundStyle(passed ? Color.green : Color.orange)
                }

                HStack(spacing: 10) {
                    Text(L("狀態預覽", "State Preview"))
                        .font(.interfaceCaption.weight(.semibold))
                    Picker(L("狀態預覽", "State Preview"), selection: $correctionOwnershipPreviewState) {
                        ForEach(OutputCorrectionRuntimeState.allCases) { state in
                            Text(state.title).tag(state)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                VStack(spacing: 0) {
                    ForEach(OutputCorrectionOwnershipContract.stages) { stage in
                        HStack(alignment: .top, spacing: 9) {
                            Text("\(stage.order)")
                                .font(.interfaceCaption.monospacedDigit().weight(.bold))
                                .foregroundStyle(.cyan)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(stage.title)
                                    .font(.interfaceCaption.weight(.semibold))
                                Text("\(stage.owner) · \(stage.responsibility)")
                                    .font(.interfaceCaption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(stage.bypassBehavior)
                                .font(.interfaceCaption2)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: 260, alignment: .trailing)
                        }
                        .padding(.vertical, 6)
                        if stage.id != OutputCorrectionOwnershipContract.stages.last?.id {
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 8)
                .background(Color.black.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))

                if plans.isEmpty {
                    empty(L(
                        "目前沒有位於已選 Matrix output 裝置、且完成角色／endpoint 指派的實體輸出。",
                        "No physical outputs are currently on selected Matrix output devices with both role and endpoint assigned."
                    ))
                } else {
                    ForEach(plans) { plan in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text(plan.speakerName)
                                    .font(.interfaceCallout.weight(.semibold))
                                Text(plan.runtimeState.title)
                                    .font(.interfaceCaption2.monospaced().weight(.bold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Label(
                                    plan.passed ? L("唯一 owner", "Single Owner") : L("重複／缺少 owner", "Duplicate / Missing Owner"),
                                    systemImage: plan.passed
                                        ? "checkmark.circle.fill" : "xmark.octagon.fill"
                                )
                                .font(.interfaceCaption.weight(.semibold))
                                .foregroundStyle(plan.passed ? Color.green : Color.red)
                            }
                            ForEach(plan.claims) { claim in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(claim.domain.title)
                                        .font(.interfaceCaption2.weight(.semibold))
                                        .frame(width: 126, alignment: .leading)
                                    Text(claim.owner.title)
                                        .font(.interfaceCaption2)
                                    Spacer()
                                    Text(claim.detail)
                                        .font(.interfaceCaption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            ForEach(plan.issues) { issue in
                                Label(
                                    issue.message,
                                    systemImage: issue.isBlocking
                                        ? "xmark.octagon.fill" : "info.circle.fill"
                                )
                                .font(.interfaceCaption2)
                                .foregroundStyle(issue.isBlocking ? Color.red : Color.orange)
                            }
                        }
                        .padding(9)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                    }
                }

                Text(L("目前核准合約：minimum-phase FIR 只擁有 magnitude 與 Wet-only verified headroom；Delay／Polarity／All-pass 仍由既有 output correction 擁有。Profile 啟用時，attenuation-only Level trim 由 FIR 後方唯一的 live output stage 擁有，Wet／Dry／Rollback 都一致保留。", "Approved contract: minimum-phase FIR owns only magnitude and Wet-only verified headroom; Delay, Polarity, and All-pass remain owned by legacy output correction. When the Profile is enabled, attenuation-only level trim is owned by the single live output stage after FIR and preserved across Wet, Dry, and Rollback."))
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private var validatedFIRAssetsByFilterID: [FIRFilterID: ValidatedFIRCoefficientAsset] {
        Dictionary(
            firAssetValidations.compactMap { validation in
                validation.validatedAsset.map { (validation.filterID, $0) }
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func firBankLaboratory(
        plan: FIRBankPlan,
        planReady: Bool,
        isSynchronousPlan: Bool
    ) -> some View {
        let automaticTrim = automaticCommonPreTrimRecommendation(for: plan)
        return GroupBox(L("Bounded Per-output FIR Bank · 不接播放鏈", "Bounded Per-Output FIR Bank · Isolated from Playback")) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("一個實體輸出一條 FIR，最多 \(plan.maximumChannelCount) lanes", "One FIR per physical output, up to \(plan.maximumChannelCount) lanes"))
                            .font(.interfaceCallout.weight(.semibold))
                        Text(
                            isSynchronousPlan
                                ? L("目前使用 0.12 proven synchronous plan；所有 lane 都是有雙次實機證據的 correction FIR。", "Using the 0.12 proven synchronous plan; every lane is a correction FIR with dual on-device evidence.")
                                : L("一般 FIR plan：只納入已指定角色與 endpoint 的輸出，delta lane 保留共同 latency。", "General FIR plan: includes only outputs with assigned role and endpoint; delta lanes preserve common latency.")
                        )
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(firBankSession.state.title)
                        .font(.interfaceCaption.monospaced().weight(.bold))
                        .foregroundStyle(firBankSession.state == .running ? .orange : .cyan)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            (firBankSession.state == .running ? Color.orange : Color.cyan).opacity(0.10),
                            in: Capsule()
                        )
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Known FIR Fixture · Validation Only", systemImage: "testtube.2")
                            .font(.interfaceCallout.weight(.semibold))
                        Spacer()
                        Text("\(calibration.workspace.firFilters.filter(\.isValidationFixture).count) fixtures")
                            .font(.interfaceCaption.monospacedDigit().weight(.bold))
                            .foregroundStyle(.orange)
                    }
                    Text(L("每條 fixture 是 32,768-tap unity impulse：完整執行 correction FFT／MAC，但不做 EQ。建立時會把本實驗的 input trim／maximum boost 設為 0 dB；真正量測或 solver filter 永遠優先於 fixture。", "Each fixture is a 32,768-tap unity impulse: executes full correction FFT/MAC without EQ. Creating fixtures sets lab input trim and maximum boost to 0 dB; real measured or solver filters always take priority over fixtures."))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button(L("建立／重建缺少的 Fixture", "Create / Rebuild Missing Fixtures")) {
                            installFIRValidationFixtures()
                        }
                        .buttonStyle(.borderedProminent)
                        Button(L("移除全部 Fixture", "Remove All Fixtures"), role: .destructive) {
                            removeFIRValidationFixtures()
                        }
                        .disabled(calibration.workspace.firFilters.allSatisfy { !$0.isValidationFixture })
                        Spacer()
                        Text(firValidationFixtureMessage)
                            .font(.interfaceCaption2)
                            .foregroundStyle(.secondary)
                    }
                    .disabled(
                        isSynchronousPlan
                            || router.state != .stopped
                            || firBankSession.state == .running
                            || firPlaybackSoakMonitor.isRunning
                            || firAssetValidationIsRunning
                            || firBankActivationValidationIsRunning
                            || firBankCostIsRunning
                            || firComplexMACABIsRunning
                    )
                }
                .padding(10)
                .background(Color.orange.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.orange.opacity(0.18)))

                HStack {
                    Text("Coefficient binary assets")
                        .font(.interfaceCallout.weight(.semibold))
                    Text("\(firAssetValidations.filter(\.isValid).count) / \(calibration.workspace.firFilters.count) verified")
                        .font(.interfaceCaption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        refreshFIRCoefficientAssets()
                    } label: {
                        Label(
                            firAssetValidationIsRunning ? L("驗證中", "Verifying") : L("重新掃描／驗證", "Rescan / Verify"),
                            systemImage: "checkmark.shield"
                        )
                    }
                    .disabled(firAssetValidationIsRunning)
                }
                if calibration.workspace.firFilters.isEmpty {
                    Text(L("尚無 FIR provenance；0.11.x solver 產生濾波器後會以 .amfir 寫入。", "No FIR provenance yet; filters produced by the 0.11.x solver are written as .amfir assets."))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(firAssetValidations) { validation in
                        HStack {
                            Image(systemName: validation.isValid ? "checkmark.seal.fill" : "xmark.octagon.fill")
                                .foregroundStyle(validation.isValid ? .green : .red)
                            Text(validation.filterID.rawValue)
                                .font(.interfaceCaption.monospaced())
                                .lineLimit(1)
                            if calibration.workspace.firFilters.first(where: {
                                $0.id == validation.filterID
                            })?.isValidationFixture == true {
                                Text("VALIDATION UNITY")
                                    .font(.interfaceCaption2.monospaced().weight(.bold))
                                    .foregroundStyle(.orange)
                            }
                            Spacer()
                            Text(validation.isValid
                                 ? L("SHA-256／format／rate／taps 通過", "SHA-256 / format / rate / taps PASS")
                                 : (validation.errorMessage ?? L("驗證失敗", "Verification failed")))
                                .font(.interfaceCaption)
                                .foregroundStyle(validation.isValid ? .green : .red)
                                .lineLimit(2)
                        }
                    }
                }

                HStack(spacing: 10) {
                    metric("Bank Lanes", "\(plan.lanes.count) / \(plan.maximumChannelCount)", icon: "square.stack.3d.up")
                    metric("Correction", "\(plan.correctionLaneCount)", icon: "waveform.path.ecg")
                    metric("Delta", "\(plan.deltaLaneCount)", icon: "arrow.right")
                    metric(
                        "Common Latency",
                        String(format: "%d smp · %.2f ms", plan.latencySamples, plan.latencyMilliseconds),
                        icon: "timer"
                    )
                }

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Common pre-trim  \(String(format: "%.2f", plan.headroomPolicy.inputTrimDB)) dB")
                            .font(.interfaceCaption.monospacedDigit().weight(.semibold))
                        Slider(value: $firBankInputTrimDB, in: -12...0, step: 0.5)
                            .disabled(isSynchronousPlan || automaticTrim != nil)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(
                            format: L("允許最大 FIR boost  +%.1f dB", "Max Allowed FIR Boost  +%.1f dB"),
                            isSynchronousPlan ? plan.headroomPolicy.maximumDesignedBoostDB : firBankMaximumBoostDB
                        ))
                            .font(.interfaceCaption.monospacedDigit().weight(.semibold))
                        Slider(value: $firBankMaximumBoostDB, in: 0...12, step: 0.5)
                            .disabled(isSynchronousPlan)
                    }
                    Text(plan.headroomPolicy.hasNominalBoostCoverage
                         ? L("名義 headroom 已覆蓋", "Nominal Headroom Covered")
                         : L("Headroom 不足", "Insufficient Headroom"))
                        .font(.interfaceCaption.weight(.bold))
                        .foregroundStyle(plan.headroomPolicy.hasNominalBoostCoverage ? .green : .red)
                }
                if let automaticTrim {
                    Label(
                        String(
                            format: L("自動共同衰減：%@ 的實測 FIR peak +%.2f dB ＋ %.1f dB safety → %.2f dB；所有 lanes 使用相同 pre-trim。", "Auto common trim: %@ measured FIR peak +%.2f dB + %.1f dB safety → %.2f dB; all lanes share the same pre-trim."),
                            automaticTrim.limitingSpeakerName ?? L("未知聲道", "Unknown Channel"),
                            automaticTrim.maximumFIRPeakBoostDB,
                            automaticTrim.safetyMarginDB,
                            automaticTrim.inputTrimDB
                        ),
                        systemImage: "shield.checkered"
                    )
                    .font(.interfaceCaption.monospacedDigit())
                    .foregroundStyle(.green)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("0.12.14 Summed Headroom", systemImage: "shield.lefthalf.filled")
                            .font(.interfaceCallout.weight(.semibold))
                        Spacer()
                        Button(firSummedHeadroomIsRunning ? L("分析中…", "Analyzing…") : L("分析目前 Matrix＋FIR", "Analyze Current Matrix + FIR")) {
                            runSummedHeadroomAnalysis(plan: plan)
                        }
                        .disabled(firSummedHeadroomIsRunning || !planReady || !plan.canLoad)
                    }
                    Text(L("逐輸出檢查 Σ|Matrix gain|、FIR 頻率峰值、lane attenuation 與 complementary crossfade；不以 Router Master 或播放 trim 掩蓋上游過載。", "Checks per-output Σ|Matrix gain|, FIR frequency-domain peak, lane attenuation, and complementary crossfade; never hides upstream overload behind Router Master or playback trim."))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.secondary)
                    if firSummedHeadroomIsRunning { ProgressView().controlSize(.small) }
                    if let error = firSummedHeadroomError {
                        Label(error, systemImage: "xmark.octagon.fill")
                            .font(.interfaceCaption2)
                            .foregroundStyle(.red)
                    } else if firSummedHeadroomPlan == plan,
                              let report = firSummedHeadroomReport {
                        HStack {
                            Text(report.isSafe ? L("PASS · 可 Stage", "PASS · Ready to Stage") : L("BLOCK · 不可 Stage", "BLOCK · Cannot Stage"))
                                .font(.interfaceCaption.monospaced().weight(.bold))
                                .foregroundStyle(report.isSafe ? .green : .red)
                            Spacer()
                            Text("Worst bound \(headroomDBText(report.maximumEndToEndPeakBound))")
                                .font(.interfaceCaption.monospacedDigit())
                        }
                        ForEach(report.lanes, id: \.logicalOutputIndex) { lane in
                            HStack(spacing: 10) {
                                Text("OUT \(lane.logicalOutputIndex + 1)")
                                    .font(.interfaceCaption.monospaced().weight(.bold))
                                    .frame(width: 56, alignment: .leading)
                                Text(lane.speakerName)
                                    .font(.interfaceCaption)
                                    .lineLimit(1)
                                Spacer()
                                Text("inputs \(lane.activeMatrixInputCount)")
                                Text(String(format: "Σ|M| %.3f", lane.matrixAbsoluteGainSum))
                                Text("FIR \(headroomDBText(lane.wetFIRPeakGain))")
                                Text("E2E \(headroomDBText(lane.endToEndPeakBound))")
                                Image(systemName: lane.isSafe
                                      ? "checkmark.shield.fill" : "xmark.octagon.fill")
                                    .foregroundStyle(lane.isSafe ? .green : .red)
                            }
                            .font(.interfaceCaption2.monospacedDigit())
                            if !lane.issues.isEmpty {
                                Text(lane.issues.joined(separator: " · "))
                                    .font(.interfaceCaption2)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }
                .padding(10)
                .background(Color.cyan.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.cyan.opacity(0.16)))

                if plan.lanes.isEmpty {
                    empty(L(
                        "先在下方為實體喇叭指定角色與 endpoint，FIR bank 才會建立 lane。",
                        "Assign a role and endpoint to physical speakers below before the FIR bank can create lanes."
                    ))
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(plan.lanes.enumerated()), id: \.element.id) { index, lane in
                            HStack(spacing: 10) {
                                Text("\(index + 1)")
                                    .font(.interfaceCaption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, alignment: .trailing)
                                Text(lane.role.shortLabel)
                                    .font(.interfaceCaption.monospaced().weight(.bold))
                                    .frame(width: 42)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(lane.speakerName).font(.interfaceCallout.weight(.semibold))
                                    Text(firBankEndpointLabel(lane.endpointBinding))
                                        .font(.interfaceCaption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(lane.mode.title)
                                    .font(.interfaceCaption.weight(.semibold))
                                    .foregroundStyle(lane.mode == .correction ? .green : .cyan)
                                if lane.isValidationFixture {
                                    Text("FIXTURE")
                                        .font(.interfaceCaption2.monospaced().weight(.bold))
                                        .foregroundStyle(.orange)
                                }
                                Text(String(format: "%.1f dB", lane.headroomTrimDB))
                                    .font(.interfaceCaption.monospacedDigit())
                                    .frame(width: 58, alignment: .trailing)
                            }
                            .padding(.vertical, 7)
                            if lane.id != plan.lanes.last?.id { Divider() }
                        }
                    }
                    .padding(.horizontal, 8)
                    .background(.black.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }

                ForEach(plan.issues) { issue in
                    Label(issue.message, systemImage: issue.isBlocking ? "xmark.octagon.fill" : "info.circle.fill")
                        .font(.interfaceCaption)
                        .foregroundStyle(issue.isBlocking ? .red : .orange)
                }

                HStack(spacing: 8) {
                    Button(firBankSession.activePlan == nil ? L("1. 載入 Bank", "1. Load Bank") : L("重新載入 Bank", "Reload Bank")) {
                        firBankSession.load(plan, validatedAssets: validatedFIRAssetsByFilterID)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!planReady || !plan.canLoad || firBankSession.state == .running)
                    Button(L("2. 開始", "2. Start")) { firBankSession.start() }
                        .disabled(!planReady || firBankSession.state != .stoppedLoaded)
                    Button(L("停止", "Stop")) { firBankSession.stop() }
                        .disabled(firBankSession.state != .running)
                    Button("Rollback") { firBankSession.rollback() }
                        .disabled(!firBankSession.rollbackAvailable || firBankSession.state == .running)
                    Button(firBankActivationValidationIsRunning ? L("驗證中…", "Verifying…") : L("離線驗證 Activation", "Offline Verify Activation")) {
                        runFIRBankActivationValidation()
                    }
                    .disabled(
                        !planReady
                            || firBankActivationValidationIsRunning
                            || firBankSession.activePlan == nil
                            || firBankSession.state == .running)
                    Spacer()
                    Text("generation \(firBankSession.loadGeneration)")
                        .font(.interfaceCaption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let activePlan = firBankSession.activePlan, activePlan != plan {
                    Label(L("畫面上的 plan 已變更但尚未重新載入；目前 active bank 仍使用上一版設定。", "The displayed plan has changed without reloading; the active bank is still using the previous configuration."), systemImage: "arrow.triangle.2.circlepath")
                        .font(.interfaceCaption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Text(firBankSession.lastMessage)
                    .font(.interfaceCaption)
                    .foregroundStyle(firBankSession.state == .fault ? .red : .secondary)
                if let report = firBankActivationReport {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Label(
                                report.passed ? L("Activation admission：PASS", "Activation Admission: PASS") : L("Activation admission：FAIL", "Activation Admission: FAIL"),
                                systemImage: report.passed ? "checkmark.shield.fill" : "xmark.shield.fill"
                            )
                            .foregroundStyle(report.passed ? .green : .red)
                            Spacer()
                            Text("\(report.laneCount) lanes · \(report.correctionLaneCount) correction")
                                .foregroundStyle(.secondary)
                            Text("history \(firBankActivationHistory.count)/5")
                                .foregroundStyle(.secondary)
                        }
                        .font(.interfaceCaption.weight(.semibold))
                        HStack(spacing: 14) {
                            Label("Latency \(report.latencySamples) samples", systemImage: "timer")
                            Label(
                                String(format: "Dry residual %.2e", report.maximumDryResidual),
                                systemImage: "equal.circle"
                            )
                            Label(
                                String(
                                    format: "Lane gain %.2e",
                                    report.maximumCorrectionGainResidual
                                ),
                                systemImage: "dial.medium.fill"
                            )
                            Label(
                                String(format: "Segmentation %.2e", report.maximumSegmentationResidual),
                                systemImage: "square.split.2x1"
                            )
                            Label("NaN/Inf \(report.nonFiniteSampleCount)", systemImage: "exclamationmark.triangle")
                            Label("Over \(report.overloadSampleCount)", systemImage: "waveform.badge.exclamationmark")
                        }
                        .font(.interfaceCaption2.monospacedDigit())
                        Text(String(
                            format: L("Irregular callbacks %@ frames；fixed / irregular blocks %@ / %@。", "Irregular callbacks %@ frames; fixed / irregular blocks %@ / %@."),
                            report.irregularCallbackPattern.map(String.init).joined(separator: " / "),
                            String(report.fixedProcessedBlockCount),
                            String(report.irregularProcessedBlockCount)
                        ))
                            .font(.interfaceCaption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(9)
                    .background(
                        (report.passed ? Color.green : Color.red).opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                }
                HStack(spacing: 9) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Realtime DSP Cost · 離線量測", "Realtime DSP Cost · Offline Measurement"))
                            .font(.interfaceCaption.weight(.semibold))
                        Text(String(
                            format: L("設定 buffer %d · 實際回呼 %@ · FIR partition %d frames", "Configured buffer %d · Actual callback %@ · FIR partition %d frames"),
                            router.configuration.bufferFrameSize,
                            firObservedCallbackFrames.map(String.init) ?? L("等待 Router 運作", "Waiting for Router"),
                            plan.partitionSize
                        ))
                            .font(.interfaceCaption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker(L("長度", "Duration"), selection: $firBankCostSeconds) {
                        ForEach([1, 2, 5], id: \.self) { Text(L("\($0) 秒", "\($0) s")).tag($0) }
                    }
                    .frame(width: 120)
                    Button {
                        runFIRBankRealtimeCostBenchmark(plan: plan)
                    } label: {
                        Label(
                            firBankCostIsRunning ? L("量測中…", "Measuring…") : L("量測 Bank Cost", "Measure Bank Cost"),
                            systemImage: "gauge.with.dots.needle.67percent"
                        )
                    }
                    .disabled(!planReady || firBankCostIsRunning || plan.lanes.isEmpty || firObservedCallbackFrames == nil)
                    Button(L("詳細圖表", "Detailed Charts")) { showFIRBankCostDetails = true }
                        .disabled(firBankCostReport == nil)
                    Button {
                        runFIRComplexMACABBenchmark(plan: plan)
                    } label: {
                        Label(
                            firComplexMACABIsRunning ? L("A/B 中…", "Running A/B…") : "Scalar ↔︎ vDSP A/B",
                            systemImage: "arrow.left.arrow.right"
                        )
                    }
                    .disabled(!planReady || firComplexMACABIsRunning || plan.lanes.isEmpty || firObservedCallbackFrames == nil)
                }
                if firBankCostIsRunning {
                    ProgressView()
                } else if let cost = firBankCostReport,
                          let dry = cost.result(.dryOnly),
                          let correction = cost.result(.parallelCorrection),
                          let peak = cost.result(.correctionWithPeakEstimator) {
                    HStack(spacing: 12) {
                        Text(String(format: L("P99 deadline：dry %.1f%% · FIR %.1f%% · 4× %.1f%%", "P99 deadline: dry %.1f%% · FIR %.1f%% · 4× %.1f%%"),
                                    dry.p99DeadlineUtilizationPercent,
                                    correction.p99DeadlineUtilizationPercent,
                                    peak.p99DeadlineUtilizationPercent))
                            .font(.interfaceCaption.monospacedDigit())
                        Spacer()
                        Text(cost.recommendation)
                            .font(.interfaceCaption2.weight(.semibold))
                            .foregroundStyle(.cyan)
                    }
                }
                if let ab = firComplexMACABReport {
                    HStack {
                        Label(
                            ab.numericalTolerancePassed ? L("A/B 數值 PASS", "A/B Numerical PASS") : L("A/B 數值 FAIL", "A/B Numerical FAIL"),
                            systemImage: ab.numericalTolerancePassed
                                ? "checkmark.circle.fill" : "xmark.circle.fill"
                        )
                        .foregroundStyle(ab.numericalTolerancePassed ? .green : .red)
                        Text(String(
                            format: "avg %.2f× · P99 %.2f× · max residual %.2e",
                            ab.averageSpeedup,
                            ab.p99Speedup,
                            ab.maximumResidual
                        ))
                        .font(.interfaceCaption.monospacedDigit())
                        Spacer()
                        Text("cost history \(firBankCostHistory.count)/5")
                            .font(.interfaceCaption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .font(.interfaceCaption.weight(.semibold))
                }
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 9) {
                        Label("Shadow IOProc Probe", systemImage: "waveform.path.badge.plus")
                            .font(.interfaceCaption.weight(.semibold))
                        Picker("Backend", selection: $firShadowProbeBackend) {
                            ForEach(FIRShadowProbeBackend.allCases) { backend in
                                Text(backend.title).tag(backend)
                            }
                        }
                        .frame(width: 145)
                        Button {
                            runFIRShadowIOProcProbe()
                        } label: {
                            Label(
                                firShadowProbeIsRunning ? L("IOProc 量測中…", "Measuring IOProc…") : L("手動啟動真實 IOProc Probe", "Start Real IOProc Probe"),
                                systemImage: "exclamationmark.shield"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            firShadowProbeIsRunning
                                || !router.state.isRunning
                                || firComplexMACABReport == nil
                                || firBankCostReport == nil
                        )
                        Spacer()
                        if let snapshot = firShadowProbeSnapshot {
                            Text("\(snapshot.completedCallbackCount)/\(snapshot.targetCallbackCount)")
                                .font(.interfaceCaption.monospacedDigit())
                        }
                    }
                    if let snapshot = firShadowProbeSnapshot, snapshot.state == .running {
                        ProgressView(value: snapshot.progress)
                    }
                    Text(firShadowProbeMessage)
                        .font(.interfaceCaption2)
                        .foregroundStyle(firShadowProbeIsRunning ? .orange : .secondary)
                    if let url = firAdmissionEvidenceURL {
                        Text(L("Evidence：\(url.path)", "Evidence: \(url.path)"))
                            .font(.interfaceCaption2.monospacedDigit())
                            .textSelection(.enabled)
                            .foregroundStyle(.cyan)
                    }
                    Text(L("注意：先讓 Router 以未安裝 FIR Bank 的狀態運作，再依序執行 Bank Cost、Scalar ↔ vDSP A/B、Scalar Shadow Probe。Probe 會增加回呼負載，結果不送到輸出。", "Note: Run the Router without a FIR Bank installed first, then run Bank Cost, Scalar ↔ vDSP A/B, and Scalar Shadow Probe in order. The probe adds callback load without sending results to outputs."))
                        .font(.interfaceCaption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                .padding(9)
                .background(Color.orange.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                HStack(spacing: 6) {
                    Label("Dry", systemImage: "1.circle.fill")
                        .foregroundStyle(firBankSession.state == .running ? .green : .secondary)
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.tertiary)
                    Label("Validate", systemImage: "checkmark.shield")
                        .foregroundStyle(
                            firBankSession.state == .running && firBankSession.activationMix == 0
                                ? .orange : .secondary)
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.tertiary)
                    Label("Shared ramp", systemImage: "waveform.path")
                        .foregroundStyle(firBankSession.activationMix > 0 ? .cyan : .secondary)
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.tertiary)
                    Label("Wet target", systemImage: "scope")
                        .foregroundStyle(firBankSession.activationMix >= 1 ? .green : .secondary)
                    Spacer()
                    Text(L("隔離驗證中 · 未接 Matrix playback", "Isolated Verification · Not Connected to Matrix Playback"))
                        .font(.interfaceCaption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                .font(.interfaceCaption.weight(.semibold))
                HStack(spacing: 10) {
                    Text("Dry / Wet target")
                        .font(.interfaceCaption.weight(.semibold))
                    Slider(
                        value: Binding(
                            get: { firBankSession.activationMix },
                            set: { firBankSession.setActivationMix($0) }
                        ),
                        in: 0...1
                    )
                    .disabled(firBankSession.state != .running)
                    Text("\(Int((firBankSession.activationMix * 100).rounded()))%")
                        .font(.interfaceCaption.monospacedDigit())
                        .frame(width: 42, alignment: .trailing)
                    Button(L("模擬 Sample Overload ×3", "Simulate Sample Overload ×3")) {
                        for _ in 0..<3 { firBankSession.observeSimulatedSamplePeak(1.05) }
                    }
                    .disabled(firBankSession.state != .running)
                    Text("auto rollback \(firBankSession.automaticRollbackCount)")
                        .font(.interfaceCaption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Toggle(
                    L("4× inter-sample peak 安全估算（16-tap windowed-sinc）", "4× Inter-Sample Peak Safety Estimator (16-tap windowed-sinc)"),
                    isOn: Binding(
                        get: { firBankSession.interSamplePeakEstimatorEnabled },
                        set: { firBankSession.setInterSamplePeakEstimatorEnabled($0) }
                    )
                )
                .toggleStyle(.switch)
                .font(.interfaceCaption.weight(.semibold))
                Text(L("Correction lane 只有在 .amfir 格式、SHA-256、sample rate 與 tap count 全部通過後才會載入；任何失敗都保留 latency-matched delta。", "Correction lanes load only after .amfir format, SHA-256, sample rate, and tap count all pass; any failure falls back to a latency-matched delta."))
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
                Text(L("Correction lane 現在會平行渲染 latency-matched dry 與 FIR，所有 lane 共用逐 sample wet ramp；delta lane 只跑 dry。4× 估算器用於保守 trip 判斷，但不是符合計量標準的認證 true-peak meter。", "Correction lanes render latency-matched dry and FIR in parallel with a shared per-sample wet ramp; delta lanes run dry only. The 4× estimator is a conservative trip detector, not a standards-certified true-peak meter."))
                    .font(.interfaceCaption2)
                    .foregroundStyle(.orange)
            }
            .padding(8)
        }
    }

    private func firPlaybackBoundary(
        plan: FIRBankPlan,
        planReady: Bool
    ) -> some View {
        let diagnostics = firPlaybackDiagnostics
        let installed = diagnostics?.installed == true
        let staged = firPlaybackStagedID != nil
        let routingEnabled = installed && (diagnostics?.targetWetMix ?? 0) > 0.5
        let hotSwap = firPlaybackHotSwapDiagnostics
        let hotSwapBusy = hotSwap.state == .preparing
            || hotSwap.state == .warming
            || hotSwap.state == .crossfading
            || hotSwap.state == .canceling
        let evidenceReady = firAdmissionEvidence.map { evidence in
            evidence.admitted
                && evidence.qualifiedRequestedBufferFrames == router.configuration.bufferFrameSize
                && abs(evidence.sampleRate - router.configuration.sampleRate) < 0.5
                && evidence.outputDeviceUIDs == router.configuration.selectedOutputDeviceUIDs
                && evidence.qualifiedLaneCount == plan.lanes.count
                && evidence.qualifiedTapCount == plan.maximumTapCount
                && evidence.qualifiedPartitionSize == plan.partitionSize
                && (firObservedCallbackFrames.map { $0 == evidence.callbackFrames } ?? true)
        } ?? false
        let installedFramesMatch = router.controller.stagedFIRPlaybackDeployment.map { deployment in
            firObservedCallbackFrames.map { $0 == deployment.qualifiedCallbackFrames } ?? true
        } ?? true
        let canEnableRouting = (installed && installedFramesMatch) || (!installed && staged) || (
            planReady
                && plan.canLoad
                && !plan.lanes.isEmpty
                && evidenceReady
                && !installed
        )
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Opt-in FIR Playback Boundary", systemImage: "speaker.wave.3.fill")
                    .font(.interfaceCallout.weight(.semibold))
                Spacer()
                Toggle(
                    "FIR Routing",
                    isOn: Binding(
                        get: { routingEnabled },
                        set: { setFIRPlaybackRoutingEnabled($0, plan: plan) }
                    )
                )
                .toggleStyle(.switch)
                .font(.interfaceCaption.weight(.semibold))
                .disabled(
                    firPlaybackSoakMonitor.isRunning
                        || (!routingEnabled && (!planReady || !canEnableRouting))
                )
                Text(installed ? "INSTALLED" : (staged ? "STAGED" : "ISOLATED"))
                    .font(.interfaceCaption2.monospaced().weight(.bold))
                    .foregroundStyle(installed ? .orange : (staged ? .cyan : .secondary))
            }
            HStack(spacing: 7) {
                gateBadge("Evidence", passed: evidenceReady)
                gateBadge(
                    useSynchronousDRCPlaybackPlan ? "0.12 Plan" : "Topology",
                    passed: planReady && plan.canLoad && !plan.lanes.isEmpty
                )
                gateBadge("Installed", passed: installed)
                gateBadge("Routing", passed: routingEnabled)
            }
            Text(L("開啟時會在需要時自動 Stop → Stage → Restart → 50 ms Engage；關閉立即切回 latency-matched Dry。自動重啟會造成一次短暫斷音。", "Turning on automatically performs Stop → Stage → Restart → 50 ms Engage when needed; turning off switches immediately back to latency-matched Dry. Automatic restart causes a brief audio dropout."))
                .font(.interfaceCaption2.weight(.semibold))
                .foregroundStyle(.orange)
            if let diagnostics, diagnostics.installed {
                HStack(spacing: 12) {
                    metric(
                        "Wet",
                        String(format: "%.0f%% → %.0f%%",
                               diagnostics.currentWetMix * 100,
                               diagnostics.targetWetMix * 100),
                        icon: "dial.medium"
                    )
                    metric("Lanes", "\(diagnostics.laneCount)", icon: "square.stack.3d.up")
                    metric("Latency", "\(diagnostics.latencySamples) smp", icon: "timer")
                    metric(
                        "Auto Dry",
                        "\(diagnostics.automaticDryFallbackCount)",
                        icon: diagnostics.automaticDryFallbackCount > 0
                            ? "exclamationmark.shield.fill" : "shield.checkered"
                    )
                    metric(
                        "Same-callback Protect",
                        "\(diagnostics.protectionFallbackCount)",
                        icon: diagnostics.protectionFallbackCount > 0
                            ? "bolt.shield.fill" : "shield.checkered"
                    )
                }
                if !installedFramesMatch {
                    Label(L("回呼大小與 FIR 驗證不符，會退回 Dry。", "Callback size does not match FIR verification; falling back to Dry."), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else if diagnostics.automaticDryFallbackCount > 0
                    || diagnostics.protectionFallbackCount > 0
                    || diagnostics.estimatedInterSampleOverloadCount > 0 {
                    Label(
                        L("偵測到 sample／inter-sample overload 或 non-finite；故障 callback 已替換成整個 bank 的 latency-matched dry。請先檢查 Matrix 與 FIR headroom。", "Sample/inter-sample overload or non-finite value detected; faulty callback was replaced with full-bank latency-matched dry. Check Matrix and FIR headroom first."),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.interfaceCaption2.weight(.semibold))
                    .foregroundStyle(.red)
                }
            }
            if installed {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Label(L("FIR A/B 聆聽對照", "FIR A/B Listening Comparison"), systemImage: "arrow.triangle.swap")
                            .font(.interfaceCaption.weight(.semibold))
                        firPlaybackABStatusBadge
                        Spacer()
                        Text(L("A＝主要 FIR · B＝對照", "A = Primary FIR · B = Reference"))
                            .font(.interfaceCaption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Button(L("A · 主要 FIR", "A · Primary FIR")) {
                            setFIRPlaybackABMode(.fir)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(firPlaybackABMode == .fir ? .green : .accentColor)
                        .disabled(!router.state.isRunning || hotSwapBusy)
                        Picker(L("B 對照", "B Reference"), selection: Binding(
                            get: { firPlaybackBChoice },
                            set: { setFIRPlaybackBChoice($0) }
                        )) {
                            Text(L("B · 無 FIR（預設）", "B · No FIR (Default)"))
                                .tag(FIRPlaybackABMode.dry)
                            if hotSwap.rollbackBankAvailable || firPlaybackComparisonBankIsActive {
                                Text(L("B · 上一個 FIR bank", "B · Previous FIR Bank"))
                                    .tag(FIRPlaybackABMode.comparisonFIR)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 190)
                        .disabled(!router.state.isRunning || hotSwapBusy)
                    }
                    Text(L("A＝目前主要 FIR；B 可選「無 FIR」或目前可 rollback 的上一個 FIR bank。兩種 B 都保留與 A 的 FIR latency；無 FIR 對照使用固定 level reference，不會隨音樂自動追音量。", "A is the active primary FIR; B selects either \"No FIR\" or the previous rollback FIR bank. Both B options preserve the same FIR latency as A; the No-FIR reference uses a fixed level reference and never auto-tracks music loudness."))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.secondary)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule().fill(
                                LinearGradient(
                                    colors: [.cyan, .purple],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(
                                width: proxy.size.width
                                    * CGFloat(min(1, max(0, hotSwap.bankBMix)))
                            )
                        }
                    }
                    .frame(height: 8)
                    HStack(spacing: 9) {
                        Text("Internal slot 0 \(Int(((1 - hotSwap.bankBMix) * 100).rounded()))%")
                        Text("slot 1 \(Int((hotSwap.bankBMix * 100).rounded()))%")
                        if hotSwap.warmupFramesRemaining > 0 {
                            Text("warm \(hotSwap.warmupFramesRemaining) fr")
                        }
                        if hotSwap.crossfadeFramesRemaining > 0 {
                            Text("fade \(hotSwap.crossfadeFramesRemaining) fr")
                        }
                        Text(L(
                            "完成 \(hotSwap.completedSwapCount) · 取消 \(hotSwap.canceledSwapCount) · 失敗 \(hotSwap.failedSwapCount)",
                            "Done \(hotSwap.completedSwapCount) · Canceled \(hotSwap.canceledSwapCount) · Failed \(hotSwap.failedSwapCount)"
                        ))
                        Spacer()
                    }
                    .font(.interfaceCaption2.monospacedDigit())
                    if let levelMatch = firABLevelMatchSummary(plan: plan) {
                        Label(
                            String(
                                format: L("A/B 等響度 reference：%@ · %.0f–%.0f Hz median · 兩邊共用相同輸出 trim", "A/B equal-loudness reference: %@ · %.0f–%.0f Hz median · both sides share the same output trim"),
                                levelMatch,
                                firABLevelMatchBand(plan: plan).lowerBound,
                                firABLevelMatchBand(plan: plan).upperBound
                            ),
                            systemImage: "equalizer"
                        )
                        .font(.interfaceCaption2)
                        .foregroundStyle(.green)
                    }
                    HStack(spacing: 8) {
                        Stepper(
                            L("淡化 \(firPlaybackHotSwapMilliseconds) ms", "Fade \(firPlaybackHotSwapMilliseconds) ms"),
                            value: $firPlaybackHotSwapMilliseconds,
                            in: 50...2_000,
                            step: 50
                        )
                        .frame(width: 175)
                        Button("Live Hot-swap Current Plan") {
                            liveHotSwapFIRPlayback(plan: plan)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            !router.state.isRunning
                                || !routingEnabled
                                || firPlaybackComparisonBankIsActive
                                || hotSwapBusy
                                || !planReady
                                || !plan.canLoad
                                || firAdmissionEvidence?.admitted != true
                                || firPlaybackSoakMonitor.isRunning
                        )
                        Button(L("取消切換", "Cancel Switch")) {
                            if router.controller.cancelFIRPlaybackHotSwap() {
                                firPlaybackMessage = L("已要求安全退回目前 active bank。", "Requested safe revert to the current active bank.")
                            }
                        }
                        .disabled(!hotSwapBusy)
                        Button("Rollback Last Bank") {
                            rollbackFIRPlayback()
                        }
                        .disabled(
                            hotSwapBusy
                                || firPlaybackComparisonBankIsActive
                                || !hotSwap.rollbackBankAvailable
                                || firPlaybackSoakMonitor.isRunning
                        )
                        Spacer()
                    }
                    .font(.interfaceCaption)
                    Text(L("內部 bank hot-swap 仍會先預熱完整 FIR history，再逐 sample crossfade；它只負責換校正方案，不再代表使用者的 A/B 聆聽語意。舊 bank 只保留一代供 rollback。", "Internal bank hot-swap still warms up the full FIR history before a per-sample crossfade; it only swaps correction plans and no longer represents user A/B listening semantics. Only one prior bank generation is kept for rollback."))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .background(Color.purple.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            }
            Text(firPlaybackMessage)
                .font(.interfaceCaption2)
                .foregroundStyle(firAdmissionEvidence?.admitted == false ? .orange : .secondary)
            if !evidenceReady && !installed && planReady {
                Text(L("啟動 Router，在「FIR Bank／成本／IOProc 詳情」依序執行 Bank Cost、Scalar ↔ vDSP A/B、Scalar Shadow Probe。", "Start the Router, then run Bank Cost, Scalar ↔ vDSP A/B, and Scalar Shadow Probe in order under \"FIR Bank / Cost / IOProc Details\"."))
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
            }
            DisclosureGroup(
                L("進階：Stage／手動 Engage／Emergency Dry", "Advanced: Stage / Manual Engage / Emergency Dry"),
                isExpanded: $showFIRPlaybackAdvancedControls
            ) {
                HStack(spacing: 8) {
                    Button(staged ? L("重新 Stage", "Re-Stage") : "Stage for Next Start") {
                        stageFIRPlayback(plan: plan)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        router.state.isRunning
                            || !planReady
                            || !plan.canLoad
                            || plan.lanes.isEmpty
                            || firAdmissionEvidence == nil
                    )
                    Button("Clear Stage") {
                        do {
                            try router.controller.clearStagedFIRPlayback()
                            firPlaybackStagedID = nil
                            firPlaybackMessage = L("Stage 已清除；下次啟動不會安裝 FIR boundary。", "Stage cleared; the next start will not install the FIR boundary.")
                        } catch {
                            firPlaybackMessage = error.localizedDescription
                        }
                    }
                    .disabled(router.state.isRunning || !staged)
                    Divider().frame(height: 18)
                    Button("Engage 100%") {
                        setFIRPlaybackABMode(.fir)
                    }
                    .disabled(!router.state.isRunning || !installed)
                    Button("Emergency Dry") {
                        firPlaybackABModeRaw = FIRPlaybackABMode.dry.rawValue
                        router.controller.setPlaybackFIRWetMix(0, rampMilliseconds: 0)
                        firPlaybackMessage = L("已原子切回 B（無 FIR）的 latency-matched 等響度 dry；Router 不需重啟。", "Atomically switched back to B (No FIR) latency-matched equal-loudness dry; Router does not need to restart.")
                    }
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(!router.state.isRunning || !installed)
                    Spacer()
                }
                .padding(.top, 6)
            }
            .font(.interfaceCaption)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label("Real Playback Soak", systemImage: "stopwatch.fill")
                        .font(.interfaceCaption.weight(.semibold))
                    Picker(L("長度", "Duration"), selection: $firPlaybackSoakSeconds) {
                        Text(L("1 分鐘", "1 min")).tag(60)
                        Text(L("5 分鐘", "5 min")).tag(300)
                        Text(L("30 分鐘", "30 min")).tag(1_800)
                        Text(L("自訂", "Custom")).tag(0)
                    }
                    .frame(width: 125)
                    Button(firPlaybackSoakMonitor.isRunning ? L("監看中…", "Monitoring…") : L("開始 Soak", "Start Soak")) {
                        let info = Bundle.main.infoDictionary
                        firPlaybackSoakMonitor.start(
                            controller: router.controller,
                            requestedSeconds: firPlaybackSoakSeconds == 0
                                ? firPlaybackCustomSoakSeconds : firPlaybackSoakSeconds,
                            appVersion: info?["CFBundleShortVersionString"] as? String ?? "0.14.0",
                            appBuild: info?["CFBundleVersion"] as? String ?? "121"
                        )
                    }
                    .disabled(
                        firPlaybackSoakMonitor.isRunning
                            || !router.state.isRunning
                            || !installed
                            || (diagnostics?.currentWetMix ?? 0) < 0.999
                            || (diagnostics?.targetWetMix ?? 0) < 0.999
                    )
                    Button(L("取消", "Cancel")) { firPlaybackSoakMonitor.cancel() }
                        .disabled(!firPlaybackSoakMonitor.isRunning)
                    Button {
                        showFIRPlaybackSoakSettings.toggle()
                    } label: {
                        Label(L("手動設定", "Manual Settings"), systemImage: "slider.horizontal.3")
                    }
                    Spacer()
                    if let evidence = firPlaybackSoakMonitor.evidence {
                        Label(
                            evidence.admitted ? "SOAK PASS" : "SOAK FAIL",
                            systemImage: evidence.admitted
                                ? "checkmark.shield.fill" : "xmark.shield.fill"
                        )
                        .font(.interfaceCaption.weight(.bold))
                        .foregroundStyle(evidence.admitted ? .green : .red)
                    }
                }
                if showFIRPlaybackSoakSettings {
                    firPlaybackSoakManualSettings
                }
                if firPlaybackSoakMonitor.isRunning {
                    ProgressView(value: firPlaybackSoakMonitor.progress)
                }
                Text(firPlaybackSoakMonitor.message)
                    .font(.interfaceCaption2)
                    .foregroundStyle(firPlaybackSoakMonitor.isRunning ? .orange : .secondary)
                if let evidence = firPlaybackSoakMonitor.evidence {
                    HStack(spacing: 12) {
                        Text(String(format: "%.0f s", evidence.observedDurationSeconds))
                        Text("lanes \(evidence.laneCount)/\(evidence.correctionLaneCount) corr")
                        Text("callbacks \(evidence.callbackCount)")
                        Text(String(
                            format: "soft %llu · %.2f ppm",
                            evidence.deadlineMissCount,
                            evidence.deadlineMissRatePPM
                        ))
                        Text("hard \(evidence.processorOverloadCount)")
                        Text(String(format: "polled P99 %.1f%%", evidence.polledP99DeadlineUtilizationPercent))
                        Text(String(
                            format: "jitter P99 %.1f µs",
                            evidence.polledP99CallbackIntervalJitterMicroseconds
                        ))
                        Text("auto dry \(evidence.automaticDryFallbackCount)")
                        Text("protect \(evidence.protectionFallbackCount)")
                        Text("ISP \(evidence.estimatedInterSampleOverloadCount)")
                        Text("bank gen \(evidence.startingHotSwapGeneration)→\(evidence.endingHotSwapGeneration)")
                        Text("swap \(evidence.completedHotSwapCount)/\(evidence.canceledHotSwapCount)/\(evidence.failedHotSwapCount)")
                    }
                    .font(.interfaceCaption2.monospacedDigit())
                    if let reason = evidence.failureReason {
                        Text(reason).font(.interfaceCaption2).foregroundStyle(.red)
                    }
                    SoakStageBreakdownView(evidence: evidence)
                    if !evidence.deadlineMissEvents.isEmpty {
                        Text(evidence.deadlineMissEvents.map {
                            String(
                                format: "#%llu: %.1f%% / %.1f µs · %@",
                                $0.callbackOffsetFromSoakStart,
                                $0.utilizationPercent,
                                Double($0.callbackNanoseconds) / 1_000,
                                $0.dominantStage
                            )
                        }.joined(separator: "  ·  "))
                        .font(.interfaceCaption2.monospacedDigit())
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                    }
                }
                if let url = firPlaybackSoakMonitor.evidenceURL {
                    Text(L("Soak Evidence：\(url.path)", "Soak Evidence: \(url.path)"))
                        .font(.interfaceCaption2.monospacedDigit())
                        .textSelection(.enabled)
                        .foregroundStyle(.cyan)
                }
                Text(L("Soft 是 app 量到 callback 執行時間超過名義週期；Hard 是 Core Audio kAudioDeviceProcessorOverload。Soft 不再提前終止，但正式 PASS 仍要求 soft/hard 都為 0、P99 < 80%。事件環最多保留最近 64 筆。", "Soft indicates app-measured callback time exceeding the nominal period; Hard is Core Audio kAudioDeviceProcessorOverload. Soft misses no longer abort early, but an official PASS still requires 0 soft/hard misses and P99 < 80%. The event ring retains up to the latest 64 entries."))
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
            }
            .padding(9)
            .background(Color.orange.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(10)
        .background(Color.cyan.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.cyan.opacity(0.18)))
    }

    private var firPlaybackSoakManualSettings: some View {
        HStack(spacing: 12) {
            if firPlaybackSoakSeconds == 0 {
                Stepper(
                    L("自訂 \(firPlaybackCustomSoakSeconds) 秒", "Custom \(firPlaybackCustomSoakSeconds) s"),
                    value: $firPlaybackCustomSoakSeconds,
                    in: 10...10_800,
                    step: 10
                )
                .frame(width: 210)
            }
            Picker(
                L("下次 Buffer", "Next Buffer"),
                selection: Binding(
                    get: { router.configuration.bufferFrameSize },
                    set: { router.setBufferFrames($0) }
                )
            ) {
                ForEach([64, 128, 256, 512, 1_024], id: \.self) {
                    Text("\($0) frames").tag($0)
                }
            }
            .frame(width: 190)
            .disabled(router.topologyLocked)
            Text(soakBufferHelpText)
                .font(.interfaceCaption2)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .font(.interfaceCaption)
        .padding(7)
        .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
    }

    private var soakBufferHelpText: String {
        router.topologyLocked
            ? L("Buffer 只能在停止 Router 後修改。", "Buffer size can only be changed while the Router is stopped.")
            : L("變更後需重跑相同設定的 admission、Stage，再開始 Soak。", "After changing, re-run admission and Stage with the matching settings before starting Soak.")
    }

    private func gateBadge(_ title: String, passed: Bool) -> some View {
        Label(title, systemImage: passed ? "checkmark.circle.fill" : "circle")
            .font(.interfaceCaption2.weight(.semibold))
            .foregroundStyle(passed ? .green : .secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background((passed ? Color.green : Color.secondary).opacity(0.08), in: Capsule())
    }

    private func runSummedHeadroomAnalysis(plan: FIRBankPlan) {
        let assets = validatedFIRAssetsByFilterID
        let configuration = router.configuration
        let devices = router.catalog.devices
        firSummedHeadroomIsRunning = true
        firSummedHeadroomReport = nil
        firSummedHeadroomPlan = nil
        firSummedHeadroomError = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    return (
                        Optional(try FIRPlaybackDeploymentBuilder.summedHeadroomReport(
                            plan: plan,
                            validatedAssets: assets,
                            configuration: configuration,
                            devices: devices
                        )),
                        nil as String?
                    )
                } catch {
                    return (nil, error.localizedDescription)
                }
            }.value
            firSummedHeadroomReport = result.0
            firSummedHeadroomPlan = result.0 == nil ? nil : plan
            firSummedHeadroomError = result.1
            firSummedHeadroomIsRunning = false
        }
    }

    private func headroomDBText(_ linear: Double) -> String {
        guard linear.isFinite else { return "invalid" }
        guard linear > 0 else { return "−∞ dB" }
        return String(format: "%+.2f dB", 20 * log10(linear))
    }

    private func stageFIRPlayback(plan: FIRBankPlan) {
        do {
            let deployment = try makeFIRPlaybackDeployment(plan: plan)
            try router.controller.stageFIRPlayback(deployment)
            firPlaybackStagedID = deployment.id
            firPlaybackABModeRaw = FIRPlaybackABMode.dry.rawValue
            firPlaybackMessage = L(
                "已 Stage \(deployment.lanes.count) lanes；啟動後先在 B（無 FIR）邊界，確認穩定後再切到 A。",
                "Staged \(deployment.lanes.count) lanes; playback starts at the B (No FIR) boundary—confirm stability before switching to A."
            )
        } catch {
            firPlaybackMessage = L(
                "Stage 已拒絕：\(error.localizedDescription)",
                "Stage rejected: \(error.localizedDescription)"
            )
        }
    }

    private func makeFIRPlaybackDeployment(plan: FIRBankPlan) throws -> FIRPlaybackDeployment {
        guard let evidence = firAdmissionEvidence else {
            throw FIRPlaybackDeploymentError.evidenceInvalid
        }
        return try FIRPlaybackDeploymentBuilder.build(
            plan: plan,
            validatedAssets: validatedFIRAssetsByFilterID,
            evidence: evidence,
            configuration: router.configuration,
            devices: router.catalog.devices
        )
    }

    private func liveHotSwapFIRPlayback(plan: FIRBankPlan) {
        do {
            let deployment = try makeFIRPlaybackDeployment(plan: plan)
            try router.controller.hotSwapFIRPlayback(
                deployment,
                rampMilliseconds: Double(firPlaybackHotSwapMilliseconds)
            )
            firPlaybackMessage = L(
                "新 FIR bank 已發布：先預熱，再以 \(firPlaybackHotSwapMilliseconds) ms 逐 sample crossfade。",
                "New FIR bank published: warming up first, then per-sample crossfading over \(firPlaybackHotSwapMilliseconds) ms."
            )
            firPlaybackHotSwapDiagnostics = router.controller.playbackFIRHotSwapDiagnostics
        } catch {
            firPlaybackMessage = L(
                "Live hot-swap 已拒絕：\(error.localizedDescription)",
                "Live hot-swap rejected: \(error.localizedDescription)"
            )
        }
    }

    private func rollbackFIRPlayback() {
        _ = requestFIRPlaybackRollback()
    }

    @discardableResult
    private func requestFIRPlaybackRollback() -> Bool {
        do {
            try router.controller.rollbackFIRPlayback(
                rampMilliseconds: Double(firPlaybackHotSwapMilliseconds)
            )
            firPlaybackMessage = L(
                "正在預熱並 rollback 至上一個 FIR bank。",
                "Warming up and rolling back to the previous FIR bank."
            )
            firPlaybackHotSwapDiagnostics = router.controller.playbackFIRHotSwapDiagnostics
            return true
        } catch {
            firPlaybackMessage = L(
                "Rollback 已拒絕：\(error.localizedDescription)",
                "Rollback rejected: \(error.localizedDescription)"
            )
            return false
        }
    }

    private var firPlaybackABMode: FIRPlaybackABMode {
        let stored = FIRPlaybackABMode(rawValue: firPlaybackABModeRaw) ?? .dry
        guard stored == .comparisonFIR, !firPlaybackComparisonBankIsActive else {
            return stored
        }
        // The comparison-bank flag is intentionally transient: the internal
        // rollback bank is not guaranteed to survive a relaunch. If an old
        // preference says "comparison" but this view has not activated that
        // bank in the current run, reflect the actual wet/dry state instead.
        return router.controller.playbackFIRDiagnostics.targetWetMix >= 0.5
            ? .fir
            : .dry
    }

    private var firPlaybackABStatusTitle: String {
        switch firPlaybackABMode {
        case .fir:
            return L("目前播放 A · 主要 FIR", "Playing A · Primary FIR")
        case .dry:
            return L("目前播放 B · 無 FIR", "Playing B · No FIR")
        case .comparisonFIR:
            return L("目前播放 B · 對照 FIR", "Playing B · Reference FIR")
        }
    }

    private var firPlaybackABStatusColor: Color {
        firPlaybackABMode == .fir ? .green : .cyan
    }

    private var firPlaybackABStatusBadge: some View {
        let isPrimary = firPlaybackABMode == .fir
        return HStack(spacing: 8) {
            Text(isPrimary ? "A" : "B")
                .font(.system(size: 21, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 36, height: 31)
                .background(
                    firPlaybackABStatusColor,
                    in: RoundedRectangle(cornerRadius: 8)
                )
            VStack(alignment: .leading, spacing: 1) {
                Text(firPlaybackABStatusTitle)
                    .font(.interfaceCaption.weight(.bold))
                Text(firPlaybackABMode.detail)
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            firPlaybackABStatusColor.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 9)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(firPlaybackABStatusColor.opacity(0.35))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(firPlaybackABStatusTitle)
    }

    private var firPlaybackBChoice: FIRPlaybackABMode {
        switch FIRPlaybackABMode(rawValue: firPlaybackBChoiceRaw) {
        case .comparisonFIR where firPlaybackComparisonBankIsActive:
            return .comparisonFIR
        default:
            return .dry
        }
    }

    private func setFIRPlaybackABMode(_ mode: FIRPlaybackABMode) {
        guard router.state.isRunning,
              router.controller.playbackFIRDiagnostics.installed else {
            if mode == .fir || mode == .dry {
                firPlaybackABModeRaw = mode.rawValue
            }
            return
        }
        guard !firPlaybackSoakMonitor.isRunning else { return }
        switch mode {
        case .fir:
            if let reason = firPlaybackCallbackMismatch() {
                firPlaybackMessage = reason
                return
            }
            if firPlaybackComparisonBankIsActive {
                guard requestFIRPlaybackRollback() else { return }
                firPlaybackComparisonBankIsActive = false
            }
            firPlaybackABModeRaw = FIRPlaybackABMode.fir.rawValue
            router.controller.setPlaybackFIRWetMix(1, rampMilliseconds: 50)
            firPlaybackDiagnostics = router.controller.playbackFIRDiagnostics
            firPlaybackMessage = L(
                "A（目前主要 FIR）正以 50 ms ramp 開啟；已使用等響度 reference。",
                "Engaging A (Primary FIR) with a 50 ms ramp; equal-loudness reference active."
            )
        case .dry:
            guard !firPlaybackComparisonBankIsActive else {
                firPlaybackMessage = L(
                    "目前正在聽 B 對照 FIR；請先切回 A，再選 B 的無 FIR 對照。",
                    "Currently auditioning B Reference FIR; switch back to A before selecting B (No FIR)."
                )
                return
            }
            firPlaybackBChoiceRaw = FIRPlaybackABMode.dry.rawValue
            firPlaybackABModeRaw = FIRPlaybackABMode.dry.rawValue
            router.controller.setPlaybackFIRWetMix(0, rampMilliseconds: 50)
            firPlaybackDiagnostics = router.controller.playbackFIRDiagnostics
            firPlaybackMessage = L(
                "B（無 FIR）正以 50 ms ramp 切換；仍保留 FIR latency 與等響度 reference。",
                "Switching to B (No FIR) with a 50 ms ramp; FIR latency and equal-loudness reference are preserved."
            )
        case .comparisonFIR:
            let hotSwap = router.controller.playbackFIRHotSwapDiagnostics
            guard hotSwap.rollbackBankAvailable, !firPlaybackComparisonBankIsActive else {
                firPlaybackMessage = L(
                    "目前沒有可用的上一個 FIR bank 對照。",
                    "No previous FIR bank is currently available for comparison."
                )
                return
            }
            guard requestFIRPlaybackRollback() else { return }
            firPlaybackBChoiceRaw = FIRPlaybackABMode.comparisonFIR.rawValue
            firPlaybackABModeRaw = FIRPlaybackABMode.comparisonFIR.rawValue
            firPlaybackComparisonBankIsActive = true
            firPlaybackMessage = L(
                "B（上一個 FIR bank）正在以安全 crossfade 切換；A 仍保留為主要 FIR。",
                "Safely crossfading to B (previous FIR bank); A remains the primary FIR."
            )
        }
    }

    private func setFIRPlaybackBChoice(_ choice: FIRPlaybackABMode) {
        guard choice == .dry || choice == .comparisonFIR else { return }
        setFIRPlaybackABMode(choice)
    }

    /// UI text only. The actual FFT/median calculation is done once while a
    /// deployment is built; it must not run from a SwiftUI body refresh.
    private func firABLevelMatchSummary(plan: FIRBankPlan) -> String? {
        guard plan.lanes.contains(where: { $0.mode == .correction }) else {
            return plan.lanes.isEmpty ? nil : "delta lanes · 0 dB"
        }
        let values = router.controller.stagedFIRPlaybackDeployment?.lanes
            .filter { $0.lane.mode == .correction }
            .map(\.dryReferenceGainDB) ?? []
        if let minimum = values.min(), let maximum = values.max() {
            return String(
                format: L("B reference %.2f…%.2f dB（各 lane FIR median + trim）", "B reference %.2f…%.2f dB (per-lane FIR median + trim)"),
                minimum,
                maximum
            )
        }
        return String(
            format: L("各 lane FIR median + common trim %+.2f dB", "Per-lane FIR median + common trim %+.2f dB"),
            plan.headroomPolicy.inputTrimDB
        )
    }

    private func firABLevelMatchBand(plan: FIRBankPlan) -> ClosedRange<Double> {
        let role = plan.lanes.first(where: { $0.mode == .correction })?.role
            ?? .fullRangeOther
        let band = role.measurementSweepBand(sampleRate: plan.sampleRate)
        return band.startFrequencyHz...band.endFrequencyHz
    }

    private func firPlaybackCallbackMismatch() -> String? {
        guard let frames = observedFIRCallbackFrames(),
              let qualified = router.controller.stagedFIRPlaybackDeployment?.qualifiedCallbackFrames,
              frames != qualified else { return nil }
        return L(
            "FIR 接入已拒絕：實際回呼 \(frames) frames，與驗證的 \(qualified) frames 不相符。",
            "FIR engagement rejected: observed callback is \(frames) frames, which does not match the verified \(qualified) frames."
        )
    }

    private func setFIRPlaybackRoutingEnabled(_ enabled: Bool, plan: FIRBankPlan) {
        guard !firPlaybackSoakMonitor.isRunning else { return }
        let current = router.controller.playbackFIRDiagnostics
        if !enabled {
            firPlaybackABModeRaw = FIRPlaybackABMode.dry.rawValue
            router.controller.setPlaybackFIRWetMix(0, rampMilliseconds: 0)
            firPlaybackDiagnostics = router.controller.playbackFIRDiagnostics
            firPlaybackMessage = L(
                "FIR Routing 已關閉；已切到 B（無 FIR）的 latency-matched 等響度 dry。",
                "FIR Routing turned off; switched to B (No FIR) latency-matched equal-loudness dry."
            )
            return
        }
        if current.installed {
            guard current.automaticDryFallbackCount == 0 else {
                firPlaybackMessage = L(
                    "單鍵重新 Engage 已拒絕：曾發生 automatic dry fallback；請先檢查 headroom，再由進階控制手動 Engage。",
                    "One-click re-engage rejected: an automatic dry fallback occurred; inspect headroom first, then manually Engage from Advanced controls."
                )
                return
            }
            setFIRPlaybackABMode(.fir)
            return
        }

        if router.state.isRunning {
            router.stop()
        }
        if firPlaybackStagedID == nil {
            stageFIRPlayback(plan: plan)
            guard firPlaybackStagedID != nil else { return }
        }
        router.startOrStop()
        guard router.state.isRunning else {
            firPlaybackMessage = L(
                "FIR Routing 自動啟動失敗：\(router.state.label)",
                "FIR Routing auto-start failed: \(router.state.label)"
            )
            return
        }
        let installed = router.controller.playbackFIRDiagnostics
        guard installed.installed else {
            firPlaybackMessage = L(
                "Router 已啟動，但 staged FIR boundary 沒有安裝；已保持原始播放。",
                "Router started, but the staged FIR boundary was not installed; original playback was kept."
            )
            return
        }
        if let reason = firPlaybackCallbackMismatch() {
            firPlaybackMessage = reason
            return
        }
        firPlaybackComparisonBankIsActive = false
        firPlaybackABModeRaw = FIRPlaybackABMode.fir.rawValue
        router.controller.setPlaybackFIRWetMix(1, rampMilliseconds: 50)
        firPlaybackDiagnostics = router.controller.playbackFIRDiagnostics
        firPlaybackMessage = L(
            "已完成 Stage／Restart，已切到 A（主要 FIR）並以 50 ms ramp 開啟。",
            "Completed Stage / Restart; switched to A (Primary FIR) with a 50 ms ramp."
        )
    }

    private func firBankEndpointLabel(_ binding: PhysicalSpeakerEndpointBinding) -> String {
        let deviceName = outputDevices.first(where: { $0.uid == binding.deviceUID })?.name
            ?? binding.deviceUID
        return "\(deviceName) · Out \(binding.channel)"
    }

    private func refreshFIRCoefficientAssets() {
        guard !firAssetValidationIsRunning else { return }
        let filters = calibration.workspace.firFilters
        let assets = calibration.workspace.profiles.flatMap(\.assets)
        let directory = CalibrationConfigurationStore().assetsDirectoryURL
        firAssetValidationIsRunning = true
        Task {
            let validations = await Task.detached(priority: .utility) {
                FIRCoefficientAssetCatalog.validate(
                    filters: filters,
                    calibrationAssets: assets,
                    assetsDirectoryURL: directory
                )
            }.value
            firAssetValidations = validations
            if router.state == .stopped,
               singlePointPlaybackFilterID == nil,
               let filter = latestEligibleSinglePointPlaybackFilter(
                   validatedFilterIDs: Set(validations.filter(\.isValid).map(\.filterID))
               ) {
                singlePointPlaybackFilterID = filter.id
                useSynchronousDRCPlaybackPlan = false
                selectedSynchronousDRCPlaybackPlan = nil
                firBankInputTrimDB = min(
                    firBankInputTrimDB,
                    filter.minimumPhaseDesign?.requiredInputTrimDB ?? 0
                )
                firBankMaximumBoostDB = max(
                    firBankMaximumBoostDB,
                    filter.minimumPhaseDesign?.maximumRealizedBoostDB ?? 0
                )
                firPlaybackMessage = L(
                    "已自動選取最新相容單點 FIR \(filter.id.rawValue.prefix(8))；尚未 Stage 或播放。",
                    "Auto-selected latest compatible single-point FIR \(filter.id.rawValue.prefix(8)); not yet staged or playing."
                )
            }
            restoreCompatibleFIRAdmissionEvidence()
            firAssetValidationIsRunning = false
        }
    }

    private func restoreCompatibleFIRAdmissionEvidence() {
        let plan = selectedPlaybackFIRBankPlan
        guard plan.canLoad, !plan.lanes.isEmpty else { return }
        guard let restored = FIRAdmissionEvidenceStore().latestCompatible(
            sampleRate: router.configuration.sampleRate,
            callbackFrames: router.configuration.bufferFrameSize,
            outputDeviceUIDs: router.configuration.selectedOutputDeviceUIDs,
            laneCount: plan.lanes.count,
            tapCount: plan.maximumTapCount,
            partitionSize: plan.partitionSize,
            observedCallbackFrames: observedFIRCallbackFrames()
        ) else {
            firAdmissionEvidence = nil
            firAdmissionEvidenceURL = nil
            firPlaybackMessage = L(
                "目前硬體／取樣率／buffer／FIR workload 沒有相容 IOProc 證據；只有條件改變時需要重測。",
                "No compatible IOProc evidence for the current hardware, sample rate, buffer size, and FIR workload; re-measurement is only needed when conditions change."
            )
            return
        }
        firAdmissionEvidence = restored.evidence
        firAdmissionEvidenceURL = restored.fileURL
        firPlaybackMessage = L(
            "已自動載入相容 IOProc 證據；可直接開啟 FIR Routing，自動 Stage／Restart／Engage。",
            "Auto-loaded compatible IOProc evidence; you can enable FIR Routing directly to auto-Stage / Restart / Engage."
        )
    }

    private func installFIRValidationFixtures() {
        do {
            let count = try calibration.installFIRValidationFixtures(
                allowedOutputDeviceUIDs: Set(router.configuration.selectedOutputDeviceUIDs),
                sampleRate: router.configuration.sampleRate
            )
            guard count > 0 else {
                firValidationFixtureMessage = L(
                    "所有已指派輸出已有真正 correction filter，不需要 fixture。",
                    "All assigned outputs already have real correction filters; no fixtures needed."
                )
                return
            }
            try router.controller.clearStagedFIRPlayback()
            firPlaybackStagedID = nil
            firBankInputTrimDB = 0
            firBankMaximumBoostDB = 0
            invalidateFIRAdmissionChain()
            refreshFIRCoefficientAssets()
            firValidationFixtureMessage = L(
                "已建立 \(count) 條 unity fixture；請等待 asset verification 後重新跑 admission chain。",
                "Created \(count) unity fixture(s); wait for asset verification, then re-run the admission chain."
            )
        } catch {
            firValidationFixtureMessage = L(
                "Fixture 建立失敗：\(error.localizedDescription)",
                "Failed to create fixtures: \(error.localizedDescription)"
            )
        }
    }

    private func removeFIRValidationFixtures() {
        do {
            let count = try calibration.removeFIRValidationFixtures()
            guard count > 0 else { return }
            try router.controller.clearStagedFIRPlayback()
            firPlaybackStagedID = nil
            invalidateFIRAdmissionChain()
            refreshFIRCoefficientAssets()
            firValidationFixtureMessage = L(
                "已移除 \(count) 條 validation fixture 與對應 binary assets。",
                "Removed \(count) validation fixture(s) and their binary assets."
            )
        } catch {
            firValidationFixtureMessage = L(
                "Fixture 移除失敗：\(error.localizedDescription)",
                "Failed to remove fixtures: \(error.localizedDescription)"
            )
        }
    }

    private func invalidateFIRAdmissionChain() {
        firBankActivationReport = nil
        firBankCostReport = nil
        firComplexMACABReport = nil
        firShadowProbeSnapshot = nil
        firAdmissionEvidence = nil
        firAdmissionEvidenceURL = nil
        firShadowProbeMessage = L(
            "FIR assets 已變更；請重新執行 Activation、Bank Cost、A/B 與 scalar Shadow Probe。",
            "FIR assets changed; re-run Activation, Bank Cost, A/B, and scalar Shadow Probe."
        )
        firPlaybackMessage = L(
            "FIR assets 已變更，既有 Stage 已清除。",
            "FIR assets changed; existing Stage cleared."
        )
    }

    private func selectSynchronousDRCPlaybackPlan(_ enabled: Bool) {
        guard router.state == .stopped,
              firBankSession.state != .running,
              !firPlaybackSoakMonitor.isRunning else {
            firPlaybackMessage = L(
                "切換 FIR plan 已拒絕：請先停止 Router、Bank lab 與 Soak。",
                "FIR plan switch rejected: stop the Router, Bank Lab, and Soak first."
            )
            return
        }
        if enabled && currentSynchronousPlaybackFIRBankPlan == nil {
            firPlaybackMessage = L(
                "0.12 同步 plan 尚未通過，不能交給 Playback Boundary。",
                "0.12 synchronous plan has not passed yet and cannot be sent to Playback Boundary."
            )
            return
        }
        do {
            try router.controller.clearStagedFIRPlayback()
            firPlaybackStagedID = nil
            useSynchronousDRCPlaybackPlan = enabled
            selectedSynchronousDRCPlaybackPlan = enabled
                ? currentSynchronousPlaybackFIRBankPlan : nil
            if enabled { singlePointPlaybackFilterID = nil }
            invalidateFIRAdmissionChain()
            restoreCompatibleFIRAdmissionEvidence()
            firPlaybackMessage = enabled
                ? (firAdmissionEvidence?.admitted == true
                    ? L("已選取 0.12 同步 plan，並恢復相容 IOProc 證據；可直接開啟 FIR Routing。", "Selected 0.12 synchronous plan and restored compatible IOProc evidence; ready to enable FIR Routing.")
                    : L("已選取 0.12 同步 plan；目前條件沒有可重用的 IOProc 證據。", "Selected 0.12 synchronous plan; no reusable IOProc evidence for current conditions."))
                : (firAdmissionEvidence?.admitted == true
                    ? L("已改回一般 FIR plan，並恢復相容 IOProc 證據。", "Reverted to general FIR plan and restored compatible IOProc evidence.")
                    : L("已改回一般 FIR plan；目前條件沒有可重用的 IOProc 證據。", "Reverted to general FIR plan; no reusable IOProc evidence for current conditions."))
        } catch {
            firPlaybackMessage = L(
                "切換 plan 失敗：\(error.localizedDescription)",
                "Failed to switch plan: \(error.localizedDescription)"
            )
        }
    }

    private func runFIRBankActivationValidation() {
        guard !firBankActivationValidationIsRunning,
              let plan = firBankSession.activePlan else { return }
        let assets = validatedFIRAssetsByFilterID
        firBankActivationValidationIsRunning = true
        firBankActivationReport = nil
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                FIRBankActivationValidator.validate(plan: plan, validatedAssets: assets)
            }.value
            firBankActivationReport = report
            if let report {
                firBankActivationHistory.insert(report, at: 0)
                if firBankActivationHistory.count > 5 {
                    firBankActivationHistory.removeLast(firBankActivationHistory.count - 5)
                }
            }
            firBankActivationValidationIsRunning = false
        }
    }

    private func observedFIRCallbackFrames() -> Int? {
        guard case let .running(rate, requestedFrames) = router.state,
              rate == router.configuration.sampleRate,
              requestedFrames == router.configuration.bufferFrameSize,
              !router.calibrationAudioActive,
              let frames = router.controller.outputDiagnostics?.lastFrameCount,
              frames > 0 else { return nil }
        return Int(frames)
    }

    private func runFIRBankRealtimeCostBenchmark(plan: FIRBankPlan) {
        guard !firBankCostIsRunning, !plan.lanes.isEmpty else { return }
        let sampleRate = router.configuration.sampleRate
        guard let callbackFrames = observedFIRCallbackFrames() else { return }
        let laneCount = plan.lanes.count
        let seconds = Double(firBankCostSeconds)
        firBankCostIsRunning = true
        firBankCostReport = nil
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                FIRBankRealtimeCostBenchmark.run(
                    sampleRate: sampleRate,
                    callbackFrames: callbackFrames,
                    laneCount: laneCount,
                    simulatedDurationSeconds: seconds,
                    tapCount: plan.maximumTapCount,
                    partitionSize: plan.partitionSize
                )
            }.value
            firBankCostReport = report
            if let report {
                firBankCostHistory.insert(report, at: 0)
                if firBankCostHistory.count > 5 {
                    firBankCostHistory.removeLast(firBankCostHistory.count - 5)
                }
            }
            firBankCostIsRunning = false
            if report != nil { showFIRBankCostDetails = true }
        }
    }

    private func runFIRComplexMACABBenchmark(plan: FIRBankPlan) {
        guard !firComplexMACABIsRunning else { return }
        let sampleRate = router.configuration.sampleRate
        guard let callbackFrames = observedFIRCallbackFrames() else { return }
        let seconds = Double(firBankCostSeconds)
        firComplexMACABIsRunning = true
        firComplexMACABReport = nil
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                FIRComplexMACABBenchmark.run(
                    sampleRate: sampleRate,
                    callbackFrames: callbackFrames,
                    simulatedDurationSeconds: seconds,
                    tapCount: plan.maximumTapCount,
                    partitionSize: plan.partitionSize
                )
            }.value
            firComplexMACABReport = report
            firComplexMACABIsRunning = false
            if firBankCostReport != nil { showFIRBankCostDetails = true }
        }
    }

    private func runFIRShadowIOProcProbe() {
        guard !firShadowProbeIsRunning,
              router.state.isRunning,
              let offlineAB = firComplexMACABReport,
              let offlineBankCost = firBankCostReport,
              let callbackFrames = observedFIRCallbackFrames() else { return }
        let configuration = router.configuration
        guard offlineAB.callbackFrames == callbackFrames,
              offlineBankCost.callbackFrames == callbackFrames else {
            firShadowProbeMessage = L(
                "目前實際回呼 \(callbackFrames) frames。請重跑 Bank Cost 與 A/B，使兩份報告使用相同回呼大小。",
                "Observed callback is \(callbackFrames) frames. Re-run Bank Cost and A/B so both reports use the same callback size."
            )
            firPlaybackMessage = firShadowProbeMessage
            return
        }
        let callbacksPerSecond = router.configuration.sampleRate
            / Double(callbackFrames)
        let targetCallbacks = min(
            8_192,
            max(32, Int((callbacksPerSecond * Double(firBankCostSeconds)).rounded()))
        )
        guard router.controller.startShadowIOProcProbe(
            backend: firShadowProbeBackend,
            targetCallbackCount: targetCallbacks
        ) else {
            firShadowProbeMessage = router.controller.playbackFIRDiagnostics.installed
                ? L("無法啟動：目前已安裝播放 FIR Bank。停止 Router、清除 Stage，重新啟動後再測。", "Cannot start: playback FIR Bank is currently installed. Stop the Router, clear Stage, and restart before testing.")
                : L("主輸出無法啟動 Shadow Probe。請確認 Router 正常運作後再試。", "Could not start Shadow Probe on the primary output. Verify the Router is running normally and try again.")
            firPlaybackMessage = firShadowProbeMessage
            return
        }
        firShadowProbeIsRunning = true
        firShadowProbeSnapshot = router.controller.shadowIOProcProbeSnapshot
        firAdmissionEvidence = nil
        firAdmissionEvidenceURL = nil
        firShadowProbeMessage = L(
            "真實 IOProc shadow workload 執行中；音訊輸出資料不會被替換。",
            "Running real IOProc shadow workload; output audio data is untouched."
        )
        Task {
            for _ in 0..<600 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let snapshot = router.controller.shadowIOProcProbeSnapshot else {
                    firShadowProbeMessage = L("Router 已停止，probe 沒有完成。", "Router stopped before the probe finished.")
                    firShadowProbeIsRunning = false
                    return
                }
                firShadowProbeSnapshot = snapshot
                if snapshot.state == .complete {
                    guard configuration.bufferFrameSize == router.configuration.bufferFrameSize,
                          configuration.sampleRate == router.configuration.sampleRate,
                          configuration.selectedOutputDeviceUIDs == router.configuration.selectedOutputDeviceUIDs,
                          !router.calibrationAudioActive else {
                        firShadowProbeMessage = L(
                            "Router 設定或量測模式已變更，請在正常播放模式重跑驗證。",
                            "Router settings or measurement mode changed; re-run verification in normal playback mode."
                        )
                        firPlaybackMessage = firShadowProbeMessage
                        firShadowProbeIsRunning = false
                        return
                    }
                    saveFIRAdmissionEvidence(snapshot, configuration: configuration,
                                             offlineAB: offlineAB, offlineBankCost: offlineBankCost)
                    firShadowProbeIsRunning = false
                    showFIRBankCostDetails = true
                    return
                }
            }
            firShadowProbeMessage = L("等待 probe 完成逾時；請停止 Router 後重試。", "Timed out waiting for probe completion; stop the Router and try again.")
            firShadowProbeIsRunning = false
        }
    }

    private func saveFIRAdmissionEvidence(
        _ snapshot: FIRShadowIOProcProbeSnapshot,
        configuration: RouterConfiguration,
        offlineAB: FIRComplexMACABReport,
        offlineBankCost: FIRBankRealtimeCostReport
    ) {
        let info = Bundle.main.infoDictionary
        do {
            let saved = try FIRAdmissionEvidenceStore().makeAndSave(
                snapshot: snapshot,
                appVersion: info?["CFBundleShortVersionString"] as? String ?? "0.14.0",
                appBuild: info?["CFBundleVersion"] as? String ?? "121",
                outputDeviceUIDs: configuration.selectedOutputDeviceUIDs,
                offlineAB: offlineAB,
                offlineBankCost: offlineBankCost,
                requestedBufferFrames: configuration.bufferFrameSize
            )
            firAdmissionEvidence = saved.evidence
            firAdmissionEvidenceURL = saved.fileURL
            if saved.evidence.admitted {
                firShadowProbeMessage = L(
                    "Shadow IOProc admission PASS · 設定 \(configuration.bufferFrameSize) · 回呼 \(snapshot.lastFrameCount) · partition \(saved.evidence.qualifiedPartitionSize) frames",
                    "Shadow IOProc admission PASS · buffer \(configuration.bufferFrameSize) · callback \(snapshot.lastFrameCount) · partition \(saved.evidence.qualifiedPartitionSize) frames"
                )
            } else {
                let failures = FIRAdmissionEvidenceStore.admissionFailures(
                    snapshot: snapshot, offlineAB: offlineAB, offlineBankCost: offlineBankCost)
                firShadowProbeMessage = "Shadow IOProc admission FAIL · " + failures.joined(separator: L("。", ". "))
            }
            firPlaybackMessage = firShadowProbeMessage
        } catch {
            firShadowProbeMessage = L(
                "Probe 已完成，但 evidence 寫入失敗：\(error.localizedDescription)",
                "Probe completed, but writing evidence failed: \(error.localizedDescription)"
            )
        }
    }

    private func labResult(_ title: String, value: String, passed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(passed ? .green : .red)
                .font(.interfaceCaption.weight(.bold))
            Text(value).font(.interfaceCaption.monospacedDigit())
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((passed ? Color.green : Color.red).opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private func metric(_ title: String, _ value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).foregroundStyle(.cyan)
            Text(value).font(.interfaceTitle3.monospacedDigit().weight(.bold))
            Text(title).font(.interfaceCaption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var speakers: some View {
        GroupBox(L("實體喇叭與指派裝置", "Physical Speakers & Assigned Devices")) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(L("只顯示已指定角色與裝置的輸出聲道", "Show only output channels with an assigned role and device"))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle(L("顯示未指派", "Show Unassigned"), isOn: $showUnassignedSpeakers)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                }
                .padding(.bottom, 8)
                ForEach(visibleSpeakers) { speaker in
                    speakerRow(speaker)
                    if speaker.id != visibleSpeakers.last?.id { Divider() }
                }
                if visibleSpeakers.isEmpty {
                    empty(calibration.workspace.physicalSpeakers.isEmpty
                        ? L("先在 Matrix 選擇輸出並同步 Calibration，系統才會建立實體喇叭身分。", "Select outputs in Matrix and sync Calibration first so physical speaker identities can be created.")
                        : L("目前沒有已指派角色與裝置的輸出；開啟「顯示未指派」後即可設定。", "No outputs currently have both a role and device assigned; enable \"Show Unassigned\" to configure them."))
                }
            }
            .padding(8)
        }
    }

    private func speakerRow(_ speaker: PhysicalSpeaker) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: endpointIsAvailable(speaker) ? "hifispeaker.fill" : "hifispeaker.slash")
                    .foregroundStyle(endpointIsAvailable(speaker) ? .green : .orange)
                    .frame(width: 24)
                TextField(L("喇叭名稱", "Speaker Name"), text: speakerNameBinding(speaker.id))
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 200, maxWidth: 280)
                Picker(L("角色", "Role"), selection: speakerRoleBinding(speaker.id)) {
                    ForEach(CalibrationChannelRole.allCases) { role in
                        Text(role.shortLabel).tag(role)
                    }
                }
                .frame(width: 125)
                Picker(L("指派裝置", "Assigned Device"), selection: speakerDeviceBinding(speaker.id)) {
                    Text(L("未指派", "Unassigned")).tag(Optional<String>.none)
                    ForEach(deviceAssignmentOptions(for: speaker)) { device in
                        Text(device.name).tag(Optional(device.uid))
                    }
                }
                .frame(maxWidth: 260)
                if let device = assignedDevice(speaker) {
                    Picker(L("輸出聲道", "Output Channel"), selection: speakerChannelBinding(speaker.id)) {
                        ForEach(1...device.outputChannelCount, id: \.self) { channel in
                            Text("Out \(channel)").tag(channel)
                        }
                    }
                    .frame(width: 115)
                }
                Spacer()
                Text(endpointIsAvailable(speaker) ? L("可用", "Available") : (speaker.endpointBinding == nil ? L("未指派", "Unassigned") : L("離線", "Offline")))
                    .font(.interfaceCaption.weight(.bold))
                    .foregroundStyle(endpointIsAvailable(speaker) ? .green : .orange)
            }

            DisclosureGroup(L("技術資訊", "Technical Info")) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow {
                        Text("Stable Speaker ID").foregroundStyle(.secondary)
                        Text(speaker.id.rawValue).font(.interfaceCaption.monospaced()).textSelection(.enabled)
                    }
                    GridRow {
                        Text("Core Audio UID").foregroundStyle(.secondary)
                        Text(speaker.endpointBinding?.deviceUID ?? "—")
                            .font(.interfaceCaption.monospaced())
                            .textSelection(.enabled)
                    }
                    GridRow {
                        Text("Endpoint Channel").foregroundStyle(.secondary)
                        Text(speaker.endpointBinding.map { "\($0.channel)" } ?? "—")
                            .font(.interfaceCaption.monospacedDigit())
                    }
                }
                .font(.interfaceCaption)
                .padding(.top, 5)
                .padding(.leading, 36)
            }
        }
        .padding(.vertical, 9)
    }

    private var positions: some View {
        GroupBox(L("量測位置與 Listener Pose", "Measurement Positions & Listener Pose")) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(calibration.workspace.measurementPositions) { position in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            Image(systemName: position.kind == .mainListeningPosition ? "person.crop.circle.fill" : "mappin.circle")
                                .foregroundStyle(position.kind == .mainListeningPosition ? .cyan : .secondary)
                            TextField(L("位置名稱", "Position Name"), text: positionNameBinding(position.id))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 220)
                            Picker(L("種類", "Kind"), selection: positionKindBinding(position.id)) {
                                Text("MLP").tag(MeasurementPositionKind.mainListeningPosition)
                                Text("Secondary").tag(MeasurementPositionKind.secondary)
                                Text("Validation").tag(MeasurementPositionKind.validation)
                            }
                            .frame(width: 150)
                            Spacer()
                            if position.listenerPose == nil {
                                Text(L("尚未設定 XYZ；目前不參與 DSP", "XYZ not set; currently unused by DSP"))
                                    .font(.interfaceCaption)
                                    .foregroundStyle(.secondary)
                                Button(L("加入 Pose", "Add Pose")) { setPose(.init(), positionID: position.id) }
                            } else {
                                Button(L("清除 Pose", "Clear Pose")) { setPose(nil, positionID: position.id) }
                            }
                        }
                        if position.listenerPose != nil {
                            HStack(spacing: 10) {
                                poseField("X", unit: "m", positionID: position.id, keyPath: \.position.x)
                                poseField("Y", unit: "m", positionID: position.id, keyPath: \.position.y)
                                poseField("Z", unit: "m", positionID: position.id, keyPath: \.position.z)
                                poseField("Yaw", unit: "°", positionID: position.id, keyPath: \.yawDegrees)
                                poseField("Pitch", unit: "°", positionID: position.id, keyPath: \.pitchDegrees)
                                poseField("Roll", unit: "°", positionID: position.id, keyPath: \.rollDegrees)
                                Spacer()
                            }
                            .padding(.leading, 34)
                        }
                    }
                    Divider()
                }
                Button { calibration.addMeasurementPosition() } label: {
                    Label(L("新增量測位置", "Add Measurement Position"), systemImage: "plus")
                }
                .buttonStyle(.bordered)
            }
            .padding(8)
        }
    }

    private var activeMultiPositionCampaigns: [MultiPositionCaptureCampaign] {
        calibration.workspace.multiPositionCaptureCampaigns
            .filter { $0.profileID == calibration.activeProfile.id }
            .filter { campaign in
                switch workflowScope {
                case .singlePoint:
                    return campaign.preset == .one
                case .laboratory:
                    return true
                }
            }
            .sorted { $0.modifiedAt > $1.modifiedAt }
    }

    private var selectedMultiPositionCampaign: MultiPositionCaptureCampaign? {
        if let id = selectedMultiPositionCampaignID,
           let selected = activeMultiPositionCampaigns.first(where: { $0.id == id }) {
            return selected
        }
        return activeMultiPositionCampaigns.first
    }

    private var multiPositionEligibleSpeakers: [PhysicalSpeaker] {
        let selectedDevices = Set(router.configuration.selectedOutputDeviceUIDs)
        return calibration.workspace.physicalSpeakers.filter { speaker in
            guard let endpoint = speaker.endpointBinding,
                  selectedDevices.contains(endpoint.deviceUID),
                  (speaker.role ?? .unassigned) != .unassigned,
                  let output = matrixOutputIndex(endpoint),
                  isMatrixOutputRouted(output) else { return false }
            return true
        }
        .sorted {
            let left = ($0.role ?? .unassigned).shortLabel
            let right = ($1.role ?? .unassigned).shortLabel
            return left == right ? $0.name < $1.name : left < right
        }
    }


    private var singlePointWorkflow: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("單點 DRC · 同一個 MLP，逐顆喇叭完成校正", "Single-Point DRC · Same MLP, Calibrate Speaker by Speaker"))
                .font(.interfaceTitle2.weight(.semibold))
            Text(L("單點不等於只測一次。每顆輸出需要同條件重複 Before；播放後再量兩次 After。所有聲音測試都必須由你按下開始，不會因切換步驟自動發聲。", "Single-point does not mean a single sweep. Each output needs repeated Before measurements under identical conditions, followed by two After measurements during playback. Every audio test starts only when you press Start—switching steps never emits sound."))
                .font(.interfaceCaption)
            Picker(L("步驟", "Step"), selection: $singlePointStep) {
                Text(L("1 量測／重複性", "1 Measure / Repeatability")).tag(1)
                Text(L("2 設計 FIR", "2 Design FIR")).tag(2)
                Text(L("3 播放／Soak", "3 Playback / Soak")).tag(3)
                Text(L("4 After 驗證", "4 After Verification")).tag(4)
            }.pickerStyle(.segmented)
            singlePointChannelOverview
            switch singlePointStep {
            case 1:
                singlePointCaptureControls
            case 2:
                Text(L("先選擇本單點 Campaign 的合格 session。初次建議全頻喇叭用 20–500 Hz、0 dB boost；LFE 20–120 Hz、SUB 15–200 Hz。可手動擴展，但需重新驗證。", "Select a qualified session from this single-point Campaign first. Starting defaults: 20–500 Hz and 0 dB boost for full-range speakers; 20–120 Hz for LFE; 15–200 Hz for SUB. You can widen manually, then re-verify."))
                    .font(.interfaceCaption).foregroundStyle(.secondary)
                Button(L("套用保守起始設定（依目前喇叭角色）", "Apply Conservative Defaults (by Current Speaker Role)")) {
                    resetMinimumPhaseSolverParameters()
                }
                minimumPhaseSolverLab
            case 3:
                Text(L("操作順序：選全部已設計聲道或單顆驗證 → 確認 Bank lanes → 完成 admission → 開啟 FIR Routing。全聲道模式會把每個 endpoint 最新的相容 FIR 放進同一個 bank；沒有 FIR 的輸出維持 latency-matched Dry。", "Order of operations: select all designed channels or a single speaker → confirm Bank lanes → complete admission → enable FIR Routing. All-channels mode puts the latest compatible FIR for each endpoint into one bank; outputs without a FIR remain latency-matched Dry."))
                    .font(.interfaceCaption).foregroundStyle(.orange)
                singlePointPlaybackSelection
                DisclosureGroup(L("進階：同步 plan admission 詳情", "Advanced: Synchronous Plan Admission Details")) {
                    synchronousDRCBankAdmissionLab
                }
                firPlaybackBoundary(plan: selectedPlaybackFIRBankPlan,
                                    planReady: selectedPlaybackFIRBankPlanReady)
                DisclosureGroup(L("進階：FIR Bank／成本／IOProc 詳情", "Advanced: FIR Bank / Cost / IOProc Details")) {
                    firBankLaboratory(plan: selectedPlaybackFIRBankPlan,
                                      planReady: selectedPlaybackFIRBankPlanReady,
                                      isSynchronousPlan: useSynchronousDRCPlaybackPlan)
                }
            case 4:
                Text(L("麥克風不要移動，硬體音量及所有播放校正維持 Before 的條件。每個 FIR 需兩次獨立 After PASS；圖上 READY 不是此項驗收。", "Do not move the microphone; keep hardware volume and all playback corrections identical to Before. Each FIR requires two independent After PASS runs; READY on the chart is not this sign-off."))
                    .font(.interfaceCaption).foregroundStyle(.orange)
                beforeAfterVerificationLab
            default:
                Text(L("請選擇一個單點 DRC 步驟。", "Select a Single-Point DRC step."))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var singlePointChannelOverview: some View {
        GroupBox(L("單點聲道總覽", "Single-Point Channel Overview")) {
            VStack(alignment: .leading, spacing: 10) {
                if let campaign = selectedMultiPositionCampaign {
                    let plan = multiPositionCapturePlan(campaign)
                    HStack(spacing: 12) {
                        Label(campaign.name, systemImage: "scope")
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L("MLP：\(mainListeningPositionName(campaign))", "MLP: \(mainListeningPositionName(campaign))"))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(plan.cells.filter { $0.status == .complete }.count) / \(plan.cells.count) Before")
                            .font(.interfaceCaption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 210), alignment: .leading)],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(multiPositionEligibleSpeakers) { speaker in
                            let summary = singlePointChannelSummary(speaker, campaign: campaign, plan: plan)
                            Button {
                                drcSolverSpeakerID = speaker.id
                                drcSolverSessionID = latestSinglePointSession(for: speaker, campaign: campaign)?.id
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: summary.icon)
                                        .foregroundStyle(summary.color)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 5) {
                                            Text(speaker.name)
                                                .font(.interfaceCaption.weight(.semibold))
                                                .lineLimit(1)
                                            Text((speaker.role ?? .unassigned).shortLabel)
                                                .font(.interfaceCaption2.monospaced().weight(.bold))
                                                .foregroundStyle((speaker.role ?? .unassigned).isLowFrequency ? .orange : .cyan)
                                        }
                                        Text(summary.detail)
                                            .font(.interfaceCaption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Text(summary.label)
                                        .font(.interfaceCaption2.weight(.semibold))
                                        .foregroundStyle(summary.color)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    speaker.id == drcSolverSpeakerID
                                        ? Color.accentColor.opacity(0.13)
                                        : Color.primary.opacity(0.035),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(
                                            speaker.id == drcSolverSpeakerID
                                                ? Color.accentColor : Color.clear,
                                            lineWidth: 1
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if multiPositionEligibleSpeakers.isEmpty {
                        Text(L("目前沒有已指派且有 Matrix routing 的輸出。", "No assigned outputs currently have Matrix routing."))
                            .font(.interfaceCaption)
                            .foregroundStyle(.orange)
                    }
                } else {
                    Label(L("尚未選擇單點 Campaign；先建立或選取 1 點 Campaign。", "No single-point Campaign selected; create or choose a 1-point Campaign first."), systemImage: "exclamationmark.circle")
                        .font(.interfaceCallout)
                        .foregroundStyle(.orange)
                }
            }
            .padding(8)
        }
    }

    private func mainListeningPositionName(_ campaign: MultiPositionCaptureCampaign) -> String {
        guard let positionID = campaign.mainListeningPositionID else { return L("未指定", "Unassigned") }
        return calibration.workspace.measurementPositions.first { $0.id == positionID }?.name ?? L("未指定", "Unassigned")
    }

    private func latestSinglePointSession(
        for speaker: PhysicalSpeaker,
        campaign: MultiPositionCaptureCampaign
    ) -> MeasurementProvenance? {
        guard let positionID = campaign.mainListeningPositionID else { return nil }
        return calibration.workspace.measurementSessions
            .filter {
                $0.physicalSpeakerID == speaker.id
                    && $0.measurementPositionID == positionID
                    && $0.sampleRate == campaign.sampleRate
                    && $0.microphoneCalibrationAssetID == campaign.microphoneCalibrationAssetID
                    && $0.microphoneInputDeviceUID == campaign.microphoneInputDeviceUID
                    && $0.microphoneOrientation == campaign.microphoneOrientation
                    && $0.appliedFIRFilterID == nil
            }
            .sorted { $0.createdAt > $1.createdAt }
            .first
    }

    private func singlePointChannelSummary(
        _ speaker: PhysicalSpeaker,
        campaign: MultiPositionCaptureCampaign,
        plan: MultiPositionCapturePlan
    ) -> (label: String, detail: String, icon: String, color: Color) {
        let positionID = campaign.mainListeningPositionID
        let latestSession = latestSinglePointSession(for: speaker, campaign: campaign)
        let cell = positionID.flatMap { positionID in
            plan.cells.first { $0.speakerID == speaker.id && $0.positionID == positionID }
        }
        let filter = singlePointMinimumPhaseFilters.first {
            $0.physicalSpeakerID == speaker.id
        }
        let afterCount = filter.map { filter in
            calibration.workspace.measurementSessions.filter {
                $0.appliedFIRFilterID == filter.id
                    && $0.verificationSourceSessionID == filter.measurementSessionID
            }.count
        } ?? 0

        if afterCount >= 2 {
            return ("After \(afterCount)/2", L("FIR 已驗證兩次", "FIR verified twice"), "checkmark.seal.fill", .green)
        }
        if filter != nil {
            return (L("FIR 已儲存", "FIR Saved"), L("可前往播放／After", "Ready for Playback / After"), "waveform.path.ecg.rectangle", .cyan)
        }
        if cell?.status == .complete {
            return (L("Before 可用", "Before Ready"), L("可設計 FIR", "Ready to design FIR"), "checkmark.circle.fill", .green)
        }
        if latestSession != nil {
            let status = cell?.status.title ?? L("待檢查", "Needs Check")
            return (status, L("需要重分析／檢查重複性", "Needs reanalysis / repeatability check"), "exclamationmark.circle.fill", .orange)
        }
        return (L("待量測", "Pending"), L("尚無符合此 Campaign 的 Raw", "No matching Raw for this Campaign"), "circle", .secondary)
    }

    private var singlePointCaptureControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Picker(L("單點 Campaign", "Single-Point Campaign"), selection: Binding(
                    get: { selectedMultiPositionCampaign?.id },
                    set: { selectedMultiPositionCampaignID = $0 }
                )) {
                    Text(L("選擇單點資料", "Select Single-Point Data")).tag(Optional<UUID>.none)
                    ForEach(activeMultiPositionCampaigns) {
                        Text($0.name).tag(Optional($0.id))
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                HStack(spacing: 8) {
                    Button(L("建立單點 Campaign", "Create Single-Point Campaign")) { createMultiPositionCampaign(.one) }
                    Button(L("設定喇叭／MLP", "Configure Speakers / MLP")) { workspaceSection = .setup }
                }
            }
            if let campaign = selectedMultiPositionCampaign {
                let plan = multiPositionCapturePlan(campaign)
                Text(L("固定麥克風在 MLP；一鍵會替每個已選聲道連續量兩次 Before，並自動重分析／檢查重複性。已有合格 Raw 仍可直接檢查。", "Keep the mic fixed at the MLP; one click measures two consecutive Before sweeps per selected channel and runs reanalysis/repeatability automatically. Existing qualified Raw captures can still be checked directly."))
                    .font(.interfaceCaption)
                ForEach(multiPositionEligibleSpeakers) { speaker in
                    Toggle(speaker.name, isOn: multiPositionSpeakerBinding(
                        campaignID: campaign.id, speakerID: speaker.id))
                        .toggleStyle(.checkbox)
                }
                Stepper(L("開始前延遲 \(multiPositionCaptureStartDelaySeconds) 秒", "Start delay \(multiPositionCaptureStartDelaySeconds) s"),
                        value: $multiPositionCaptureStartDelaySeconds, in: 0...120, step: 5)
                solverSlider("ESS level", value: $multiPositionCaptureSweepLevelDBFS,
                             range: -50 ... -18, suffix: "dBFS")
                VStack(alignment: .leading, spacing: 6) {
                    Button(L("帶入已選聲道，前往 Before 工作台", "Load Selected Channels into Before Workbench")) {
                        guard let positionID = campaign.mainListeningPositionID else { return }
                        let targets = campaign.physicalSpeakerIDs.compactMap {
                            multiPositionTarget(speakerID: $0)
                        }.sorted {
                            if $0.role.isLowFrequency != $1.role.isLowFrequency {
                                return !$0.role.isLowFrequency
                            }
                            return $0.outputIndex < $1.outputIndex
                        }
                        calibration.selectMeasurementPosition(positionID)
                        calibration.openMeasurementWorkbench(.before, channelIDs: Set(targets.map(\.channelID)),
                            delaySeconds: multiPositionCaptureStartDelaySeconds, signalDBFS: multiPositionCaptureSweepLevelDBFS)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        !plan.configurationPassed
                            || calibration.isAnyCalibrationActive
                            || calibration.isSweepCalibrationBusy
                            || !calibration.rawESSReanalysisRunning.isEmpty
                            || !calibration.rawESSRepeatabilityRunning.isEmpty
                            || campaign.physicalSpeakerIDs.isEmpty
                    )
                    Text(L("只切換畫面，不發聲；倒數與電平一起帶入。由你在工作台手動決定先量一般聲道或 LFE／SUB；量測不改 FIR bank、輸出 Trim 或 Timing。", "Switches views only without emitting audio; carries over countdown and level. Choose whether to measure regular channels or LFE/SUB first in the workbench; measuring never modifies FIR bank, output trim, or timing."))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.orange)
                }
                SweepBatchResultsView(
                    calibration: calibration,
                    retakeEnabledIDs: Set(campaign.physicalSpeakerIDs.compactMap {
                        multiPositionTarget(speakerID: $0)?.channelID
                    }),
                    retakeBlocked: !plan.configurationPassed || calibration.isAnyCalibrationActive
                        || calibration.isSweepCalibrationBusy
                        || !calibration.rawESSReanalysisRunning.isEmpty
                        || !calibration.rawESSRepeatabilityRunning.isEmpty,
                    retake: { id in
                        guard plan.configurationPassed,
                              let positionID = campaign.mainListeningPositionID else { return }
                        let targets = ESSBatchEvidence.singleTarget(channelID: id, targets:
                            campaign.physicalSpeakerIDs.compactMap { multiPositionTarget(speakerID: $0) })
                        guard !targets.isEmpty else { return }
                        calibration.selectMeasurementPosition(positionID)
                        calibration.openMeasurementWorkbench(.before, channelIDs: Set(targets.map(\.channelID)),
                            delaySeconds: multiPositionCaptureStartDelaySeconds, signalDBFS: multiPositionCaptureSweepLevelDBFS)
                    }
                )
                if calibration.isSweepCalibrationActive {
                    Button(L("停止量測", "Stop Measurement"), role: .destructive) {
                        calibration.cancelSweepCalibration(router: router)
                    }
                }
                ForEach(plan.issues) { issue in
                    Text(issue.message).foregroundStyle(issue.isBlocking ? .red : .orange)
                }
                ForEach(plan.cells) { cell in
                    singlePointCaptureRow(cell, campaign: campaign, plan: plan)
                }
                DisclosureGroup(L("Raw／重複性詳細證據", "Raw / Repeatability Detailed Evidence")) { provenance }
            } else {
                Text(L("先在喇叭／位置指定 endpoint、role 與唯一 MLP，再建立單點 Campaign。", "Assign endpoints, roles, and a single MLP under Setup & Devices before creating a single-point Campaign."))
            }
        }
    }

    private func singlePointSessionMatchesCampaign(_ session: MeasurementProvenance) -> Bool {
        guard let campaign = selectedMultiPositionCampaign else { return false }
        return campaign.physicalSpeakerIDs.contains(session.physicalSpeakerID)
            && session.measurementPositionID == campaign.mainListeningPositionID
            && session.sampleRate == campaign.sampleRate
            && session.microphoneCalibrationAssetID == campaign.microphoneCalibrationAssetID
            && session.microphoneInputDeviceUID == campaign.microphoneInputDeviceUID
            && session.microphoneOrientation == campaign.microphoneOrientation
    }


    private func sessionMatchesWorkflowScope(_ session: MeasurementProvenance) -> Bool {
        switch workflowScope {
        case .singlePoint:
            return singlePointSessionMatchesCampaign(session)
        case .laboratory:
            return true
        }
    }

    private var singlePointPlaybackSelection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("選擇播放 Bank（切換本身不發聲）", "Select Playback Bank (Switching Emits No Audio)"))
                .font(.interfaceCallout.weight(.semibold))
            Button {
                do {
                    try router.controller.clearStagedFIRPlayback()
                    firPlaybackStagedID = nil
                    singlePointPlaybackFilterID = nil
                    useAllDesignedFIRPlaybackPlan = true
                    useSynchronousDRCPlaybackPlan = false
                    selectedSynchronousDRCPlaybackPlan = nil
                    invalidateFIRAdmissionChain()
                    restoreCompatibleFIRAdmissionEvidence()
                } catch {
                    firPlaybackMessage = L(
                        "選取全聲道 Bank 失敗：\(error.localizedDescription)",
                        "Failed to select All-Channels Bank: \(error.localizedDescription)"
                    )
                }
            } label: {
                Label(L("全部已設計聲道", "All Designed Channels"), systemImage: "square.stack.3d.up.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(useAllDesignedFIRPlaybackPlan && singlePointPlaybackFilterID == nil ? .green : .accentColor)
            .disabled(router.state.isRunning || firPlaybackSoakMonitor.isRunning
                      || calibration.isAnyCalibrationActive || firBankSession.state == .running)
            Text(L("或選一顆驗證：只有指定 FIR 會參與，其他已指派輸出使用等延遲 Dry。變更選擇前請停止 Router／Soak。", "Or verify one speaker: only the selected FIR is active while other assigned outputs run latency-matched Dry. Stop the Router and Soak before changing selection."))
                .font(.interfaceCaption)
            ForEach(singlePointMinimumPhaseFilters.filter { filter in
                calibration.workspace.measurementSessions.contains {
                    $0.id == filter.measurementSessionID && singlePointSessionMatchesCampaign($0)
                }
            }) { filter in
                Button(String(
                    format: L("驗證 %@ · %d taps · trim %.1f dB", "Verify %@ · %d taps · trim %.1f dB"),
                    String(filter.id.rawValue.prefix(8)),
                    filter.tapCount,
                    filter.minimumPhaseDesign?.requiredInputTrimDB ?? 0
                )) {
                    do {
                        try router.controller.clearStagedFIRPlayback()
                        firPlaybackStagedID = nil
                        singlePointPlaybackFilterID = filter.id
                        useAllDesignedFIRPlaybackPlan = false
                        useSynchronousDRCPlaybackPlan = false
                        selectedSynchronousDRCPlaybackPlan = nil
                        invalidateFIRAdmissionChain()
                        restoreCompatibleFIRAdmissionEvidence()
                    } catch {
                        firPlaybackMessage = L(
                            "選取失敗：\(error.localizedDescription)",
                            "Selection failed: \(error.localizedDescription)"
                        )
                    }
                }
                .disabled(router.state.isRunning || firPlaybackSoakMonitor.isRunning
                          || calibration.isAnyCalibrationActive || firBankSession.state == .running
                          || firBankActivationValidationIsRunning || firBankCostIsRunning
                          || firComplexMACABIsRunning || firShadowProbeIsRunning)
            }
            Text(useAllDesignedFIRPlaybackPlan
                 ? L("目前指定：全部已設計聲道", "Current selection: All Designed Channels")
                 : String(
                     format: L("目前指定：%@", "Current selection: %@"),
                     singlePointPlaybackFilterID?.rawValue ?? L("尚未選擇；不可啟用新 bank", "None selected; new bank cannot be enabled")
                 ))
                .font(.interfaceCaption)
        }
    }

    private func singlePointCaptureRow(_ cell: MultiPositionCaptureCell,
                                      campaign: MultiPositionCaptureCampaign,
                                      plan: MultiPositionCapturePlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            VStack(alignment: .leading) {
                Text("\(cell.role.shortLabel) · \(cell.speakerName)")
                Text(cell.status.title).font(.interfaceCaption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("只選這顆（不發聲）", "Select Only This (Silent)")) {
                calibration.updateMultiPositionCaptureCampaign(id: campaign.id) {
                    $0.physicalSpeakerIDs = [cell.speakerID]
                }
            }
            .disabled(calibration.isAnyCalibrationActive
                      || !calibration.rawESSReanalysisRunning.isEmpty
                      || !calibration.rawESSRepeatabilityRunning.isEmpty)
            if let id = cell.latestSessionID {
                Button(L("重分析／檢查重複性（不發聲）", "Reanalyze / Check Repeatability (Silent)")) {
                    calibration.evaluateRawESSRepeatability(containing: id)
                }
                .disabled(!calibration.rawESSRepeatabilityRunning.isEmpty
                          || !calibration.rawESSReanalysisRunning.isEmpty
                          || calibration.isAnyCalibrationActive)
            }
            Button(cell.latestSessionID == nil
                   ? L("前往 Before 工作台", "Open Before Workbench")
                   : L("前往同位置補量", "Retake at Same Position")) {
                guard plan.configurationPassed,
                      let target = multiPositionTarget(speakerID: cell.speakerID) else { return }
                calibration.selectMeasurementPosition(cell.positionID)
                calibration.openMeasurementWorkbench(.before, channelID: target.channelID, channelIDs: [target.channelID],
                    delaySeconds: multiPositionCaptureStartDelaySeconds, signalDBFS: multiPositionCaptureSweepLevelDBFS)
            }
            .disabled(!plan.configurationPassed || calibration.isAnyCalibrationActive
                      || !calibration.rawESSReanalysisRunning.isEmpty
                      || !calibration.rawESSRepeatabilityRunning.isEmpty)
            Button(L("帶入這顆至補量工作台", "Load into Retake Workbench")) {
                guard plan.configurationPassed,
                      let target = multiPositionTarget(speakerID: cell.speakerID) else { return }
                calibration.selectMeasurementPosition(cell.positionID)
                calibration.openMeasurementWorkbench(.before, channelID: target.channelID, channelIDs: [target.channelID],
                    delaySeconds: multiPositionCaptureStartDelaySeconds, signalDBFS: multiPositionCaptureSweepLevelDBFS)
            }
            .disabled(!plan.configurationPassed || calibration.isAnyCalibrationActive
                      || calibration.isSweepCalibrationBusy
                      || !calibration.rawESSReanalysisRunning.isEmpty
                      || !calibration.rawESSRepeatabilityRunning.isEmpty)
            .help(L("只替這顆喇叭在本列位置新增兩次獨立 Before，再檢查兩個新 Session；不變更 Campaign 的聲道選擇，不重測其他輸出，也不覆寫 FIR／手動補償。沿用上方倒數與 ESS level。", "Adds two independent Before sweeps for only this speaker at this position, then checks both new sessions; keeps Campaign channel selection unchanged, does not re-measure other outputs, and never overwrites FIR or manual trims. Uses the countdown and ESS level above."))
          }
          if let id = cell.latestSessionID,
             let session = calibration.workspace.measurementSessions.first(where: { $0.id == id }),
             let groupID = ESSRepeatabilityAnalyzer.groupID(for: session) {
              if let error = calibration.rawESSRepeatabilityErrors[groupID] {
                  Text(error).font(.interfaceCaption).foregroundStyle(.red)
              }
              if let report = rawESSExitGateReports.first(where: { $0.groupID == groupID }) {
                  Text(report.magnitudePassed
                       ? L("可設計 minimum-phase FIR · Magnitude 與 Raw 證據 PASS", "Ready for minimum-phase FIR design · Magnitude & Raw evidence PASS")
                       : L("Magnitude FIR 尚不可設計", "Not yet eligible for Magnitude FIR design"))
                      .font(.interfaceCaption)
                      .foregroundStyle(report.magnitudePassed ? .green : .red)
                  Text(report.timingPassed
                       ? L("Timing／Phase 證據 PASS", "Timing / Phase evidence PASS")
                       : L("Timing／Phase 尚未通過；不影響已合格的 magnitude FIR", "Timing / Phase not yet passed; does not block qualified magnitude FIR"))
                      .font(.interfaceCaption)
                      .foregroundStyle(report.timingPassed ? .green : .orange)
                  if calibration.rawESSRepeatabilityRunning.contains(groupID) {
                      ProgressView(L("正在重分析最新兩次 Raw（不發聲）…", "Reanalyzing the latest two Raw captures (silent)…"))
                          .font(.interfaceCaption)
                  } else if let repeatability = calibration.rawESSRepeatabilityReports[groupID],
                            Set(repeatability.sessionIDs) == Set(report.sessionIDs) {
                      Text(String(format: L("Pilot 正規化時間差 %.3f / %.3f ms · 幅頻 RMS %.2f / %.2f dB · 最低 SNR %.1f / %.1f dB", "Pilot-normalized arrival Δ %.3f / %.3f ms · Mag RMS %.2f / %.2f dB · Min SNR %.1f / %.1f dB"),
                          repeatability.arrivalSpreadMilliseconds,
                          repeatability.thresholds.maximumArrivalSpreadMilliseconds,
                          repeatability.magnitudeRMSSpreadDB,
                          repeatability.thresholds.maximumMagnitudeRMSSpreadDB,
                          repeatability.minimumSignalToNoiseDB,
                          repeatability.thresholds.minimumSignalToNoiseDB))
                          .font(.interfaceCaption.monospacedDigit())
                          .textSelection(.enabled)
                      Text(L("數值 / 門檻：時間差已扣除每次 HAL／Aggregate 固定 transport latency；時間差與幅頻差需更小，SNR 需更大。", "Value / Threshold: arrival delta excludes constant HAL/Aggregate transport latency; arrival and magnitude spreads must be lower, and SNR must be higher."))
                          .font(.interfaceCaption).foregroundStyle(.secondary)
                      if !repeatability.magnitudePassed {
                          Text(repeatability.magnitudeFailureReasons.joined(separator: "\n"))
                              .font(.interfaceCaption).foregroundStyle(.red)
                              .fixedSize(horizontal: false, vertical: true)
                              .textSelection(.enabled)
                      }
                      if !repeatability.timingPassed {
                          Text(repeatability.timingFailureReasons.joined(separator: "\n"))
                              .font(.interfaceCaption).foregroundStyle(.orange)
                              .fixedSize(horizontal: false, vertical: true)
                              .textSelection(.enabled)
                      }
                  } else {
                      Text(L("最新兩次 Raw 尚未完成重複性檢查；請按上方不發聲的檢查按鈕。", "The latest two Raw captures have not completed repeatability checks; click the silent check button above."))
                          .font(.interfaceCaption).foregroundStyle(.secondary)
                  }
              } else {
                  Text(L("需要至少兩次同條件量測，再按重複性檢查。", "At least two measurements under identical conditions are required before running repeatability checks."))
                      .font(.interfaceCaption).foregroundStyle(.orange)
              }
          }
        }
    }


    private var provenance: some View {
        let gatePassCount = rawESSExitGateReports.filter(\.magnitudePassed).count
        return GroupBox(L("Measurement／FIR Provenance 與相容性", "Measurement / FIR Provenance & Compatibility")) {
            VStack(alignment: .leading, spacing: 10) {
                Label(
                    L("Compatibility contract 已建立：speaker、endpoint、sample rate、channel topology、measurement session 與 coefficient checksum 必須全部吻合。", "Compatibility contract active: speaker, endpoint, sample rate, channel topology, measurement session, and coefficient checksum must all match."),
                    systemImage: "checkmark.shield"
                )
                .foregroundStyle(.green)
                HStack(spacing: 12) {
                    Label(
                        gatePassCount > 0 ? "0.10 EXIT EVIDENCE READY" : "0.10 EXIT GATE OPEN",
                        systemImage: gatePassCount > 0
                            ? "checkmark.seal.fill" : "flag.checkered"
                    )
                    .font(.interfaceCaption.weight(.bold))
                    Text(L("\(gatePassCount)／\(rawESSExitGateReports.count) 個同條件群組通過 Magnitude gate", "\(gatePassCount)/\(rawESSExitGateReports.count) matched-condition groups passed Magnitude gate"))
                        .font(.interfaceCaption.monospacedDigit())
                    Spacer()
                    Text(L("只計入 App 內實際保存且可重新分析的 session", "Counts only sessions saved in-app that can be reanalyzed"))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(gatePassCount > 0 ? .green : .orange)
                .padding(8)
                .background(
                    (gatePassCount > 0 ? Color.green : Color.orange).opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 7)
                )
                if !repeatabilityGroups.isEmpty {
                    Text(L("同條件重複量測", "Matched-Condition Repeated Measurements"))
                        .font(.interfaceCaption.weight(.bold))
                        .foregroundStyle(.secondary)
                    ForEach(repeatabilityGroups) { group in
                        repeatabilityGroupRow(group)
                    }
                    Divider()
                }
                if calibration.workspace.measurementSessions.isEmpty {
                    empty(L("目前沒有 raw measurement provenance。0.10.x 的可靠 ESS session 會在這裡逐筆顯示。", "No raw measurement provenance yet. Valid 0.10.x ESS sessions will appear here."))
                } else {
                    ForEach(calibration.workspace.measurementSessions) { session in
                        rawMeasurementSessionRow(session)
                    }
                }
                if calibration.workspace.firFilters.isEmpty {
                    empty(L("目前沒有 FIR coefficient asset，因此 realtime FIR 維持旁路；下一 checkpoint 先加入 delta／known-delay laboratory。", "No FIR coefficient assets yet, so realtime FIR stays bypassed; the next checkpoint adds the delta/known-delay laboratory."))
                } else {
                    ForEach(calibration.workspace.firFilters) { filter in
                        filterCompatibilityRow(filter)
                    }
                }
            }
            .padding(8)
        }
    }

    private var minimumPhaseSolverLab: some View {
        GroupBox(L("0.11 · 單喇叭 Minimum-phase DRC（預覽／資產）", "0.11 · Single-Speaker Minimum-Phase DRC (Preview / Assets)")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("只接受已通過 0.10 EXIT EVIDENCE 的 raw session", "Accepts only raw sessions that passed 0.10 EXIT EVIDENCE"))
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L("先產生 bounded 預覽；通過 admission 後可另存可回滾 FIR，但不會自動 Stage 或播放。", "Generates a bounded preview first; after passing admission, you can save a rollback-capable FIR without auto-staging or enabling playback."))
                            .font(.interfaceCaption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(L("offline Float64 · realtime 尚未啟用", "offline Float64 · realtime not yet active"), systemImage: "lock.shield")
                        .font(.interfaceCaption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                if let sourceStatus = linkedMeasurementSourceStatus {
                    Label(
                        sourceStatus.message,
                        systemImage: sourceStatus.passed ? "link.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(sourceStatus.passed ? Color.cyan : Color.orange)
                    .help(L("此來源 ID 也會顯示在「輸出校正」。FIR 設計只接受 magnitude gate 通過的 session；若未通過，保留原來源並指出原因，不自動改用其他喇叭或舊量測。", "This source ID is also shown in Output Correction. FIR design accepts only sessions that passed the magnitude gate; if not passed, the original source is kept with reasons shown—never silently swapped to another speaker or older measurement."))
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text(L("1 · 選擇輸出聲道", "1 · Select Output Channel")).font(.interfaceCaption.weight(.semibold))
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(drcEligibleSpeakers) { speaker in
                                Button {
                                    drcSolverSpeakerID = speaker.id
                                    workspaceSession.focusMeasurementSpeaker(speaker.id)
                                    let sessions = drcEligibleSessions.filter {
                                        $0.physicalSpeakerID == speaker.id
                                    }
                                    let sharedID = workspaceSession.linkedMeasurementSessionID(for: speaker.id)
                                    drcSolverSessionID = sessions.first { $0.id == sharedID }?.id
                                } label: {
                                    Text("\(speaker.role?.shortLabel ?? "—") · \(speaker.name)")
                                }
                                .buttonStyle(.bordered)
                                .tint(drcSolverSpeakerID == speaker.id ? .accentColor : .secondary)
                                .help(L("選擇要設計校正 FIR 的實體喇叭。若輸出校正已連結量測，會優先沿用該喇叭的同一份 session；不會跨到另一個輸出。", "Choose the physical speaker to design a correction FIR for. If Output Correction already linked a measurement for this speaker, that session is reused first—never crossing to another output."))
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Picker(L("2 · 該聲道量測 Session", "2 · Channel Measurement Session"), selection: $drcSolverSessionID) {
                            Text(L("選擇已驗證 session", "Select verified session")).tag(Optional<MeasurementSessionID>.none)
                            ForEach(selectedSpeakerDRCSessions) { session in
                                Text(drcSolverSessionTitle(session)).tag(Optional(session.id))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(L("這裡只列目前喇叭與單點工作範圍相符，且通過 FIR 幅頻重複性門檻的 session。輸出校正會同步使用同一選取來源；timing／phase 仍另外檢查時鐘與重複性門檻。", "Lists only sessions matching this speaker and workflow scope that passed the FIR magnitude repeatability gate. Output Correction syncs to the same selected source; timing/phase still checks clock and repeatability gates separately."))
                        Button(L("重設 DRC 數值", "Reset DRC Parameters")) { resetMinimumPhaseSolverParameters() }
                            .help(L("只重設目前這顆喇叭的 FIR 設計參數，不改量測資料、輸出 Trim、Router Master、其他聲道或播放中的 FIR。", "Resets FIR design parameters for this speaker only; does not change measurements, output trim, Router Master, other channels, or active playback FIR."))
                    }
                }
                DisclosureGroup(isExpanded: $showDRCAutomaticOptimization) {
                    drcAutomaticOptimizationPanel
                } label: {
                    HStack(spacing: 8) {
                        Label(L("自動最佳化", "Auto-Optimization"), systemImage: "wand.and.stars")
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L("Null classification／Headroom／等響度", "Null Classification / Headroom / Equal-Loudness"))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                .help(L("以 null classification 判斷哪些頻帶值得補償，headroom 決定可用 boost 上限，等響度目標只改變目標曲線；結果仍需預覽、驗證，不會自動播放。", "Uses null classification to identify bands worth correcting, headroom to bound allowable boost, and equal-loudness targets to shape only the target curve; results still require preview and verification and never auto-play."))
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 210), alignment: .leading)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    Picker("Taps", selection: $drcSolverTapCount) {
                        ForEach(FIRDesignTapLimits.selectableTapCounts, id: \.self) {
                            Text($0.formatted()).tag($0)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(L("FIR 濾波器長度，上限 131,072。較長可改善低頻濾波逼近，但增加設計時間、CPU 與記憶體，不保證修好聲學 null。分割卷積共同延遲仍是 partition size，不是 taps 除以取樣率；換長度須重新驗證 Bank 與 IOProc 成本，不會立即啟用播放。", "FIR filter length, up to 131,072 taps. Longer filters improve low-frequency approximation at the cost of design time, CPU, and memory, and cannot fix deep acoustic nulls. Partitioned convolution latency remains the partition size, not taps divided by sample rate; changing length requires re-verifying Bank and IOProc cost and never immediately engages playback."))
                    Picker(L("Band 起點", "Band Start"), selection: $drcSolverLowerFrequency) {
                        ForEach([10.0, 15, 20, 25, 30, 40, 50, 60, 80, 100, 120, 160, 200, 250, 315, 400, 500], id: \.self) {
                            Text("\(Int($0)) Hz").tag($0)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(L("FIR 開始修正的頻率。低於此頻率維持原量測／目標，不代表這個頻率以下的實際聲學響應不存在。", "Lowest frequency where FIR correction begins. Below this frequency the original response/target is kept, which does not mean acoustic energy below it disappears."))
                    Picker(L("Band 終點", "Band End"), selection: $drcSolverUpperFrequency) {
                        ForEach([80.0, 100, 120, 160, 200, 250, 315, 400, 500, 630, 800, 1_000, 1_250, 1_600, 2_000, 2_500, 3_150, 4_000, 5_000, 6_300, 8_000, 10_000, 12_500, 16_000, 20_000], id: \.self) {
                            Text($0 >= 1_000 ? String(format: "%.2g kHz", $0 / 1_000) : "\(Int($0)) Hz")
                                .tag($0)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(L("FIR 停止修正的頻率。一般聲道可依喇叭與量測可信度設定；LFE 的可用頻帶較窄，不要把高頻目標硬套到 LFE。", "Highest frequency where FIR correction applies. Set according to speaker behavior and measurement confidence; LFE has a narrower usable band—avoid applying high-frequency targets to LFE."))
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 280), alignment: .leading)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    solverSlider(L("最大 Boost", "Max Boost"), value: $drcSolverMaximumBoostDB, range: 0...8, suffix: "dB", helpKey: "maxBoost")
                    solverSlider(L("最大 Cut", "Max Cut"), value: $drcSolverMaximumCutDB, range: 0...18, suffix: "dB", helpKey: "maxCut")
                    solverSlider("Deep-null", value: $drcSolverDeepNullDB, range: 4...18, suffix: "dB")
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 280), alignment: .leading)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    solverSlider("20 Hz Bass", value: $drcSolverBassLiftDB, range: -3...8, suffix: "dB")
                    solverSlider("20 kHz Tilt", value: $drcSolverTrebleDB, range: -8...3, suffix: "dB")
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button {
                        runMinimumPhaseSolver()
                    } label: {
                        Label(drcSolverIsRunning ? L("設計中…", "Designing…") : L("產生離線預覽", "Generate Offline Preview"), systemImage: "function")
                    }
                    .buttonStyle(.borderedProminent)
                    .help(L("根據目前明確選取的 Raw ESS session 與參數產生離線預覽。必須通過幅頻 gate；不會改播放、不會 Stage，也不會把低信心 timing 當成有效。", "Generates an offline preview from the explicitly selected Raw ESS session and parameters. Requires passing the magnitude gate; never alters playback, stages filters, or treats low-confidence timing as valid."))
                    .disabled(
                        drcSolverIsRunning
                            || drcSolverSessionID == nil
                            || drcSolverLowerFrequency >= drcSolverUpperFrequency
                    )
                    Button {
                        saveMinimumPhaseFIR()
                    } label: {
                        Label(L("驗證並儲存 FIR", "Verify & Save FIR"), systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!drcSolverCanSave || router.state.isRunning)
                    .help(L("重新驗證預覽與來源 session 後保存 FIR 資產。保存不會自動載入、Stage 或接入播放。", "Re-verifies the preview and source session before saving the FIR asset. Saving never auto-loads, stages, or engages playback."))
                }
                DisclosureGroup(L("進階：保守幅頻修正與分段強度", "Advanced: Conservative Magnitude Correction & Band Strengths"), isExpanded: $showDRCAdvancedControls) {
                    Toggle(L("保守幅頻修正（200 Hz 至 2 kHz 漸變）", "Conservative Magnitude Correction (200 Hz to 2 kHz taper)"), isOn: $drcRegularizationEnabled)
                    if drcRegularizationEnabled {
                        Text(L("分段修正強度（各點之間以對數頻率平滑過渡）", "Per-Band Correction Strength (log-frequency smooth transition between points)"))
                            .font(.interfaceCaption.weight(.semibold))
                        HStack(spacing: 12) {
                            solverSlider("20–200 Hz", value: $drcLowStrength, range: 0...1, suffix: "×")
                            solverSlider("200 Hz–1 kHz", value: $drcLowMidStrength, range: 0...1, suffix: "×")
                        }
                        HStack(spacing: 12) {
                            solverSlider("1–5 kHz", value: $drcMidStrength, range: 0...1, suffix: "×")
                            solverSlider("5–20 kHz", value: $drcHighStrength, range: 0...1, suffix: "×")
                        }
                        Text(L("1 = 完整目標差，0 = 不修正；之後仍套用 boost/cut、deep-null 與頻帶限制。這不是空間變異或 phase 修正。", "1 = full target delta, 0 = no correction; boost/cut, deep-null, and band limits still apply afterward. This is neither spatial variance nor phase correction."))
                            .font(.interfaceCaption).foregroundStyle(.secondary)
                    }
                }
                if drcEligibleSessions.isEmpty {
                    Label(
                        L("尚無可用 session：先完成兩次同條件 pilot ESS、離線重分析與 repeatability PASS。", "No eligible sessions yet: complete two matched-condition pilot ESS sweeps, offline reanalysis, and a repeatability PASS first."),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(.orange)
                }
                if drcSolverIsRunning { ProgressView() }
                if let error = drcSolverError {
                    Text(error).font(.interfaceCaption).foregroundStyle(.red)
                }
                if let message = drcSolverSaveMessage {
                    Text(message).font(.interfaceCaption).foregroundStyle(.green)
                }
                if let result = drcSolverResult, !MinimumPhaseFIRAdmission.predictionPassed(result) {
                    Label(
                        L("預測誤差未通過 1 dB：可增加 taps、降低 boost 或調整頻帶／強度再預覽；不能儲存此結果。", "Prediction error exceeded 1 dB: try increasing taps, lowering boost, or adjusting band/strength before previewing again; this result cannot be saved."),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.interfaceCaption).foregroundStyle(.orange)
                } else if drcSolverResult != nil && !drcSolverCanSave {
                    Label(
                        L("Session／solver／自動設計 headroom 條件已變更；圖表保留供比較，但必須重新產生才可儲存。", "Session, solver, or auto-design headroom changed; the chart remains for comparison, but you must regenerate before saving."),
                        systemImage: "arrow.clockwise.circle"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(.orange)
                }
                if let result = drcSolverResult,
                   let sessionID = drcSolverSessionID,
                   let resultConfiguration = drcSolverResultConfiguration,
                   let report = calibration.rawESSReanalysisReports[sessionID] {
                    let expectedInputTrim = MinimumPhaseDRCSolver.requiredInputTrimDB(
                        maximumDesignedBoostDB: result.maximumDesignedBoostDB,
                        maximumRealizedBoostDB: result.maximumRealizedBoostDB,
                        headroomSafetyDB: resultConfiguration.headroomSafetyDB
                    )
                    HStack(spacing: 12) {
                        labResult(
                            "Designed／Realized",
                            value: String(
                                format: "+%.1f／+%.1f dB",
                                result.maximumDesignedBoostDB,
                                result.maximumRealizedBoostDB
                            ),
                            passed: result.maximumDesignedBoostDB
                                    <= resultConfiguration.maximumBoostDB + 0.01
                                && abs(result.requiredInputTrimDB - expectedInputTrim) <= 0.02
                        )
                        labResult(
                            "Maximum Cut",
                            value: String(format: "−%.1f dB", result.maximumDesignedCutDB),
                            passed: result.maximumDesignedCutDB
                                <= resultConfiguration.maximumCutDB + 0.01
                        )
                        labResult(
                            "Input trim",
                            value: String(format: "%.1f dB", result.requiredInputTrimDB),
                            passed: result.requiredInputTrimDB <= 0
                        )
                        labResult(
                            "Deep null",
                            value: L("抑制 \(result.deepNullSuppressedPointCount) 點", "Suppressed \(result.deepNullSuppressedPointCount) pts"),
                            passed: true
                        )
                        labResult(
                            "Prediction null",
                            value: String(
                                format: "%.3f RMS／%.3f max dB @ %.0f Hz",
                                result.rmsPredictionErrorDB,
                                result.maximumPredictionErrorDB,
                                result.maximumPredictionErrorFrequencyHz
                            ),
                            passed: MinimumPhaseFIRAdmission.predictionPassed(result)
                        )
                        labResult(
                            "FIR",
                            value: "\(result.coefficients.count) taps @ \(Int(result.sampleRate)) Hz",
                            passed: result.coefficients.allSatisfy(\.isFinite)
                        )
                    }
                    DRCResponseComparisonGraph(
                        measured: report.repeatabilityFrequencyResponse,
                        target: result.targetResponse,
                        predicted: result.predictedResponse
                    )
                    .frame(height: 280)
                }
            }
            .padding(8)
        }
        .onChange(of: drcEligibleSessions.map(\.id)) { _, sessions in
            let linkedSpeakerID = workspaceSession.lastLinkedMeasurementSpeakerID
            let linkedSessionID = linkedSpeakerID.flatMap {
                workspaceSession.linkedMeasurementSessionID(for: $0)
            }
            let nextSessionID: MeasurementSessionID?
            if let linkedSessionID, sessions.contains(linkedSessionID) {
                nextSessionID = linkedSessionID
                drcSolverSpeakerID = linkedSpeakerID
            } else if linkedSpeakerID != nil {
                // Preserve the linked source identity when its gate changes;
                // never silently substitute another channel or measurement.
                nextSessionID = nil
                drcSolverSpeakerID = linkedSpeakerID
            } else if let selected = drcSolverSessionID, sessions.contains(selected) {
                return
            } else {
                nextSessionID = nil
            }
            guard drcSolverSessionID != nextSessionID else { return }
            drcSolverSessionID = nextSessionID
            drcSolverResult = nil
            drcSolverResultConfiguration = nil
            drcSolverResultSessionID = nil
            drcSolverError = nil
            drcSolverSaveMessage = nil
        }
        .onAppear {
            let linkedSpeakerID = workspaceSession.lastLinkedMeasurementSpeakerID
            let linkedSessionID = linkedSpeakerID.flatMap {
                workspaceSession.linkedMeasurementSessionID(for: $0)
            }
            if let linked = drcEligibleSessions.first(where: { $0.id == linkedSessionID }) {
                drcSolverSpeakerID = linked.physicalSpeakerID
                drcSolverSessionID = linked.id
            } else if let linkedSpeakerID {
                drcSolverSpeakerID = linkedSpeakerID
                drcSolverSessionID = nil
            } else if let selected = drcEligibleSessions.first(where: { $0.id == drcSolverSessionID }) {
                drcSolverSpeakerID = selected.physicalSpeakerID
                workspaceSession.linkMeasurementSession(selected.id, to: selected.physicalSpeakerID)
            } else if !drcEligibleSessions.contains(where: { $0.id == drcSolverSessionID }) {
                drcSolverSessionID = nil
            }
        }
        .onChange(of: drcSolverSessionID) { _, newSessionID in
            if let session = drcEligibleSessions.first(where: { $0.id == newSessionID }) {
                drcSolverSpeakerID = session.physicalSpeakerID
                workspaceSession.linkMeasurementSession(session.id, to: session.physicalSpeakerID)
            }
            drcSolverResult = nil
            drcSolverResultConfiguration = nil
            drcSolverResultSessionID = nil
            drcAutoOptimizationResult = nil
            drcSolverError = nil
            drcSolverSaveMessage = nil
        }
        .onChange(of: drcAutoEqualLoudnessEnabled) { _, _ in
            drcSolverResult = nil
            drcSolverResultConfiguration = nil
            drcSolverResultSessionID = nil
            drcAutoOptimizationResult = nil
            drcSolverError = nil
            drcSolverSaveMessage = nil
        }
        .onChange(of: drcAutoBoostCeilingDB) { _, _ in
        }
    }

    private var drcAutomaticOptimizationPanel: some View {
        GroupBox(L("自動最佳化 · Null classification／Headroom／等響度", "Auto-Optimization · Null Classification / Headroom / Equal-Loudness")) {
            VStack(alignment: .leading, spacing: 9) {
                Text(L("Headroom 決定最多能算多少 boost；聲學 null 分類決定哪些頻點值得算。自動設計仍是 bounded minimum-phase，深 null 不會被硬補。", "Headroom sets the maximum boost allowed; acoustic null classification determines which frequencies are worth correcting. Auto-design remains bounded minimum-phase and never forces boost into deep nulls."))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)

                if let budget = currentDRCHeadroomBudget {
                    HStack(spacing: 12) {
                        Label(
                            budget.canDesign ? L("HEADROOM 可設計", "HEADROOM OK") : L("HEADROOM 不足", "INSUFFICIENT HEADROOM"),
                            systemImage: budget.canDesign
                                ? "checkmark.shield.fill" : "xmark.octagon.fill"
                        )
                        .font(.interfaceCaption.weight(.bold))
                        .foregroundStyle(budget.canDesign ? .green : .red)
                        Text(budget.summary)
                            .font(.interfaceCaption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    if let output = selectedDRCOutputIndex,
                       let attenuation = router.gainLedger(forOutput: output)?.lowFrequencyAlignmentDB {
                        Text(String(
                            format: L("低頻配對 %+.2f dB 已包含在 Final 輸出餘裕。FIR 前方峰值保護仍單獨驗證。", "Low-frequency matching (%+.2f dB) is already included in the Final output headroom. Pre-FIR peak protection is still verified separately."),
                            attenuation
                        ))
                            .font(.interfaceCaption2)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 14) {
                        solverSlider(
                            L("自動 Boost 上限", "Auto Boost Ceiling"),
                            value: $drcAutoBoostCeilingDB,
                            range: 0...12,
                            suffix: "dB"
                        )
                        Text(String(format: L("允許上限 %.2f dB", "Permitted ceiling %.2f dB"), budget.permittedMaximumBoostDB))
                            .font(.interfaceCaption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                } else {
                    Label(
                        L("目前選取的輸出沒有對應 Matrix routing／endpoint，無法計算 headroom。", "The selected output has no matching Matrix routing/endpoint; headroom cannot be calculated."),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.interfaceCaption)
                    .foregroundStyle(.orange)
                }

                Label(StaticDRCISOPolicy.explanation, systemImage: "archivebox")
                    .font(.interfaceCaption).foregroundStyle(.secondary)
                    .help(L("舊偏好設定不刪除，但不能再讓新 DRC 烘焙 ISO。歷史 FIR 沒有明確設計標籤時視為未知，不能靠目前開關反推。", "Legacy preferences are kept but can no longer bake ISO into new DRC filters. Historical FIR filters without an explicit design tag are treated as unknown and never inferred from the current toggle."))
                if let output = selectedDRCOutputIndex {
                    GainLedgerPanel(router: router, output: output)
                }

                if let nullReport = currentDRCNullClassification {
                    HStack(spacing: 10) {
                        Label(
                            L("Null 分類", "Null Classification"),
                            systemImage: "waveform.path.ecg"
                        )
                        .font(.interfaceCaption.weight(.semibold))
                        Text(L("可評估 \(nullReport.recoverablePointCount)", "Recoverable \(nullReport.recoverablePointCount)"))
                        Text(L("深 null \(nullReport.deepNullPointCount)", "Deep null \(nullReport.deepNullPointCount)"))
                        Text(L("空間不穩定 \(nullReport.spatiallyUnstablePointCount)", "Spatially unstable \(nullReport.spatiallyUnstablePointCount)"))
                        Text(String(format: L("最大深度 %.1f dB", "Max depth %.1f dB"), nullReport.maximumDepthDB))
                        Spacer()
                    }
                    .font(.interfaceCaption2.monospacedDigit())
                    DRCNullClassificationStrip(report: nullReport)
                        .frame(height: 32)
                    Text(L("色帶：灰＝正常、藍＝淺 null 可評估、紅＝深 null 不補、橘＝空間不穩定少補。", "Color bar: Gray = normal, Cyan = shallow recoverable null, Red = deep null (not boosted), Orange = spatially unstable (reduced boost)."))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button {
                        runAutomaticMinimumPhaseSolver()
                    } label: {
                        Label(
                            drcSolverIsRunning ? L("自動設計中…", "Auto-Designing…") : L("自動最佳化並產生 FIR", "Auto-Optimize & Generate FIR"),
                            systemImage: "wand.and.stars"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        drcSolverIsRunning
                            || drcSolverSessionID == nil
                            || currentDRCHeadroomBudget?.canDesign != true
                    )
                    if let optimized = drcAutoOptimizationResult {
                        Text(String(
                            format: L("已選 candidate：boost %.1f dB · score %.2f dB · 測試 %d 組 · %d taps", "Selected candidate: boost %.1f dB · score %.2f dB · tested %d · %d taps"),
                            optimized.configuration.maximumBoostDB,
                            optimized.selectedScoreDB,
                            optimized.candidateSummaries.count,
                            optimized.configuration.tapCount
                        ))
                        .font(.interfaceCaption2.monospacedDigit())
                        .foregroundStyle(drcSolverCanSave ? Color.green : Color.orange)
                        Text(drcSolverCanSave
                             ? L("預測驗證通過；可驗證儲存（非播放許可）", "Prediction verified; ready to verify & save (not playback admission)")
                             : L("條件已變更或預測未通過；請重新設計", "Conditions changed or prediction failed; redesign required"))
                            .font(.interfaceCaption2)
                            .foregroundStyle(drcSolverCanSave ? Color.green : Color.orange)
                    }
                    Spacer()
                }
            }
            .padding(8)
        }
    }

    private var beforeAfterVerificationLab: some View {
        GroupBox(L("0.11 · Realtime FIR Before／After 實測", "0.11 · Realtime FIR Before / After Measurement")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("After sweep 會真正通過已 Stage 的 realtime FIR bank", "After sweeps run directly through the staged realtime FIR bank"))
                            .font(.interfaceCallout.weight(.semibold))
                        Text(L("必須保持相同 speaker、位置、UMIK 方向／校正檔與 sweep；raw capture 會另存並綁定 FIR checksum、100% wet 與實際 input trim。", "Must keep the same speaker, position, UMIK orientation/calibration file, and sweep; raw capture is saved separately and bound to the FIR checksum, 100% wet, and actual input trim."))
                            .font(.interfaceCaption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker(L("延遲", "Delay"), selection: $drcVerificationDelaySeconds) {
                        ForEach([0, 5, 10, 30], id: \.self) {
                            Text($0 == 0 ? L("立即", "Immediate") : L("\($0) 秒", "\($0) s")).tag($0)
                        }
                    }
                    .frame(width: 135)
                    Button(L("前往全聲道 After 工作台", "Open All-Channels After Workbench")) {
                        prepareBatchFIRVerification()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        calibration.isAnyCalibrationActive
                            || firPlaybackSoakMonitor.isRunning
                            || singlePointMinimumPhaseFilters.isEmpty
                    )
                    if calibration.isFIRVerificationActive {
                        Button(L("停止", "Stop")) {
                            batchFIRVerificationQueue = []
                            batchFIRVerificationMode = false
                            calibration.cancelFIRVerification(router: router)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    }
                }
                Label(
                    calibration.firVerificationPhase.label,
                    systemImage: calibration.isFIRVerificationActive
                        ? "waveform.badge.mic" : "checkmark.arrow.trianglehead.counterclockwise"
                )
                .font(.interfaceCaption)
                .foregroundStyle(firVerificationPhaseColor)
                if batchFIRVerificationTotalCount > 0 {
                    ProgressView(
                        value: Double(batchFIRVerificationCompletedCount
                            + batchFIRVerificationFailedCount),
                        total: Double(batchFIRVerificationTotalCount)
                    ) {
                        Text(L(
                            "全聲道 After：成功 \(batchFIRVerificationCompletedCount) · 失敗 \(batchFIRVerificationFailedCount) · 總計 \(batchFIRVerificationTotalCount)；單一聲道失敗仍會繼續",
                            "All-Channels After: Succeeded \(batchFIRVerificationCompletedCount) · Failed \(batchFIRVerificationFailedCount) · Total \(batchFIRVerificationTotalCount); continues even if a single channel fails"
                        ))
                        .font(.interfaceCaption2)
                    }
                    ForEach(Array(batchFIRVerificationFailures.enumerated()), id: \.offset) { item in
                        Text(item.element)
                            .font(.interfaceCaption2)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
                if singlePointMinimumPhaseFilters.isEmpty {
                    empty(L("先由上方 solver 產生並儲存一個 admitted minimum-phase FIR。", "Generate and save an admitted minimum-phase FIR from the solver above first."))
                } else {
                    ForEach(singlePointMinimumPhaseFilters) { filter in
                        beforeAfterVerificationRow(filter)
                    }
                }
            }
            .padding(8)
        }
    }

    private var firVerificationPhaseColor: Color {
        switch calibration.firVerificationPhase {
        case .failed: return .red
        case .completed: return .green
        case .cancelled: return .orange
        case .countdown, .preparing, .measuring, .reanalyzing: return .cyan
        case .idle: return .secondary
        }
    }

    private func prepareBatchFIRVerification() {
        guard !calibration.isAnyCalibrationActive, !firPlaybackSoakMonitor.isRunning else { return }
        calibration.openMeasurementWorkbench(.firAfter)
    }

    private func startNextBatchFIRVerification(delaySeconds: Int) {
        guard batchFIRVerificationMode,
              !batchFIRVerificationQueue.isEmpty else { return }
        let filterID = batchFIRVerificationQueue.removeFirst()
        batchFIRVerificationCurrentFilterID = filterID
        batchFIRVerificationHandledFilterID = nil
        calibration.startFIRVerification(
            router: router,
            filterID: filterID,
            delaySeconds: delaySeconds
        )
    }

    private func continueBatchFIRVerification(after phase: FIRVerificationPhase) {
        guard batchFIRVerificationMode else { return }
        switch phase {
        case .completed:
            guard let filterID = batchFIRVerificationCurrentFilterID,
                  filterID != batchFIRVerificationHandledFilterID else { return }
            batchFIRVerificationHandledFilterID = filterID
            batchFIRVerificationCompletedCount += 1
            scheduleNextBatchFIRVerification()
        case .failed(let message):
            guard let filterID = batchFIRVerificationCurrentFilterID,
                  filterID != batchFIRVerificationHandledFilterID else { return }
            batchFIRVerificationHandledFilterID = filterID
            batchFIRVerificationFailedCount += 1
            let filter = batchFIRVerificationCurrentFilterID.flatMap { id in
                minimumPhaseFilters.first { $0.id == id }
            }
            let speaker = filter.flatMap { candidate in
                calibration.workspace.physicalSpeakers.first {
                    $0.id == candidate.physicalSpeakerID
                }
            }
            batchFIRVerificationFailures.append(
                String(
                    format: L("%@ · %@：%@", "%@ · %@: %@"),
                    speaker?.role?.shortLabel ?? "OUT",
                    speaker?.name ?? L("未知聲道", "Unknown Channel"),
                    message
                )
            )
            scheduleNextBatchFIRVerification()
        case .cancelled:
            batchFIRVerificationQueue = []
            batchFIRVerificationMode = false
            batchFIRVerificationCurrentFilterID = nil
            batchFIRVerificationHandledFilterID = nil
        default:
            break
        }
    }

    /// A batch run belongs to CalibrationWorkspaceStore, not to the visible
    /// SwiftUI subtree.  If the user leaves this page exactly when a terminal
    /// phase is published, the normal onChange observer can be recreated.  On
    /// return, replay only that unhandled terminal phase; the handled filter
    /// ID makes this idempotent and prevents double-counting.
    private func resumeBatchFIRVerificationIfNeeded() {
        guard isVisible, batchFIRVerificationMode else { return }
        switch calibration.firVerificationPhase {
        case .completed, .failed:
            continueBatchFIRVerification(after: calibration.firVerificationPhase)
        default:
            break
        }
    }

    private func scheduleNextBatchFIRVerification() {
        guard !batchFIRVerificationQueue.isEmpty else {
            batchFIRVerificationMode = false
            batchFIRVerificationCurrentFilterID = nil
            batchFIRVerificationHandledFilterID = nil
            firPlaybackMessage = batchFIRVerificationFailedCount == 0
                ? L("全聲道 After 本輪已完成；再執行一輪可形成兩次獨立驗證。", "All-Channels After pass complete; run one more pass to form two independent verifications.")
                : L("全聲道 After 本輪已跑完：成功 \(batchFIRVerificationCompletedCount)，失敗 \(batchFIRVerificationFailedCount)；可查看逐聲道原因後重測。", "All-Channels After pass finished: \(batchFIRVerificationCompletedCount) succeeded, \(batchFIRVerificationFailedCount) failed; inspect per-channel reasons before retaking.")
            return
        }
        Task { @MainActor in
            while calibration.isAnyCalibrationActive
                    || !calibration.rawESSReanalysisRunning.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard batchFIRVerificationMode else { return }
            startNextBatchFIRVerification(delaySeconds: 0)
        }
    }

    private func beforeAfterVerificationRow(
        _ filter: FIRFilterProvenance
    ) -> some View {
        let source = calibration.workspace.measurementSessions.first {
            $0.id == filter.measurementSessionID
        }
        let speakerName = calibration.workspace.physicalSpeakers.first {
            $0.id == filter.physicalSpeakerID
        }?.name ?? "Unknown speaker"
        let afterSessions = calibration.workspace.measurementSessions.filter {
            $0.appliedFIRFilterID == filter.id
                && $0.verificationSourceSessionID == filter.measurementSessionID
        }.sorted { $0.createdAt > $1.createdAt }
        let staged = router.controller.stagedFIRPlaybackDeployment?.lanes.contains {
            $0.lane.filterID == filter.id && $0.lane.mode == .correction
        } == true
        let exitEvidence = singleSpeakerDRCExitGateReport(filter)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: staged ? "shippingbox.fill" : "shippingbox")
                    .foregroundStyle(staged ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(speakerName).font(.interfaceCaption.weight(.semibold))
                    Text("\(filter.id.rawValue.prefix(8)) · \(filter.tapCount) taps · SHA \(filter.coefficientChecksum.prefix(8))")
                        .font(.interfaceCaption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(staged ? "STAGED" : L("先到 FIR 頁 Stage", "Stage on FIR Tab First"))
                    .font(.interfaceCaption2.weight(.bold))
                    .foregroundStyle(staged ? .green : .orange)
                Button(L("前往此聲道 After", "Open After for This Channel")) {
                    let channelID = calibration.activeProfile.channels.first {
                        $0.physicalSpeakerID == filter.physicalSpeakerID
                            && $0.endpoint.deviceUID == filter.endpointBinding.deviceUID
                            && $0.endpoint.channel == filter.endpointBinding.channel
                    }?.id
                    calibration.openMeasurementWorkbench(.firAfter, channelID: channelID,
                        channelIDs: channelID.map { Set([$0]) }, expectedFilterID: filter.id)
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    !staged
                        || calibration.isAnyCalibrationActive
                        || source == nil
                )
            }
            if let exitEvidence {
                singleSpeakerDRCExitEvidenceRow(exitEvidence)
            }
            if afterSessions.isEmpty {
                Text(L("尚無 after raw session；合成 fixture 只驗證判定邏輯，不會在此顯示成實機 PASS。", "No After raw session yet; synthetic fixtures test only verification logic and never appear here as on-device PASS."))
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(afterSessions) { after in
                    beforeAfterSessionResultRow(filter: filter, afterSession: after)
                }
            }
        }
        .padding(9)
        .background(Color.green.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    private func singleSpeakerDRCExitGateReport(
        _ filter: FIRFilterProvenance
    ) -> SingleSpeakerDRCExitGateReport? {
        guard !filter.isMultiPositionDesign else { return nil }
        guard let source = calibration.workspace.measurementSessions.first(where: {
            $0.id == filter.measurementSessionID
        }),
        let sourceReport = calibration.rawESSReanalysisReports[source.id],
        let sourceGate = rawESSExitGateReports.first(where: {
            $0.magnitudePassed && $0.sessionIDs.contains(source.id)
        }) else { return nil }
        return SingleSpeakerDRCExitGateAnalyzer.evaluate(
            filter: filter,
            sourceSession: source,
            sourceReanalysis: sourceReport,
            sourceExitGate: sourceGate,
            afterSessions: calibration.workspace.measurementSessions,
            afterReanalysisReports: calibration.rawESSReanalysisReports
        )
    }

    private func singleSpeakerDRCExitEvidenceRow(
        _ report: SingleSpeakerDRCExitGateReport
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Label(
                    report.passed
                        ? "0.11 EXIT EVIDENCE PASS"
                        : L("0.11 EXIT EVIDENCE 尚未完成", "0.11 EXIT EVIDENCE Incomplete"),
                    systemImage: report.passed
                        ? "checkmark.seal.fill" : "clock.badge.exclamationmark"
                )
                .font(.interfaceCaption.weight(.bold))
                .foregroundStyle(report.passed ? .green : .orange)
                Text(L(
                    "最新獨立實測 \(report.selectedAfterSessionIDs.count)／\(report.requiredAfterSessionCount)",
                    "Latest independent captures \(report.selectedAfterSessionIDs.count)/\(report.requiredAfterSessionCount)"
                ))
                .font(.interfaceCaption2.monospacedDigit())
                .foregroundStyle(.secondary)
                if let repeatability = report.repeatabilityReport {
                    Text(String(
                        format: "repeatability %.2f RMS／%.2f P95 dB · arrival %.3f ms",
                        repeatability.magnitudeRMSSpreadDB,
                        repeatability.magnitudeP95SpreadDB,
                        repeatability.arrivalSpreadMilliseconds
                    ))
                    .font(.interfaceCaption2.monospacedDigit())
                    .foregroundStyle(repeatability.magnitudePassed ? .green : .red)
                }
            }
            if let target = report.targetErrorRMSRangeDB,
               let prediction = report.predictionAgreementRMSRangeDB,
               let level = report.observedLevelShiftRangeDB {
                Text(String(
                    format: L("跨次穩定度 · target RMS Δ %.2f dB · prediction RMS Δ %.2f dB · level shift Δ %.2f dB", "Run-to-run stability · target RMS Δ %.2f dB · prediction RMS Δ %.2f dB · level shift Δ %.2f dB"),
                    target,
                    prediction,
                    level
                ))
                .font(.interfaceCaption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            if !report.failureReasons.isEmpty {
                Text(report.failureReasons.joined(separator: " · "))
                    .font(.interfaceCaption2)
                    .foregroundStyle(report.passed ? Color.secondary : Color.orange)
            }
            Text(L("Gate 固定使用最新兩次同條件 After sweep；較新的失敗不會被舊 PASS 掩蓋。", "The gate always evaluates the latest two matched-condition After sweeps; a newer failure is never masked by an older PASS."))
                .font(.interfaceCaption2)
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(
            (report.passed ? Color.green : Color.orange).opacity(0.07),
            in: RoundedRectangle(cornerRadius: 7)
        )
    }

    @ViewBuilder
    private func beforeAfterSessionResultRow(
        filter: FIRFilterProvenance,
        afterSession: MeasurementProvenance
    ) -> some View {
        let source = calibration.workspace.measurementSessions.first {
            $0.id == filter.measurementSessionID
        }
        let sourceReport = source.flatMap {
            calibration.rawESSReanalysisReports[$0.id]
        }
        let afterReport = calibration.rawESSReanalysisReports[afterSession.id]
        if afterReport == nil {
            HStack {
                Label(
                    L("\(afterSession.createdAt.formatted(date: .abbreviated, time: .shortened)) · 等待 raw reanalysis", "\(afterSession.createdAt.formatted(date: .abbreviated, time: .shortened)) · Awaiting raw reanalysis"),
                    systemImage: "hourglass"
                )
                .font(.interfaceCaption2)
                Spacer()
                Button(L("離線重分析", "Offline Reanalyze")) {
                    calibration.reanalyzeRawESSSession(afterSession.id)
                }
                .controlSize(.small)
                .disabled(calibration.rawESSReanalysisRunning.contains(afterSession.id))
            }
        } else if let source,
                  let sourceReport,
                  let afterReport,
                  let gate = rawESSExitGateReports.first(where: {
                      $0.magnitudePassed && $0.sessionIDs.contains(source.id)
                  }) {
            let evaluation: Result<BeforeAfterDRCVerificationReport, Error> = Result {
                try BeforeAfterDRCVerifier.evaluate(
                    filter: filter,
                    sourceSession: source,
                    sourceReanalysis: sourceReport,
                    sourceExitGate: gate,
                    afterSession: afterSession,
                    afterReanalysis: afterReport
                )
            }
            switch evaluation {
            case .success(let report):
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 12) {
                        Label(
                            report.passed ? "0.11 BEFORE／AFTER PASS" : "BEFORE／AFTER FAIL",
                            systemImage: report.passed
                                ? "checkmark.seal.fill" : "xmark.octagon.fill"
                        )
                        .fontWeight(.bold)
                        Text(String(
                            format: "actionable target RMS %.2f → %.2f dB",
                            report.beforeTargetErrorRMSDB,
                            report.afterTargetErrorRMSDB
                        ))
                        Text(String(
                            format: "prediction %.2f RMS／%.2f P95 dB",
                            report.predictionAgreementRMSDB,
                            report.predictionAgreementP95DB
                        ))
                        Text(String(
                            format: L("level %.2f（預期 %.2f）dB", "level %.2f (expected %.2f) dB"),
                            report.observedBroadbandLevelShiftDB,
                            report.expectedBroadbandLevelShiftDB
                        ))
                        Text(
                            "points \(report.actionableFrequencyPointCount) actionable／\(report.evaluatedFrequencyPointCount) band"
                        )
                    }
                    .font(.interfaceCaption2.monospacedDigit())
                    .foregroundStyle(report.passed ? .green : .red)
                    if !report.failureReasons.isEmpty {
                        Text(report.failureReasons.joined(separator: " · "))
                            .font(.interfaceCaption2)
                            .foregroundStyle(.red)
                    }
                    if let design = filter.minimumPhaseDesign {
                        let target = sourceReport.repeatabilityFrequencyResponse.map {
                            CalibrationFrequencyPoint(
                                frequencyHz: $0.frequencyHz,
                                magnitudeDB: design.configuration.targetCurve.gainDB(
                                    at: $0.frequencyHz
                                ),
                                phaseDegrees: 0
                            )
                        }
                        DRCResponseComparisonGraph(
                            measured: sourceReport.repeatabilityFrequencyResponse,
                            target: target,
                            predicted: afterReport.repeatabilityFrequencyResponse,
                            measuredLabel: "Before",
                            predictedLabel: "After"
                        )
                        .frame(height: 240)
                    }
                }
            case .failure(let error):
                Label(error.localizedDescription, systemImage: "xmark.octagon.fill")
                    .font(.interfaceCaption2)
                    .foregroundStyle(.red)
            }
        } else {
            Label(
                L("Before session 的 exit evidence／reanalysis 已過期；無法形成有效比較。", "Exit evidence or reanalysis for the Before session is stale; cannot form a valid comparison."),
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.interfaceCaption2)
            .foregroundStyle(.orange)
        }
    }

    private func solverSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        suffix: String,
        helpKey: String? = nil
    ) -> some View {
        HStack(spacing: 7) {
            Text(title).font(.interfaceCaption)
            Slider(value: value, in: range, step: suffix == "×" ? 0.05 : 0.5)
                .frame(minWidth: 110, maxWidth: 180)
            Text(String(format: suffix == "×" ? "%.2f %@" : "%.1f %@", value.wrappedValue, suffix))
                .font(.interfaceCaption.monospacedDigit())
                .frame(width: 62, alignment: .trailing)
        }
        .help(solverHelp(for: helpKey ?? title))
    }

    private func solverHelp(for title: String) -> String {
        switch title {
        case "maxBoost":
            return L("限制 FIR 對單一頻帶的最大正增益。自動最佳化還會受 headroom、null 分類與 loudness 目標限制；提高此值不代表建議實際提高喇叭音量。", "Caps the maximum positive FIR gain in any band. Auto-optimization is still bounded by headroom, null classification, and loudness targets; raising this limit does not recommend raising speaker volume.")
        case "maxCut":
            return L("限制 FIR 對頻帶的最大衰減。過大的 cut 會降低整體可用輸出；它不會修補房間的深 null。", "Caps maximum FIR attenuation in a band. Excessive cuts reduce usable headroom and cannot repair deep room nulls.")
        case "Deep-null":
            return L("低於此深度的窄谷傾向分類為聲學 null，降低或避免 boost；門檻不是對所有頻率都保證可修復的界線。", "Narrow dips deeper than this threshold are classified as acoustic nulls with reduced or zero boost; this threshold is not a guarantee of recoverability at every frequency.")
        case "20 Hz Bass":
            return L("調整目標曲線在 20 Hz 附近的低頻抬升；仍須受最大 boost、headroom 與 null 分類限制。LFE／SUB 使用自己的低頻策略。", "Adjusts low-frequency target lift near 20 Hz; still bounded by max boost, headroom, and null classification. LFE/SUB use their own low-frequency policy.")
        case "20 kHz Tilt":
            return L("設定高頻端的目標傾斜，不是直接改系統音量；高頻量測容易受麥克風角度與房間位置影響，應保守使用。", "Sets high-frequency target tilt rather than system volume; high-frequency measurements are sensitive to mic angle and placement—use conservatively.")
        case "20–200 Hz":
            return L("低頻修正強度；0 表示此段不追隨目標，1 表示完整追隨，再經 boost/cut、null 與平滑限制。", "Low-frequency correction strength; 0 ignores the target and 1 tracks it fully, subject to boost/cut, null, and smoothing limits.")
        case "200 Hz–1 kHz":
            return L("低中頻修正強度；調低可減少單點房間特徵被過度校正。", "Low-mid correction strength; lowering reduces over-correcting single-point room artifacts.")
        case "1–5 kHz":
            return L("中頻修正強度；此段較接近直接聲與反射混合區，降低強度可保留喇叭本身的聲音特性。", "Midrange correction strength; this band blends direct sound and early reflections—lowering it preserves the speaker's natural voicing.")
        case "5–20 kHz":
            return L("高頻修正強度；對麥克風指向與位置很敏感，預設保守。", "High-frequency correction strength; highly sensitive to microphone aim and position, conservative by default.")
        default:
            return L("此參數只影響目前選取聲道的離線 DRC 預覽；修改後需重新產生預覽，才可驗證／保存。", "This parameter affects only the offline DRC preview for the currently selected channel; regenerate the preview after changes before verifying or saving.")
        }
    }

    private func drcSolverSessionTitle(_ session: MeasurementProvenance) -> String {
        let speaker = calibration.workspace.physicalSpeakers
            .first(where: { $0.id == session.physicalSpeakerID })?.name ?? "Unknown speaker"
        let position = calibration.workspace.measurementPositions
            .first(where: { $0.id == session.measurementPositionID })?.name ?? "Unknown position"
        return "\(speaker) · \(position) · \(Int(session.sampleRate)) Hz · \(session.createdAt.formatted(date: .abbreviated, time: .shortened))"
    }

    private var linkedMeasurementSourceStatus: (message: String, passed: Bool)? {
        guard let speakerID = workspaceSession.lastLinkedMeasurementSpeakerID,
              let speaker = calibration.workspace.physicalSpeakers.first(where: { $0.id == speakerID })
        else { return nil }
        guard let sessionID = workspaceSession.linkedMeasurementSessionID(for: speakerID) else {
            return (L("共用來源目前定位在 \(speaker.name)，但尚未選定量測 session。", "Shared source is focused on \(speaker.name), but no measurement session is selected yet."), false)
        }
        guard let session = calibration.workspace.measurementSessions.first(where: { $0.id == sessionID }) else {
            return (L("共用量測來源已不存在；請在輸出校正選擇有效 session，不會自動替換。", "Shared measurement source no longer exists; select a valid session in Output Correction—never replaced automatically."), false)
        }
        if drcEligibleSessions.contains(where: { $0.id == sessionID }) {
            return (L("共用量測來源：\(drcSolverSessionTitle(session)) · FIR 幅頻 gate 通過。", "Shared measurement source: \(drcSolverSessionTitle(session)) · FIR magnitude gate PASS."), true)
        }
        if calibration.drcMagnitudeEligibleMeasurementSessionIDs.contains(sessionID) {
            return (L("共用來源：\(drcSolverSessionTitle(session)) · 幅頻 gate 通過，但不符合目前 DRC Campaign／工作範圍；不會偷偷切換來源。", "Shared source: \(drcSolverSessionTitle(session)) · Magnitude gate PASS, but outside the current DRC Campaign/workflow scope; will not silently switch sources."), false)
        }
        return (L("共用來源：\(drcSolverSessionTitle(session))；尚未通過 FIR 幅頻 gate，請查看量測證據或明確選擇其他合格 session。", "Shared source: \(drcSolverSessionTitle(session)); has not passed the FIR magnitude gate yet—inspect measurement evidence or explicitly choose another qualified session."), false)
    }

    private func resetMinimumPhaseSolverParameters() {
        let session = drcEligibleSessions.first { $0.id == drcSolverSessionID }
        let role = calibration.workspace.physicalSpeakers.first {
            $0.id == session?.physicalSpeakerID
        }?.role
        drcSolverLowerFrequency = role == .subwoofer ? 15 : 20
        drcSolverUpperFrequency = role == .lfe ? 120 : (role == .subwoofer ? 200 : 500)
        drcSolverMaximumBoostDB = 0
        drcAutoBoostCeilingDB = 8
        drcSolverMaximumCutDB = 10
        drcSolverDeepNullDB = 8
        drcSolverBassLiftDB = 3
        drcSolverTrebleDB = -2
        drcSolverTapCount = (session?.sampleRate ?? 48_000) >= 88_200 ? 8_192 : 4_096
        drcRegularizationEnabled = true
        drcLowStrength = 1
        drcLowMidStrength = 0.75
        drcMidStrength = 0.5
        drcHighStrength = 0.25
    }

    private func runAutomaticMinimumPhaseSolver() {
        guard let sessionID = drcSolverSessionID,
              let report = calibration.rawESSReanalysisReports[sessionID],
              drcEligibleSessions.contains(where: { $0.id == sessionID }),
              let headroom = currentDRCHeadroomBudget else {
            drcSolverError = L(
                "選取的 session、Matrix routing 或 headroom 尚未具備。",
                "Selected session, Matrix routing, or headroom is not ready."
            )
            return
        }
        var baseConfiguration = currentMinimumPhaseConfiguration(
            sampleRate: report.captureSampleRate,
            includeEqualLoudness: false
        )
        baseConfiguration.maximumBoostDB = drcAutoBoostCeilingDB
        let measured = report.repeatabilityFrequencyResponse
        let role = calibration.workspace.physicalSpeakers.first {
            $0.id == drcEligibleSessions.first(where: { $0.id == sessionID })?.physicalSpeakerID
        }?.role
        let equalLoudness = equalLoudnessConfiguration(for: role)
        let ledgerAtDesign = selectedDRCOutputIndex.flatMap { router.gainLedger(forOutput: $0) }
        drcSolverIsRunning = true
        drcSolverError = nil
        drcSolverSaveMessage = nil
        drcSolverResult = nil
        drcSolverResultConfiguration = nil
        drcSolverResultSessionID = nil
        drcAutoOptimizationResult = nil
        Task { @MainActor in
            do {
                let optimized = try await Task.detached(priority: .userInitiated) {
                    try DRCAutoFIROptimizer.design(
                        measuredResponse: measured,
                        baseConfiguration: baseConfiguration,
                        headroom: headroom,
                        equalLoudness: equalLoudness
                    )
                }.value
                drcSolverResult = optimized.result
                drcSolverResultConfiguration = optimized.configuration
                drcSolverGainLedger = ledgerAtDesign
                drcSolverResultSessionID = sessionID
                drcAutoOptimizationResult = optimized
                applyAutomaticConfigurationToControls(optimized.configuration)
            } catch {
                drcSolverError = error.localizedDescription
            }
            drcSolverIsRunning = false
        }
    }

    private func applyAutomaticConfigurationToControls(
        _ configuration: MinimumPhaseDRCConfiguration
    ) {
        drcSolverTapCount = configuration.tapCount
        drcSolverLowerFrequency = configuration.lowerCorrectionFrequencyHz
        drcSolverUpperFrequency = configuration.upperCorrectionFrequencyHz
        drcSolverMaximumBoostDB = configuration.maximumBoostDB
        drcSolverMaximumCutDB = configuration.maximumCutDB
        drcSolverDeepNullDB = configuration.deepNullDepthDB
        if let regularization = configuration.regularization {
            drcRegularizationEnabled = true
            drcLowStrength = regularization.strengthPoints?.first?.strength
                ?? regularization.lowFrequencyStrength
            drcLowMidStrength = regularization.strengthPoints?.dropFirst().first?.strength
                ?? regularization.lowFrequencyStrength
            drcMidStrength = regularization.strengthPoints?.dropFirst(2).first?.strength
                ?? regularization.highFrequencyStrength
            drcHighStrength = regularization.strengthPoints?.last?.strength
                ?? regularization.highFrequencyStrength
        } else {
            drcRegularizationEnabled = false
        }
    }

    private func runMinimumPhaseSolver() {
        guard let sessionID = drcSolverSessionID,
              let report = calibration.rawESSReanalysisReports[sessionID],
              drcEligibleSessions.contains(where: { $0.id == sessionID }) else {
            drcSolverError = L(
                "選取的 session 尚未通過 0.10 EXIT EVIDENCE。",
                "The selected session has not passed 0.10 EXIT EVIDENCE."
            )
            return
        }
        let role = calibration.workspace.physicalSpeakers.first {
            $0.id == drcEligibleSessions.first(where: { $0.id == sessionID })?.physicalSpeakerID
        }?.role
        let configuration = currentMinimumPhaseConfiguration(
            sampleRate: report.captureSampleRate,
            role: role
        )
        let ledgerAtDesign = selectedDRCOutputIndex.flatMap { router.gainLedger(forOutput: $0) }
        let measured = report.repeatabilityFrequencyResponse
        drcSolverIsRunning = true
        drcSolverError = nil
        drcSolverSaveMessage = nil
        drcSolverResult = nil
        drcSolverResultConfiguration = nil
        drcSolverResultSessionID = nil
        drcAutoOptimizationResult = nil
        Task { @MainActor in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try MinimumPhaseDRCSolver.design(
                        measuredResponse: measured,
                        configuration: configuration
                    )
                }.value
                drcSolverResult = result
                drcSolverResultConfiguration = configuration
                drcSolverGainLedger = ledgerAtDesign
                drcSolverResultSessionID = sessionID
            } catch {
                drcSolverError = error.localizedDescription
            }
            drcSolverIsRunning = false
        }
    }

    private func currentMinimumPhaseConfiguration(
        sampleRate: Double,
        role: CalibrationChannelRole? = nil,
        includeEqualLoudness: Bool = true
    ) -> MinimumPhaseDRCConfiguration {
        var configuration = MinimumPhaseDRCConfiguration(
            sampleRate: sampleRate,
            tapCount: drcSolverTapCount,
            lowerCorrectionFrequencyHz: drcSolverLowerFrequency,
            upperCorrectionFrequencyHz: drcSolverUpperFrequency,
            maximumBoostDB: drcSolverMaximumBoostDB,
            maximumCutDB: drcSolverMaximumCutDB,
            deepNullDepthDB: drcSolverDeepNullDB,
            targetCurve: .init(points: [
                .init(frequencyHz: 20, gainDB: drcSolverBassLiftDB),
                .init(frequencyHz: 100, gainDB: drcSolverBassLiftDB * 0.55),
                .init(frequencyHz: 1_000, gainDB: 0),
                .init(frequencyHz: 10_000, gainDB: drcSolverTrebleDB * 0.5),
                .init(frequencyHz: 20_000, gainDB: drcSolverTrebleDB)
            ])
        )
        if !StaticDRCISOPolicy.archived && includeEqualLoudness && drcAutoEqualLoudnessEnabled {
            configuration.targetCurve = EqualLoudnessPreviewModel.targetCurve(
                base: configuration.targetCurve,
                configuration: equalLoudnessConfiguration(for: role)
            )
        }
        if role?.isLowFrequency == true,
           let output = selectedDRCOutputIndex,
           let ledger = router.gainLedger(forOutput: output),
           ledger.lowFrequencyAlignmentDB != nil,
           let budget = ledger.designBudget(requestedMaximumBoostDB: configuration.maximumBoostDB) {
            configuration.maximumBoostDB = budget.permittedMaximumBoostDB
        }
        configuration.tonalTargetOwnership = .roomCorrectionOnly
        configuration.regularization = drcRegularizationEnabled
            ? .init(lowFrequencyStrength: drcLowStrength, highFrequencyStrength: drcHighStrength)
            : nil
        configuration.regularization?.strengthPoints = [
            .init(frequencyHz: 20, strength: drcLowStrength),
            .init(frequencyHz: 200, strength: drcLowMidStrength),
            .init(frequencyHz: 1_000, strength: drcMidStrength),
            .init(frequencyHz: 5_000, strength: drcHighStrength),
            .init(frequencyHz: 20_000, strength: drcHighStrength)
        ]
        return configuration
    }

    private var drcSolverCanSave: Bool {
        if let optimization = drcAutoOptimizationResult,
           optimization.headroom != currentDRCHeadroomBudget { return false }
        guard let sessionID = drcSolverSessionID,
              sessionID == drcSolverResultSessionID,
              let report = calibration.rawESSReanalysisReports[sessionID],
              let storedConfiguration = drcSolverResultConfiguration,
              let result = drcSolverResult,
              MinimumPhaseFIRAdmission.predictionPassed(result) else { return false }
        let role = calibration.workspace.physicalSpeakers.first {
            $0.id == drcEligibleSessions.first(where: { $0.id == sessionID })?.physicalSpeakerID
        }?.role
        return storedConfiguration == currentMinimumPhaseConfiguration(
            sampleRate: report.captureSampleRate,
            role: role
        ) && drcEligibleSessions.contains(where: { $0.id == sessionID })
    }

    private func saveMinimumPhaseFIR() {
        guard drcSolverCanSave,
              let sessionID = drcSolverResultSessionID,
              let configuration = drcSolverResultConfiguration,
              let result = drcSolverResult else {
            drcSolverError = L(
                "預覽已過期；請用目前設定重新產生。",
                "Preview is out of date; regenerate with the current settings."
            )
            return
        }
        do {
            let filter = try calibration.saveMinimumPhaseFIR(
                sessionID: sessionID,
                configuration: configuration,
                result: result,
                headroomDesignReceipt: drcSolverGainLedger
            )
            try router.controller.clearStagedFIRPlayback()
            firPlaybackStagedID = nil
            singlePointPlaybackFilterID = filter.id
            useAllDesignedFIRPlaybackPlan = false
            useSynchronousDRCPlaybackPlan = false
            selectedSynchronousDRCPlaybackPlan = nil
            invalidateFIRAdmissionChain()
            refreshFIRCoefficientAssets()
            firBankInputTrimDB = min(firBankInputTrimDB, result.requiredInputTrimDB)
            firBankMaximumBoostDB = max(
                firBankMaximumBoostDB,
                result.maximumRealizedBoostDB
            )
            drcSolverError = nil
            drcSolverSaveMessage = L(
                "已驗證、儲存並選取 FIR \(filter.id.rawValue.prefix(8))；舊 Stage／evidence 已清除，尚未接入播放。",
                "Verified, saved, and selected FIR \(filter.id.rawValue.prefix(8)); prior Stage and evidence cleared, not yet engaged for playback."
            )
        } catch {
            drcSolverSaveMessage = nil
            drcSolverError = L(
                "FIR admission 拒絕：\(error.localizedDescription)",
                "FIR admission rejected: \(error.localizedDescription)"
            )
        }
    }

    private func repeatabilityGroupRow(_ group: RepeatabilityGroupSummary) -> some View {
        let report = calibration.rawESSRepeatabilityReports[group.id]
        let error = calibration.rawESSRepeatabilityErrors[group.id]
        let running = calibration.rawESSRepeatabilityRunning.contains(group.id)
        let anchor = group.sessions[0]
        let speakerName = calibration.workspace.physicalSpeakers
            .first(where: { $0.id == anchor.physicalSpeakerID })?.name ?? "Unknown speaker"
        let positionName = calibration.workspace.measurementPositions
            .first(where: { $0.id == anchor.measurementPositionID })?.name ?? "Unknown position"
        let gate = RawESSExitGateAnalyzer.evaluate(
            groupID: group.id,
            sessions: group.sessions,
            reanalysisReports: group.sessions.compactMap {
                calibration.rawESSReanalysisReports[$0.id]
            },
            repeatabilityReport: report
        )
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(systemName: report?.passed == true
                    ? "checkmark.circle.fill" : "repeat.circle")
                    .foregroundStyle(report?.passed == true ? .green : .cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(speakerName) · \(positionName)")
                        .font(.interfaceCaption.weight(.semibold))
                    Text("\(group.sessions.count) sessions · \(Int(anchor.sampleRate.rounded())) Hz · \(anchor.microphoneOrientation.shortTitle)")
                        .font(.interfaceCaption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    calibration.evaluateRawESSRepeatability(containing: anchor.id)
                } label: {
                    Label(running ? L("比較中…", "Comparing…") : L("離線比較", "Offline Compare"), systemImage: "repeat")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(running)
            }
            HStack(spacing: 12) {
                Label(
                    gate.passed ? "0.10 EXIT EVIDENCE PASS" : "EXIT EVIDENCE NOT READY",
                    systemImage: gate.passed ? "checkmark.seal.fill" : "hourglass"
                )
                .fontWeight(.bold)
                Text("requirements \(gate.satisfiedRequirementCount)/\(gate.requirementCount)")
                Text("raw \(gate.completeRawSessionCount)/\(group.sessions.count)")
                Text("reanalysis \(gate.reanalysisPassCount)/\(group.sessions.count)")
                Text("timing \(gate.timingEligibleSessionCount)/\(group.sessions.count)")
            }
            .font(.interfaceCaption2.monospacedDigit())
            .foregroundStyle(gate.passed ? .green : .orange)
            if !gate.failureReasons.isEmpty {
                Text(gate.failureReasons.joined(separator: " · "))
                    .font(.interfaceCaption2)
                    .foregroundStyle(.secondary)
            }
            if let report {
                HStack(spacing: 12) {
                    Text(report.passed ? "REPEATABILITY PASS" : "REPEATABILITY FAIL")
                        .fontWeight(.bold)
                    Text(String(format: "arrival Δ %.3f ms", report.arrivalSpreadMilliseconds))
                    Text(report.polarityConsistent ? L("polarity 一致", "polarity consistent") : L("polarity 不一致", "polarity inconsistent"))
                    Text(String(format: "magnitude RMS/P95 %.2f/%.2f dB", report.magnitudeRMSSpreadDB, report.magnitudeP95SpreadDB))
                    Text(String(format: "min SNR %.1f dB", report.minimumSignalToNoiseDB))
                }
                .font(.interfaceCaption2.monospacedDigit())
                .foregroundStyle(report.passed ? .green : .red)
                if !report.failureReasons.isEmpty {
                    Text(report.failureReasons.joined(separator: " · "))
                        .font(.interfaceCaption2)
                        .foregroundStyle(.red)
                }
            }
            if let error {
                Text(error).font(.interfaceCaption2).foregroundStyle(.red)
            }
        }
        .padding(8)
        .background(Color.cyan.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
    }

    private func rawMeasurementSessionRow(_ session: MeasurementProvenance) -> some View {
        let assets = activeProfileAssets(ids: Set(session.rawAssetIDs))
        let expectedKinds: Set<String> = [
            CalibrationAssetKind.rawSweepExcitation.rawValue,
            CalibrationAssetKind.rawMicrophoneCapture.rawValue,
            CalibrationAssetKind.rawImpulseResponse.rawValue
        ]
        let complete = Set(assets.map { $0.kind.rawValue }) == expectedKinds
        let qualityPassed = (session.clippedSampleCount ?? 0) == 0
            && (session.signalToNoiseDB ?? 0) >= 20
            && (session.capturePeakDBFS ?? 0) <= -0.1
        let running = calibration.rawESSReanalysisRunning.contains(session.id)
        let report = calibration.rawESSReanalysisReports[session.id]
        let reanalysisError = calibration.rawESSReanalysisErrors[session.id]
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: complete && qualityPassed
                    ? "waveform.badge.checkmark" : "exclamationmark.triangle.fill")
                    .foregroundStyle(complete && qualityPassed ? .green : .orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Raw ESS · \(Int(session.sampleRate.rounded())) Hz · \(assets.count)/3 assets")
                        .font(.interfaceCaption.weight(.semibold))
                    if let filterID = session.appliedFIRFilterID {
                        Text(String(
                            format: "AFTER · FIR %@ · wet %.0f%% · trim %.2f dB · source %@",
                            String(filterID.rawValue.prefix(8)),
                            (session.appliedFIRWetMix ?? 0) * 100,
                            session.appliedFIRInputTrimDB ?? 0,
                            String(session.verificationSourceSessionID?.rawValue.prefix(8) ?? "—")
                        ))
                        .font(.interfaceCaption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(.green)
                    }
                    Text("\(session.endpointBinding.deviceUID) · ch \(session.endpointBinding.channel) · \(session.microphoneOrientation.shortTitle)")
                        .font(.interfaceCaption2.monospaced())
                        .lineLimit(1)
                    Text(String(
                        format: "%.1f–%.0f Hz · %.1f s · %.1f dBFS · %@",
                        session.sweepStartFrequencyHz ?? 0,
                        session.sweepEndFrequencyHz ?? 0,
                        session.sweepDurationSeconds ?? 0,
                        session.sweepLevelDBFS ?? 0,
                        session.analyzerVersion
                    ))
                    .font(.interfaceCaption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    Text(String(
                        format: "Peak %.1f dBFS · Noise %.1f dBFS · SNR %.1f dB · clipped %d",
                        session.capturePeakDBFS ?? 0,
                        session.backgroundNoiseDBFS ?? 0,
                        session.signalToNoiseDB ?? 0,
                        session.clippedSampleCount ?? 0
                    ))
                    .font(.interfaceCaption2.monospacedDigit())
                    .foregroundStyle(qualityPassed ? .green : .orange)
                }
                Spacer()
                Text(!complete
                     ? L("raw assets 不完整", "Incomplete raw assets")
                     : (qualityPassed ? L("品質 PASS", "Quality PASS") : L("品質警告", "Quality Warning")))
                    .font(.interfaceCaption2.weight(.semibold))
                    .foregroundStyle(complete && qualityPassed ? .green : .orange)
                Button {
                    calibration.reanalyzeRawESSSession(session.id)
                } label: {
                    Label(running ? L("分析中…", "Analyzing…") : L("離線重新分析", "Offline Reanalyze"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!complete || running)
            }
            if let report {
                HStack(spacing: 12) {
                    Label(
                        report.passed ? "REANALYSIS PASS" : "REANALYSIS FAIL",
                        systemImage: report.passed ? "checkmark.shield.fill" : "xmark.shield.fill"
                    )
                    Text(String(format: "arrival %.3f ms", report.arrivalMilliseconds))
                    Text(String(format: "confidence %.0f%%", report.timingConfidence * 100))
                    Text(String(format: "impulse null RMS %.2e · max %.2e", report.impulseRMSResidual, report.impulseMaximumResidual))
                    Text("SHA \(report.checksumValidatedAssetCount)/3")
                }
                .font(.interfaceCaption2.monospacedDigit())
                .foregroundStyle(report.passed ? .green : .red)
                if let drift = report.pilotClockDriftEstimate {
                    HStack(spacing: 12) {
                        Label(
                            String(format: "Pilot clock drift %+.1f ppm", drift.estimatedPartsPerMillion),
                            systemImage: drift.reliable ? "scope" : "exclamationmark.triangle.fill"
                        )
                        Text(String(
                            format: "pilot corr %.3f／%.3f · span %.2f s",
                            drift.leadingAbsoluteCorrelation,
                            drift.trailingAbsoluteCorrelation,
                            Double(drift.referenceSeparationFrames) / report.captureSampleRate
                        ))
                        if let templateSNR = drift.capturedTemplateSignalToNoiseDB {
                            Text(String(
                                format: drift.usedCapturedTemplate
                                    ? "captured template · SNR %.1f dB"
                                    : "captured template rejected · SNR %.1f dB",
                                templateSNR
                            ))
                        }
                        Text(report.timingPhaseEligible
                            ? L("timing／phase 可用", "timing/phase eligible")
                            : (drift.reliable
                                ? L("需 drift correction：timing／phase 暫停", "Drift correction needed: timing/phase held")
                                : L("pilot 不可靠：請重測", "Unreliable pilot: retake required")))
                            .fontWeight(.semibold)
                    }
                    .font(.interfaceCaption2.monospacedDigit())
                    .foregroundStyle(report.timingPhaseEligible ? .green : .orange)
                    if let correction = report.clockDriftCorrection {
                        HStack(spacing: 12) {
                            Label(
                                correction.passed ? "DRIFT CORRECTION PASS" : "DRIFT CORRECTION FAIL",
                                systemImage: correction.passed
                                    ? "checkmark.seal.fill" : "xmark.octagon.fill"
                            )
                            Text(String(
                                format: "%+.1f → residual %+.1f ppm",
                                correction.originalPartsPerMillion,
                                correction.residualPartsPerMillion
                            ))
                            Text(String(
                                format: "corrected arrival %.3f ms · confidence %.0f%%",
                                correction.correctedArrivalMilliseconds,
                                correction.correctedTimingConfidence * 100
                            ))
                        }
                        .font(.interfaceCaption2.monospacedDigit())
                        .foregroundStyle(correction.passed ? .green : .red)
                    }
                    if let correctionError = report.clockDriftCorrectionError {
                        Label(correctionError, systemImage: "xmark.octagon.fill")
                            .font(.interfaceCaption2)
                            .foregroundStyle(.red)
                    }
                } else if let drift = report.clockDriftEstimate {
                    HStack(spacing: 12) {
                        Label(
                            String(format: "ESS diagnostic drift %+.1f ppm", drift.estimatedPartsPerMillion),
                            systemImage: drift.reliable ? "clock.badge.checkmark" : "clock.badge.exclamationmark"
                        )
                        Text(String(
                            format: "R² %.3f · residual %.1f µs · corr %.3f",
                            drift.regressionRSquared,
                            drift.residualRMSMicroseconds,
                            drift.medianAbsoluteCorrelation
                        ))
                        Text(report.timingPhaseEligible
                            ? L("timing／phase 可用", "timing/phase eligible")
                            : (drift.reliable
                                ? L("尚未校正：timing／phase 暫停", "Uncorrected: timing/phase held")
                                : L("估測不可靠：請延長 sweep 或重測", "Unreliable estimate: lengthen sweep or retake")))
                            .fontWeight(.semibold)
                    }
                    .font(.interfaceCaption2.monospacedDigit())
                    .foregroundStyle(report.timingPhaseEligible ? .green : .orange)
                }
            }
            if let reanalysisError {
                Text(reanalysisError)
                    .font(.interfaceCaption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(7)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
    }

    private func activeProfileAssets(ids: Set<UUID>) -> [CalibrationAsset] {
        var seenAssetIDs = Set<UUID>()
        return calibration.workspace.profiles
            .flatMap(\.assets)
            .filter { ids.contains($0.id) && seenAssetIDs.insert($0.id).inserted }
    }

    private func filterCompatibilityRow(_ filter: FIRFilterProvenance) -> some View {
        let measurements = Dictionary(
            uniqueKeysWithValues: calibration.workspace.measurementSessions.map { ($0.id, $0) }
        )
        let assetIDs = Set(firAssetValidations.compactMap { $0.validatedAsset?.calibrationAssetID })
        let speaker = calibration.workspace.physicalSpeakers.first { $0.id == filter.physicalSpeakerID }
        let context = FIRPlaybackContext(
            physicalSpeakerID: speaker?.id ?? filter.physicalSpeakerID,
            endpointBinding: speaker?.endpointBinding ?? filter.endpointBinding,
            sampleRate: router.configuration.sampleRate,
            outputChannelCount: 1,
            availableMeasurements: measurements,
            availableCoefficientAssetIDs: assetIDs
        )
        let result = filter.compatibility(with: context)
        let assetValidation = firAssetValidations.first { $0.filterID == filter.id }
        return HStack(alignment: .top) {
            Image(systemName: result.isCompatible ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .foregroundStyle(result.isCompatible ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(filter.id.rawValue).font(.interfaceCaption.monospaced()).lineLimit(1)
                if let design = filter.minimumPhaseDesign {
                    Text(String(
                        format: "%@ · %d taps · realized +%.2f dB · trim %.2f dB · prediction %.3f max dB",
                        filter.solverVersion,
                        filter.tapCount,
                        design.maximumRealizedBoostDB,
                        design.requiredInputTrimDB,
                        design.maximumPredictionErrorDB
                    ))
                    .font(.interfaceCaption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                } else {
                    Text("\(filter.solverVersion) · \(filter.tapCount) taps")
                        .font(.interfaceCaption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let error = assetValidation?.errorMessage {
                    Text(error).font(.interfaceCaption2).foregroundStyle(.red)
                }
            }
            Spacer()
            Text(result.isCompatible ? L("可啟用", "Eligible") : result.issues.map(\.title).joined(separator: " · "))
                .font(.interfaceCaption)
                .foregroundStyle(result.isCompatible ? .green : .red)
        }
    }

    private func createMultiPositionCampaign(_ preset: MultiPositionCapturePreset) {
        let id = calibration.addMultiPositionCaptureCampaign(
            preset: preset,
            physicalSpeakerIDs: multiPositionEligibleSpeakers.map(\.id),
            sampleRate: router.configuration.sampleRate
        )
        selectedMultiPositionCampaignID = id
    }

    private func rebindMultiPositionCampaign(_ campaign: MultiPositionCaptureCampaign) {
        let profile = calibration.activeProfile
        let orientation = profile.microphoneOrientation ?? .ninetyDegrees
        let calibrationID = orientation == .onAxis
            ? profile.regularCalibrationAssetID : profile.ninetyDegreeCalibrationAssetID
        calibration.updateMultiPositionCaptureCampaign(id: campaign.id) {
            $0.profileID = profile.id
            $0.sampleRate = router.configuration.sampleRate
            $0.microphoneInputDeviceUID = profile.measurementInputDeviceUID ?? ""
            $0.microphoneCalibrationAssetID = calibrationID
            $0.microphoneOrientation = orientation
        }
    }

    private func multiPositionCapturePlan(
        _ campaign: MultiPositionCaptureCampaign
    ) -> MultiPositionCapturePlan {
        var plan = MultiPositionCapturePlanner.makePlan(
            campaign: campaign,
            activeProfileID: calibration.activeProfile.id,
            speakers: calibration.workspace.physicalSpeakers,
            positions: calibration.workspace.measurementPositions,
            sessions: calibration.workspace.measurementSessions,
            calibrationAssets: calibration.activeProfile.assets,
            availableRawAssetIDs: calibration.availableRawMeasurementAssetIDs(),
            reanalysisReports: calibration.rawESSReanalysisReports
        )
        let availableSpeakerIDs = Set(multiPositionEligibleSpeakers.map(\.id))
        let profile = calibration.activeProfile
        let orientation = profile.microphoneOrientation ?? .ninetyDegrees
        let calibrationID = orientation == .onAxis
            ? profile.regularCalibrationAssetID : profile.ninetyDegreeCalibrationAssetID
        if abs(campaign.sampleRate - router.configuration.sampleRate) >= 0.5
            || campaign.microphoneInputDeviceUID != profile.measurementInputDeviceUID
            || campaign.microphoneOrientation != orientation
            || campaign.microphoneCalibrationAssetID != calibrationID {
            plan.issues.append(.init(
                id: "current-capture-settings",
                message: L("目前引擎／麥克風條件與 Campaign 不符，請恢復原設定或重新綁定。", "Current engine/microphone conditions do not match the Campaign; restore original settings or rebind."),
                isBlocking: true
            ))
        }
        for speakerID in campaign.physicalSpeakerIDs
            where !availableSpeakerIDs.contains(speakerID) {
            let speakerName = calibration.workspace.physicalSpeakers.first {
                $0.id == speakerID
            }?.name ?? speakerID.rawValue
            plan.issues.append(.init(
                id: "routing-unavailable-\(speakerID.rawValue)",
                message: L("\(speakerName) 目前未指派、輸出裝置未勾選，或 Matrix 沒有 routing。", "\(speakerName) is unassigned, its output device is not selected, or it has no Matrix routing."),
                isBlocking: true
            ))
        }
        return plan
    }

    private func multiPositionSpeakerBinding(
        campaignID: UUID,
        speakerID: PhysicalSpeakerID
    ) -> Binding<Bool> {
        Binding(
            get: {
                calibration.workspace.multiPositionCaptureCampaigns.first {
                    $0.id == campaignID
                }?.physicalSpeakerIDs.contains(speakerID) == true
            },
            set: { included in
                calibration.updateMultiPositionCaptureCampaign(id: campaignID) { campaign in
                    if included {
                        if !campaign.physicalSpeakerIDs.contains(speakerID) {
                            campaign.physicalSpeakerIDs.append(speakerID)
                        }
                    } else {
                        campaign.physicalSpeakerIDs.removeAll { $0 == speakerID }
                    }
                }
            }
        )
    }


    private func multiPositionTarget(
        speakerID: PhysicalSpeakerID
    ) -> LevelCalibrationTarget? {
        guard let speaker = calibration.workspace.physicalSpeakers.first(where: {
            $0.id == speakerID
        }),
        let endpoint = speaker.endpointBinding,
        let output = matrixOutputIndex(endpoint),
        isMatrixOutputRouted(output),
        let channel = calibration.activeProfile.channels.first(where: {
            $0.physicalSpeakerID == speakerID
                && $0.endpoint.deviceUID == endpoint.deviceUID
                && $0.endpoint.channel == endpoint.channel
                && abs($0.endpoint.sampleRate - router.configuration.sampleRate) < 0.5
        }),
        channel.isIncluded else { return nil }
        let role = speaker.role ?? channel.role ?? .unassigned
        guard role != .unassigned else { return nil }
        return .init(
            channelID: channel.id,
            displayName: "\(role.shortLabel) · \(channel.deviceName) · \(channel.channelName)",
            outputIndex: output,
            role: role
        )
    }

    private func matrixOutputIndex(_ endpoint: PhysicalSpeakerEndpointBinding) -> Int? {
        var offset = 0
        for uid in router.configuration.selectedOutputDeviceUIDs {
            guard let device = router.catalog.devices.first(where: { $0.uid == uid }) else {
                return nil
            }
            if uid == endpoint.deviceUID,
               (1...device.outputChannelCount).contains(endpoint.channel) {
                return offset + endpoint.channel - 1
            }
            offset += device.outputChannelCount
        }
        return nil
    }

    private func isMatrixOutputRouted(_ output: Int) -> Bool {
        let inputs = router.configuration.matrixInputCount
        guard inputs > 0,
              output >= 0,
              output < router.configuration.matrixOutputCount else { return false }
        let start = output * inputs
        let end = min(start + inputs, router.configuration.matrixGains.count)
        return start < end
            && router.configuration.matrixGains[start..<end].contains {
                abs($0) > 0.000_001
            }
    }

    private func endpointIsAvailable(_ speaker: PhysicalSpeaker) -> Bool {
        guard let binding = speaker.endpointBinding,
              let device = router.catalog.devices.first(where: { $0.uid == binding.deviceUID }) else { return false }
        return binding.channel <= device.outputChannelCount
    }

    private func assignedDevice(_ speaker: PhysicalSpeaker) -> AudioDeviceDescriptor? {
        guard let uid = speaker.endpointBinding?.deviceUID else { return nil }
        return outputDevices.first { $0.uid == uid }
    }

    private func deviceAssignmentOptions(for speaker: PhysicalSpeaker) -> [AudioDeviceDescriptor] {
        guard let current = assignedDevice(speaker),
              !assignableOutputDevices.contains(where: { $0.uid == current.uid }) else {
            return assignableOutputDevices
        }
        return [current] + assignableOutputDevices
    }

    private func empty(_ text: String) -> some View {
        Text(text)
            .font(.interfaceCaption)
            .foregroundStyle(.secondary)
            .padding(.vertical, 5)
    }

    private func speakerNameBinding(_ id: PhysicalSpeakerID) -> Binding<String> {
        Binding(
            get: { calibration.workspace.physicalSpeakers.first(where: { $0.id == id })?.name ?? "" },
            set: { value in calibration.updatePhysicalSpeaker(id: id) { $0.name = value } }
        )
    }

    private func speakerRoleBinding(_ id: PhysicalSpeakerID) -> Binding<CalibrationChannelRole> {
        Binding(
            get: { calibration.workspace.physicalSpeakers.first(where: { $0.id == id })?.role ?? .unassigned },
            set: { value in calibration.updatePhysicalSpeaker(id: id) { $0.role = value } }
        )
    }

    private func speakerDeviceBinding(_ id: PhysicalSpeakerID) -> Binding<String?> {
        Binding(
            get: {
                calibration.workspace.physicalSpeakers
                    .first(where: { $0.id == id })?.endpointBinding?.deviceUID
            },
            set: { uid in
                calibration.updatePhysicalSpeaker(id: id) { speaker in
                    guard let uid,
                          let device = deviceAssignmentOptions(for: speaker).first(where: { $0.uid == uid }) else {
                        speaker.endpointBinding = nil
                        return
                    }
                    let oldChannel = speaker.endpointBinding?.channel ?? 1
                    speaker.endpointBinding = .init(
                        deviceUID: uid,
                        channel: min(device.outputChannelCount, max(1, oldChannel))
                    )
                }
            }
        )
    }

    private func speakerChannelBinding(_ id: PhysicalSpeakerID) -> Binding<Int> {
        Binding(
            get: {
                calibration.workspace.physicalSpeakers
                    .first(where: { $0.id == id })?.endpointBinding?.channel ?? 1
            },
            set: { channel in
                calibration.updatePhysicalSpeaker(id: id) { speaker in
                    guard let uid = speaker.endpointBinding?.deviceUID,
                          let device = outputDevices.first(where: { $0.uid == uid }) else { return }
                    speaker.endpointBinding = .init(
                        deviceUID: uid,
                        channel: min(device.outputChannelCount, max(1, channel))
                    )
                }
            }
        )
    }

    private func positionNameBinding(_ id: MeasurementPositionID) -> Binding<String> {
        Binding(
            get: { calibration.workspace.measurementPositions.first(where: { $0.id == id })?.name ?? "" },
            set: { value in calibration.updateMeasurementPosition(id: id) { $0.name = value } }
        )
    }

    private func positionKindBinding(_ id: MeasurementPositionID) -> Binding<MeasurementPositionKind> {
        Binding(
            get: { calibration.workspace.measurementPositions.first(where: { $0.id == id })?.kind ?? .secondary },
            set: { value in calibration.updateMeasurementPosition(id: id) { $0.kind = value } }
        )
    }

    private func setPose(_ pose: ListenerPose?, positionID: MeasurementPositionID) {
        calibration.updateMeasurementPosition(id: positionID) { $0.listenerPose = pose }
    }

    private func poseField(
        _ label: String,
        unit: String,
        positionID: MeasurementPositionID,
        keyPath: WritableKeyPath<ListenerPose, Double>
    ) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.interfaceCaption).foregroundStyle(.secondary)
            TextField(
                label,
                value: poseValueBinding(positionID, keyPath: keyPath),
                format: .number.precision(.fractionLength(2))
            )
            .textFieldStyle(.roundedBorder)
            .frame(width: 64)
            Text(unit).font(.interfaceCaption).foregroundStyle(.secondary)
        }
    }

    private func poseValueBinding(
        _ id: MeasurementPositionID,
        keyPath: WritableKeyPath<ListenerPose, Double>
    ) -> Binding<Double> {
        Binding(
            get: {
                calibration.workspace.measurementPositions
                    .first(where: { $0.id == id })?.listenerPose?[keyPath: keyPath] ?? 0
            },
            set: { value in
                calibration.updateMeasurementPosition(id: id) { position in
                    var pose = position.listenerPose ?? .init()
                    pose[keyPath: keyPath] = value
                    position.listenerPose = pose
                }
            }
        )
    }
}

private struct DRCNullClassificationStrip: View {
    @Environment(\.appLanguage) private var appLanguage
    let report: DRCNullClassificationReport

    var body: some View {
        GeometryReader { _ in
            Canvas { context, size in
                guard !report.points.isEmpty else { return }
                let firstFrequency = report.points.first?.frequencyHz ?? 20
                let lastFrequency = report.points.last?.frequencyHz ?? firstFrequency * 2
                let minimumLog = log10(max(1, firstFrequency))
                let maximumLog = log10(max(firstFrequency * 1.01, lastFrequency))
                let span = max(0.001, maximumLog - minimumLog)
                for point in report.points {
                    let start = (log10(max(1, point.frequencyHz)) - minimumLog) / span
                    let nextFrequency = report.points.first {
                        $0.frequencyHz > point.frequencyHz
                    }?.frequencyHz ?? lastFrequency
                    let end = (log10(max(1, nextFrequency)) - minimumLog) / span
                    let rect = CGRect(
                        x: size.width * start,
                        y: 0,
                        width: max(1, size.width * max(0.002, end - start)),
                        height: size.height
                    )
                    context.fill(
                        Path(rect),
                        with: .color(color(for: point.classification).opacity(0.90))
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.15)))
        }
        .accessibilityLabel(L("聲學 null 分類頻率帶", "Acoustic null classification frequency strip", language: appLanguage))
    }

    private func color(for classification: DRCNullClassificationKind) -> Color {
        switch classification {
        case .normal: return .gray
        case .recoverable: return .cyan
        case .deepNull: return .red
        case .spatiallyUnstable: return .orange
        }
    }
}

private struct SoakStageBreakdownView: View {
    let evidence: FIRPlaybackSoakEvidence

    private var stages: [(String, Double, Color)] {
        [
            ("Input", evidence.polledP99InputStageMicroseconds, .blue),
            ("Matrix", evidence.polledP99MatrixStageMicroseconds, .cyan),
            ("FIR + Trim", evidence.polledP99FIRStageMicroseconds, .purple),
            ("Copy", evidence.polledP99PrimaryCopyStageMicroseconds, .green),
            ("Shadow", evidence.polledP99ShadowStageMicroseconds, .yellow),
            ("Secondary", evidence.polledP99SecondaryStageMicroseconds, .orange)
        ]
    }

    private var maximum: Double {
        max(stages.map(\.1).max() ?? 0, 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Callback stage P99")
                .font(.interfaceCaption2.weight(.semibold))
            ForEach(Array(stages.enumerated()), id: \.offset) { _, stage in
                HStack(spacing: 6) {
                    Text(stage.0).frame(width: 62, alignment: .trailing)
                    GeometryReader { geometry in
                        Capsule()
                            .fill(stage.2.opacity(0.85))
                            .frame(width: max(2, geometry.size.width * stage.1 / maximum))
                    }
                    .frame(height: 6)
                    Text(String(format: "%.1f µs", stage.1))
                        .frame(width: 70, alignment: .trailing)
                }
            }
        }
        .font(.interfaceCaption2.monospacedDigit())
        .padding(7)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct FIRBankRealtimeCostSheet: View {
    @Environment(\.appLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    let report: FIRBankRealtimeCostReport
    let previousReport: FIRBankRealtimeCostReport?
    let abReport: FIRComplexMACABReport?
    let shadowSnapshot: FIRShadowIOProcProbeSnapshot?
    let admissionEvidence: FIRAdmissionEvidence?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Realtime FIR Bank Cost")
                        .font(.interfaceTitle2.weight(.semibold))
                    Text("\(report.laneCount) lanes · \(Int(report.sampleRate / 1_000)) kHz · \(report.callbackFrames) frames · \(report.tapCount) taps · P\(report.partitionSize)")
                        .font(.interfaceCaption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("關閉", "Close", language: appLanguage)) { dismiss() }
            }

            VStack(spacing: 10) {
                ForEach(report.results) { result in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.mode.title)
                                .font(.interfaceCallout.weight(.semibold))
                            Text("\(result.callbackCount) callbacks")
                                .font(.interfaceCaption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 190, alignment: .leading)
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(
                                value: min(result.p99DeadlineUtilizationPercent, 100),
                                total: 100
                            )
                            .tint(result.p99DeadlineUtilizationPercent < 50 ? .green : .orange)
                            Text(String(
                                format: "deadline avg %.1f%% · P99 %.1f%% · max %.1f%%",
                                result.averageDeadlineUtilizationPercent,
                                result.p99DeadlineUtilizationPercent,
                                result.maximumDeadlineUtilizationPercent
                            ))
                            .font(.interfaceCaption2.monospacedDigit())
                        }
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(String(format: "avg %.1f µs", result.averageMicroseconds))
                            Text(String(
                                format: "P50 %.1f · P95 %.1f · P99 %.1f · max %.1f µs",
                                result.p50Microseconds,
                                result.p95Microseconds,
                                result.p99Microseconds,
                                result.maximumMicroseconds
                            ))
                            .foregroundStyle(.secondary)
                            Text("\(result.simulatedDeadlineMissCount) simulated misses")
                                .foregroundStyle(result.simulatedDeadlineMissCount == 0 ? .green : .orange)
                        }
                        .font(.interfaceCaption2.monospacedDigit())
                        .frame(width: 285, alignment: .trailing)
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                }
            }

            HStack(spacing: 12) {
                costDelta(
                    L("平行 FIR＋mix 增量", "Parallel FIR + Mix Delta", language: appLanguage),
                    value: report.parallelCorrectionIncrementPercent
                )
                costDelta(
                    L("4× estimator 增量", "4× Estimator Delta", language: appLanguage),
                    value: report.peakEstimatorIncrementPercent
                )
                costDelta(
                    L("相較上次 4× P99", "vs. Previous 4× P99", language: appLanguage),
                    value: historyP99Delta
                )
            }

            if let ab = abReport {
                GroupBox("Scalar ↔︎ vDSP complex MAC A/B") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            backendTiming("Scalar", timing: ab.scalar, color: .orange)
                            backendTiming("vDSP_zvma", timing: ab.vdsp, color: .cyan)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Numerical null")
                                    .font(.interfaceCaption.weight(.semibold))
                                Text(String(
                                    format: "RMS %.2e\nmax %.2e",
                                    ab.residualRMS,
                                    ab.maximumResidual
                                ))
                                .font(.interfaceCaption.monospacedDigit())
                                .foregroundStyle(ab.numericalTolerancePassed ? .green : .red)
                            }
                            .padding(9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        }
                        Text(ab.decision)
                            .font(.interfaceCaption.weight(.bold))
                            .foregroundStyle(ab.decision.hasPrefix("CANDIDATE") ? .green : .orange)
                    }
                    .padding(6)
                }
            }

            if let shadow = shadowSnapshot, shadow.state == .complete {
                GroupBox("Real primary-output IOProc · Shadow evidence") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            costDelta(
                                "Shadow FIR P99",
                                valueText: String(format: "%.1f µs", shadow.probeP99Microseconds),
                                color: .cyan
                            )
                            costDelta(
                                "Full callback P99",
                                valueText: String(
                                    format: "%.1f µs · %.1f%%",
                                    shadow.fullCallbackP99Microseconds,
                                    shadow.fullCallbackP99DeadlineUtilizationPercent
                                ),
                                color: shadow.passed ? .green : .orange
                            )
                            costDelta(
                                "Deadline misses",
                                valueText: "\(shadow.deadlineMissCount)",
                                color: shadow.deadlineMissCount == 0 ? .green : .red
                            )
                        }
                        HStack {
                            Label(
                                shadow.passed ? "SHADOW PASS" : "SHADOW FAIL",
                                systemImage: shadow.passed
                                    ? "checkmark.shield.fill" : "xmark.shield.fill"
                            )
                            .foregroundStyle(shadow.passed ? .green : .red)
                            Text("\(shadow.backend.title) · \(shadow.completedCallbackCount)/\(shadow.targetCallbackCount) callbacks · \(shadow.lastFrameCount) frames")
                                .font(.interfaceCaption.monospacedDigit())
                            Spacer()
                            if let evidence = admissionEvidence {
                                Text("SHA-256 \(evidence.integritySHA256.prefix(12))…")
                                    .font(.interfaceCaption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.interfaceCaption.weight(.semibold))
                    }
                    .padding(6)
                }
            }

            GroupBox(L("vDSP 決策", "vDSP Decision", language: appLanguage)) {
                VStack(alignment: .leading, spacing: 7) {
                    Label(L("FFT／IFFT：已使用 Accelerate vDSP_DFT，M4 由系統自動選用 Apple Silicon 最佳化。", "FFT / IFFT: Uses Accelerate vDSP_DFT, with Apple Silicon optimization selected automatically on M4.", language: appLanguage), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Label(L("待 A/B：頻域 complex MAC、dry/wet crossfade、4× windowed-sinc FIR。", "Pending A/B: frequency-domain complex MAC, dry/wet crossfade, 4× windowed-sinc FIR.", language: appLanguage), systemImage: "arrow.triangle.branch")
                        .foregroundStyle(.cyan)
                    Text(report.recommendation)
                        .font(.interfaceCallout.weight(.semibold))
                    Text(L("這是一般背景執行緒的離線 wall-clock 結果；P99 適合比較實作，maximum 可能包含 macOS 排程暫停，不能當成真實 Core Audio underrun 證據。", "These are offline wall-clock measurements on a background thread; P99 is suitable for comparing implementations, while max may include macOS scheduling preemptions and is not evidence of real Core Audio underruns.", language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }
                Spacer()
            }
            .padding(20)
        }
        .frame(minWidth: 900, minHeight: 720)
    }

    private func costDelta(_ title: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.interfaceCaption.weight(.semibold))
            Text(value.map { String(format: "%+.1f%%", $0) } ?? "—")
                .font(.interfaceTitle3.monospacedDigit().weight(.bold))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private func costDelta(_ title: String, valueText: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.interfaceCaption.weight(.semibold))
            Text(valueText).font(.interfaceTitle3.monospacedDigit().weight(.bold))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private var historyP99Delta: Double? {
        guard let current = report.result(.correctionWithPeakEstimator)?.p99Microseconds,
              let previous = previousReport?.result(.correctionWithPeakEstimator)?.p99Microseconds,
              previous > 0 else { return nil }
        return (current / previous - 1) * 100
    }

    private func backendTiming(
        _ title: String,
        timing: FIRComplexMACABTiming,
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.interfaceCaption.weight(.semibold))
            Text(String(
                format: "avg %.1f µs · P95 %.1f µs\nP99 %.1f µs · %.1f%% deadline",
                timing.averageMicroseconds,
                timing.p95Microseconds,
                timing.p99Microseconds,
                timing.p99DeadlineUtilizationPercent
            ))
            .font(.interfaceCaption2.monospacedDigit())
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct MatrixMixMicrobenchmarkSheet: View {
    @Environment(\.appLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    let report: MatrixMixMicrobenchmarkReport

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Matrix Backend Crossover")
                            .font(.interfaceTitle2.weight(.semibold))
                        Text("\(report.inputChannelCount) IN × \(report.outputChannelCount) OUT · \(Int(report.sampleRate / 1_000)) kHz · \(report.callbackFrames) frames · \(report.callbackCountPerScenario) callbacks/scenario")
                            .font(.interfaceCaption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("關閉", "Close", language: appLanguage)) { dismiss() }
                }
                ForEach(report.scenarios) { scenario in
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text(scenario.title).font(.interfaceHeadline)
                            Text(String(
                                format: "%d/%d active · %.1f%%",
                                scenario.activeCrosspointCount,
                                scenario.totalCrosspointCount,
                                scenario.densityPercent
                            ))
                            .font(.interfaceCaption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            Spacer()
                            Label(
                                scenario.numericalTolerancePassed ? "NULL PASS" : "NULL FAIL",
                                systemImage: scenario.numericalTolerancePassed
                                    ? "checkmark.circle.fill" : "xmark.circle.fill"
                            )
                            .foregroundStyle(scenario.numericalTolerancePassed ? .green : .red)
                        }
                        ForEach(scenario.timings, id: \.backend) { timing in
                            HStack(spacing: 12) {
                                Text(timing.backend.title)
                                    .font(.interfaceCaption.weight(.semibold))
                                    .frame(width: 100, alignment: .leading)
                                ProgressView(
                                    value: timing.p99Microseconds,
                                    total: max(0.001, scenario.timings.map(\.p99Microseconds).max() ?? 1)
                                )
                                .tint(timing.backend == scenario.fastestP99Backend ? .green : .cyan)
                                Text(String(
                                    format: "avg %.2f µs · P95 %.2f · P99 %.2f · %.2f%% deadline",
                                    timing.averageMicroseconds,
                                    timing.p95Microseconds,
                                    timing.p99Microseconds,
                                    timing.p99DeadlineUtilizationPercent
                                ))
                                .font(.interfaceCaption2.monospacedDigit())
                                .frame(width: 340, alignment: .trailing)
                            }
                        }
                        Text(String(
                            format: "Residual max: sparse %.2e · vDSP %.2e · BLAS %.2e",
                            scenario.sparseMaximumResidual,
                            scenario.vdspMaximumResidual,
                            scenario.blasMaximumResidual
                        ))
                        .font(.interfaceCaption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                }
                Text(report.recommendation)
                    .font(.interfaceCallout.weight(.semibold))
                    .foregroundStyle(.cyan)
                Text(L("這是 Matrix multiply microkernel，不含目前 production renderer 的 gain ramp、校準訊號、delay、all-pass、clipping 與 meter。只有候選 backend 整合完整 callback 並通過真實 IOProc soak 後，才可成為預設。", "This is a Matrix multiply microkernel benchmark excluding the production renderer's gain ramps, calibration signals, delay, all-pass, clipping, and meters. A candidate backend can become the default only after full callback integration and a passing real IOProc soak.", language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
        }
        .frame(minWidth: 900, minHeight: 660)
    }
}

private struct FIRImpulseGraph: View {
    let samples: [Float]

    var body: some View {
        Canvas { context, size in
            guard samples.count > 1 else { return }
            let midY = size.height * 0.5
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: midY))
            axis.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(axis, with: .color(.secondary.opacity(0.35)), lineWidth: 1)
            let barWidth = size.width / CGFloat(samples.count)
            for (index, sample) in samples.enumerated() where abs(sample) > 0.000_001 {
                let x = (CGFloat(index) + 0.5) * barWidth
                var impulse = Path()
                impulse.move(to: CGPoint(x: x, y: midY))
                impulse.addLine(to: CGPoint(x: x, y: midY - CGFloat(sample) * midY * 0.85))
                context.stroke(impulse, with: .color(.cyan), lineWidth: max(2, barWidth * 0.5))
            }
        }
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct FIRCrossfadeGraph: View {
    let output: [Float]
    let bankBMix: [Float]

    var body: some View {
        Canvas { context, size in
            guard output.count > 1, output.count == bankBMix.count else { return }
            let midY = size.height * 0.5
            var zero = Path()
            zero.move(to: CGPoint(x: 0, y: midY))
            zero.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(zero, with: .color(.secondary.opacity(0.25)), lineWidth: 1)

            func x(_ index: Int) -> CGFloat {
                CGFloat(index) / CGFloat(output.count - 1) * size.width
            }
            var outputPath = Path()
            outputPath.move(to: CGPoint(
                x: x(0),
                y: midY - CGFloat(output[0]) * midY * 0.9
            ))
            var mixPath = Path()
            mixPath.move(to: CGPoint(
                x: x(0),
                y: size.height - CGFloat(bankBMix[0]) * size.height
            ))
            for index in 1..<output.count {
                outputPath.addLine(to: CGPoint(
                    x: x(index),
                    y: midY - CGFloat(output[index]) * midY * 0.9
                ))
                mixPath.addLine(to: CGPoint(
                    x: x(index),
                    y: size.height - CGFloat(bankBMix[index]) * size.height
                ))
            }
            context.stroke(outputPath, with: .color(.cyan), lineWidth: 2)
            context.stroke(mixPath, with: .color(.orange), lineWidth: 1.5)
            context.draw(
                Text("Output").font(.interfaceCaption2.weight(.semibold)).foregroundStyle(.cyan),
                at: CGPoint(x: 8, y: 8),
                anchor: .topLeading
            )
            context.draw(
                Text("Bank B mix").font(.interfaceCaption2.weight(.semibold)).foregroundStyle(.orange),
                at: CGPoint(x: 62, y: 8),
                anchor: .topLeading
            )
        }
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.10)))
    }
}

struct DRCResponseComparisonGraph: View {
    let measured: [CalibrationFrequencyPoint]
    let target: [CalibrationFrequencyPoint]
    let predicted: [CalibrationFrequencyPoint]
    var measuredLabel = "Measured"
    var predictedLabel = "Predicted"

    var body: some View {
        Canvas { context, size in
            let left = 48.0
            let right = 14.0
            let top = 20.0
            let bottom = 30.0
            let width = max(1, size.width - left - right)
            let height = max(1, size.height - top - bottom)
            let minimumFrequency = 20.0
            let maximumFrequency = 20_000.0
            let minimumDB = -30.0
            let maximumDB = 15.0

            func x(_ frequency: Double) -> Double {
                let ratio = log(max(minimumFrequency, frequency) / minimumFrequency)
                    / log(maximumFrequency / minimumFrequency)
                return left + min(1, max(0, ratio)) * width
            }
            func y(_ magnitude: Double) -> Double {
                let ratio = (magnitude - minimumDB) / (maximumDB - minimumDB)
                return top + (1 - min(1, max(0, ratio))) * height
            }
            for value in stride(from: minimumDB, through: maximumDB, by: 5) {
                var line = Path()
                line.move(to: CGPoint(x: left, y: y(value)))
                line.addLine(to: CGPoint(x: left + width, y: y(value)))
                context.stroke(
                    line,
                    with: .color(value == 0 ? .primary.opacity(0.32) : .primary.opacity(0.08)),
                    lineWidth: value == 0 ? 1.1 : 0.7
                )
                context.draw(
                    Text("\(Int(value))").font(.interfaceCaption2).foregroundStyle(.secondary),
                    at: CGPoint(x: left - 7, y: y(value)),
                    anchor: .trailing
                )
            }
            for (frequency, label) in [
                (20.0, "20"), (50, "50"), (100, "100"), (200, "200"),
                (500, "500"), (1_000, "1k"), (2_000, "2k"),
                (5_000, "5k"), (10_000, "10k"), (20_000, "20k")
            ] {
                var line = Path()
                line.move(to: CGPoint(x: x(frequency), y: top))
                line.addLine(to: CGPoint(x: x(frequency), y: top + height))
                context.stroke(line, with: .color(.primary.opacity(0.08)), lineWidth: 0.7)
                context.draw(
                    Text(label).font(.interfaceCaption2).foregroundStyle(.secondary),
                    at: CGPoint(x: x(frequency), y: top + height + 15)
                )
            }
            draw(measured, color: .cyan, width: 1.6, context: &context, x: x, y: y)
            draw(target, color: .orange, width: 1.6, context: &context, x: x, y: y)
            draw(predicted, color: .green, width: 2.4, context: &context, x: x, y: y)
            context.draw(
                Text(measuredLabel).font(.interfaceCaption2.weight(.semibold)).foregroundStyle(.cyan),
                at: CGPoint(x: left, y: 5), anchor: .leading
            )
            context.draw(
                Text("Target").font(.interfaceCaption2.weight(.semibold)).foregroundStyle(.orange),
                at: CGPoint(x: left + 76, y: 5), anchor: .leading
            )
            context.draw(
                Text(predictedLabel).font(.interfaceCaption2.weight(.semibold)).foregroundStyle(.green),
                at: CGPoint(x: left + 132, y: 5), anchor: .leading
            )
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.10)))
    }

    private func draw(
        _ points: [CalibrationFrequencyPoint],
        color: Color,
        width: CGFloat,
        context: inout GraphicsContext,
        x: (Double) -> Double,
        y: (Double) -> Double
    ) {
        let visible = points.filter { (20...20_000).contains($0.frequencyHz) }
            .sorted { $0.frequencyHz < $1.frequencyHz }
        guard let first = visible.first else { return }
        var path = Path()
        path.move(to: CGPoint(x: x(first.frequencyHz), y: y(first.magnitudeDB)))
        for point in visible.dropFirst() {
            path.addLine(to: CGPoint(x: x(point.frequencyHz), y: y(point.magnitudeDB)))
        }
        context.stroke(path, with: .color(color), lineWidth: width)
    }
}
