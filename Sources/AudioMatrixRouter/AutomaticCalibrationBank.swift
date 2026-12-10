import AudioMatrixCore
import Foundation

extension AutomaticCalibration {
    /// Rebuild only the target lane while retaining the other live filter IDs,
    /// per-lane gains, partition and qualified allocation.
    func prepareBank(_ c: CalibrationWorkspaceStore, _ r: RouterStore, _ filter: FIRFilterProvenance,
                     original: FIRPlaybackDeployment?, check: () throws -> Void) async throws -> FIRPlaybackDeployment {
        let retained = Set(original?.lanes.filter { $0.lane.speakerID != filter.physicalSpeakerID }.compactMap(\.lane.filterID) ?? [])
        var trial = filter
        trial.trialRunID = nil // Only this job can opt its candidate into this private plan.
        let filters = c.workspace.firFilters.filter { retained.contains($0.id) } + [trial]
        let assets = c.workspace.profiles.flatMap(\.assets)
        let root = c.rawMeasurementAssetsDirectoryURL
        let validations = await Task.detached(priority: .utility) {
            FIRCoefficientAssetCatalog.validate(filters: filters, calibrationAssets: assets, assetsDirectoryURL: root)
        }.value
        try check()
        let verified = Dictionary(uniqueKeysWithValues: validations.compactMap { v in v.validatedAsset.map { (v.filterID, $0) } })
        guard verified.count == retained.count + 1 else {
            throw CalibrationFailure(L("找不到可驗證的現用 Bank 係數。", "Could not find verifiable coefficients for the active bank."))
        }
        let config = r.configuration
        var plan = FIRBankPlanner.makePlan(speakers: c.workspace.physicalSpeakers, filters: filters,
            availableCoefficientAssetIDs: Set(verified.values.map(\.calibrationAssetID)),
            allowedOutputDeviceUIDs: Set(config.selectedOutputDeviceUIDs), sampleRate: config.sampleRate,
            headroomPolicy: .init(inputTrimDB: 0, maximumDesignedBoostDB: 0),
            maximumTapCount: FIRDesignTapLimits.maximumTapCount, partitionSize: original?.partitionSize ?? 256,
            rightSizeAllocation: true)
        if let original {
            guard Set(original.lanes.map(\.lane.speakerID)) == Set(plan.lanes.map(\.speakerID)) else {
                throw CalibrationFailure(L(
                    "目前 Bank 與輸出指派不同。請先核對播放 Bank。",
                    "The active bank does not match current output assignments. Verify the playback bank first."
                ))
            }
            plan.maximumTapCount = max(original.maximumTapCount, plan.maximumTapCount)
        }
        for i in plan.lanes.indices {
            let previous = original?.lanes.first { $0.lane.speakerID == plan.lanes[i].speakerID }?.lane
            if plan.lanes[i].speakerID == filter.physicalSpeakerID {
                guard plan.lanes[i].filterID == filter.id, let trim = filter.minimumPhaseDesign?.requiredInputTrimDB else {
                    throw CalibrationFailure(L("候選 FIR 與 LFE 輸出不符。", "Candidate FIR does not match the LFE output."))
                }
                plan.lanes[i].headroomTrimDB = min(previous?.headroomTrimDB ?? 0, trim,
                    -(filter.minimumPhaseDesign?.maximumRealizedBoostDB ?? 0))
            } else if let previous {
                guard previous.endpointBinding == plan.lanes[i].endpointBinding,
                      previous.filterID == plan.lanes[i].filterID else {
                    throw CalibrationFailure(L("其他聲道的 FIR 身分已變更。", "FIR identity of other channels has changed."))
                }
                plan.lanes[i] = previous
            }
        }
        return try await CalibrationFIRAdmission.prepare(c,r,plan:plan,verified:verified,check:check)
    }
}

