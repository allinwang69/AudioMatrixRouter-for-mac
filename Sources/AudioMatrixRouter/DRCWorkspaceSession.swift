import AudioMatrixCore
import Combine
import Foundation
import SwiftUI

/// UI/session state shared by the Calibration shell and the DRC workbench.
///
/// The audio graph remains owned by RouterStore/AudioRouterController.  This
/// object only keeps selections, drafts and laboratory controllers alive while
/// the user changes Calibration sections or the interface text size.
@MainActor
final class DRCWorkspaceSession: ObservableObject {
    let firControlSession = FIRControlLaboratorySession()
    let firBankSession = FIRBankLaboratorySession()
    @Published private(set) var profileGeneration = 0
    @Published private(set) var navigationGeneration = 0

    // Navigation and data scope.
    var workspaceSectionRaw = "singlePoint"
    var workflowScopeRaw = "singlePoint"
    var singlePointStep = 1

    // FIR design draft and its latest preview.
    var drcRegularizationEnabled = true
    var drcLowStrength = 1.0
    var drcLowMidStrength = 0.75
    var drcMidStrength = 0.50
    var drcHighStrength = 0.25
    var drcSolverSpeakerID: PhysicalSpeakerID?
    var singlePointPlaybackFilterID: FIRFilterID?
    var useAllDesignedFIRPlaybackPlan = false
    var drcSolverSessionID: MeasurementSessionID?
    @Published private(set) var linkedMeasurementSessionIDs: [PhysicalSpeakerID: MeasurementSessionID] = [:]
    @Published private(set) var lastLinkedMeasurementSpeakerID: PhysicalSpeakerID?
    var drcSolverTapCount = 4_096
    var drcSolverLowerFrequency = 20.0
    var drcSolverUpperFrequency = 500.0
    var drcSolverMaximumBoostDB = 0.0
    var drcSolverMaximumCutDB = 10.0
    var drcSolverDeepNullDB = 8.0
    var drcSolverBassLiftDB = 3.0
    var drcSolverTrebleDB = -2.0
    var drcSolverResult: MinimumPhaseDRCResult?
    var drcSolverResultConfiguration: MinimumPhaseDRCConfiguration?
    var drcSolverGainLedger: OutputGainLedger?
    var drcSolverResultSessionID: MeasurementSessionID?
    var drcAutoOptimizationResult: DRCAutoFIROptimizationResult?
    var drcSolverError: String?
    var drcSolverSaveMessage: String?

    // Batch After verification state.  The actual run is still owned by the
    // CalibrationWorkspaceStore; these values keep its UI resumable.
    var drcVerificationDelaySeconds = 10
    var batchFIRVerificationQueue: [FIRFilterID] = []
    var batchFIRVerificationCompletedCount = 0
    var batchFIRVerificationFailedCount = 0
    var batchFIRVerificationTotalCount = 0
    var batchFIRVerificationCurrentFilterID: FIRFilterID?
    /// Prevents a terminal phase from being counted twice when the workbench
    /// is recreated while a batch is waiting for the next lane.
    var batchFIRVerificationHandledFilterID: FIRFilterID?
    var batchFIRVerificationFailures: [String] = []
    var batchFIRVerificationMode = false

    // Campaign and multi-position drafts.
    var selectedMultiPositionCampaignID: UUID?

    // Playback-plan choices and user-facing laboratory controls.
    var useSynchronousDRCPlaybackPlan = false
    var selectedSynchronousDRCPlaybackPlan: FIRBankPlan?
    var correctionOwnershipPreviewState: OutputCorrectionRuntimeState = .wet
    var firBankInputTrimDB = -6.0
    var firBankMaximumBoostDB = 6.0
    var firPlaybackHotSwapMilliseconds = 250
    var firPlaybackSoakSeconds = 60
    var firPlaybackCustomSoakSeconds = 300
    var firPlaybackMessage = L("先完成 PASS evidence；停止 Router 後才可 Stage。", "Complete PASS evidence first; stop Router before staging.")
    private var languageCancellable: AnyCancellable?

    init() {
        languageCancellable = NotificationCenter.default.publisher(for: .appLanguageDidChange)
            .sink { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.refreshLanguageState() }
                } else {
                    Task { @MainActor [weak self] in self?.refreshLanguageState() }
                }
            }
    }

    private func refreshLanguageState() {
        objectWillChange.send()
        if firPlaybackMessage == L("先完成 PASS evidence；停止 Router 後才可 Stage。", "Complete PASS evidence first; stop Router before staging.", language: .zhHant)
            || firPlaybackMessage == L("先完成 PASS evidence；停止 Router 後才可 Stage。", "Complete PASS evidence first; stop Router before staging.", language: .enUS)
        {
            firPlaybackMessage = L("先完成 PASS evidence；停止 Router 後才可 Stage。", "Complete PASS evidence first; stop Router before staging.")
        } else if firPlaybackMessage == L("Profile 已切換；請重新確認目前 Profile 的 session、FIR 與 playback plan。", "Profile switched; re-verify the active Profile's sessions, FIR filters, and playback plan.", language: .zhHant)
            || firPlaybackMessage == L("Profile 已切換；請重新確認目前 Profile 的 session、FIR 與 playback plan。", "Profile switched; re-verify the active Profile's sessions, FIR filters, and playback plan.", language: .enUS)
        {
            firPlaybackMessage = L("Profile 已切換；請重新確認目前 Profile 的 session、FIR 與 playback plan。", "Profile switched; re-verify the active Profile's sessions, FIR filters, and playback plan.")
        }
    }

    func linkedMeasurementSessionID(for speakerID: PhysicalSpeakerID) -> MeasurementSessionID? {
        linkedMeasurementSessionIDs[speakerID]
    }

    func focusMeasurementSpeaker(_ speakerID: PhysicalSpeakerID) {
        lastLinkedMeasurementSpeakerID = speakerID
    }

    func linkMeasurementSession(_ sessionID: MeasurementSessionID, to speakerID: PhysicalSpeakerID) {
        linkedMeasurementSessionIDs[speakerID] = sessionID
        focusMeasurementSpeaker(speakerID)
    }

    func clearLinkedMeasurementSession(for speakerID: PhysicalSpeakerID) {
        linkedMeasurementSessionIDs[speakerID] = nil
        if lastLinkedMeasurementSpeakerID == speakerID {
            lastLinkedMeasurementSpeakerID = nil
        }
    }

    func openSinglePointWorkflow() {
        workspaceSectionRaw = "singlePoint"
        workflowScopeRaw = "singlePoint"
        singlePointStep = min(
            max(singlePointStep == 5 ? 3 : singlePointStep, 1),
            4
        )
        navigationGeneration += 1
    }


    func resetForProfileChange() {
        profileGeneration += 1
        workspaceSectionRaw = "singlePoint"
        workflowScopeRaw = "singlePoint"
        singlePointStep = 1
        drcSolverSpeakerID = nil
        singlePointPlaybackFilterID = nil
        useAllDesignedFIRPlaybackPlan = false
        drcSolverSessionID = nil
        linkedMeasurementSessionIDs = [:]
        lastLinkedMeasurementSpeakerID = nil
        drcSolverResult = nil
        drcSolverResultConfiguration = nil
        drcSolverGainLedger = nil
        drcSolverResultSessionID = nil
        drcAutoOptimizationResult = nil
        drcSolverError = nil
        drcSolverSaveMessage = nil
        batchFIRVerificationQueue = []
        batchFIRVerificationCompletedCount = 0
        batchFIRVerificationFailedCount = 0
        batchFIRVerificationTotalCount = 0
        batchFIRVerificationCurrentFilterID = nil
        batchFIRVerificationHandledFilterID = nil
        batchFIRVerificationFailures = []
        batchFIRVerificationMode = false
        selectedMultiPositionCampaignID = nil
        useSynchronousDRCPlaybackPlan = false
        selectedSynchronousDRCPlaybackPlan = nil
        firPlaybackMessage = L("Profile 已切換；請重新確認目前 Profile 的 session、FIR 與 playback plan。", "Profile switched; re-verify the active Profile's sessions, FIR filters, and playback plan.")
    }
}
