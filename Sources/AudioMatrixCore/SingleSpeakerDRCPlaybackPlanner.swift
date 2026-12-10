import Foundation

/// Pre-After verification plan: exactly one explicit correction, all other
/// assigned lanes retain common latency. Acoustic acceptance is a later gate.
public enum SingleSpeakerDRCPlaybackPlanner {
    public static func makePlan(base: FIRBankPlan, filter: FIRFilterProvenance?,
                                assetValidated: Bool, sourceEligible: Bool) -> FIRBankPlan {
        var plan = base
        let design = filter?.minimumPhaseDesign
        // Admission may classify <= 0.05 dB as harmless solver residue, but
        // realtime playback must still remain at or below unity for a
        // full-scale input. Apply only the exact missing coverage here; larger
        // boosts retain the solver's additional safety headroom.
        let realizedCoverageTrim = -max(
            0,
            max(
                design?.maximumDesignedBoostDB ?? 0,
                design?.maximumRealizedBoostDB ?? 0
            )
        )
        let trim = min(design?.requiredInputTrimDB ?? 0, realizedCoverageTrim)
        plan.headroomPolicy = .init(inputTrimDB: trim,
            maximumDesignedBoostDB: max(design?.maximumDesignedBoostDB ?? 0,
                                        design?.maximumRealizedBoostDB ?? 0))
        for index in plan.lanes.indices {
            let selected = plan.lanes[index].speakerID == filter?.physicalSpeakerID
            plan.lanes[index].filterID = selected ? filter?.id : nil
            plan.lanes[index].mode = selected ? .correction : .latencyMatchedDelta
            plan.lanes[index].headroomTrimDB = selected ? trim : 0
            plan.lanes[index].isValidationFixture = false
        }
        plan.issues.removeAll { $0.id == "validation-fixture-headroom" || $0.id == "delta-only" }
        let selectedLanes = plan.lanes.filter { $0.mode == .correction }
        if filter == nil || design == nil || !assetValidated || !sourceEligible
            || filter?.solverVersion != MinimumPhaseFIRAdmission.solverVersion
            || filter?.isValidationFixture == true || filter?.trialRunID != nil
            || filter?.sampleRate != base.sampleRate
            || (filter?.tapCount ?? 0) < 1
            || (filter?.tapCount ?? 0) > base.maximumTapCount
            || selectedLanes.count != 1
            || selectedLanes.first?.endpointBinding != filter?.endpointBinding
            || !trim.isFinite || !(-24...0).contains(trim)
            || !plan.headroomPolicy.hasNominalBoostCoverage {
            plan.issues.append(.init(id: "single-point-selection",
                message: L(
                    "指定 FIR 的來源證據、asset、endpoint、取樣率或 headroom 無效；請重新選擇／重分析。",
                    "Source evidence, asset, endpoint, sample rate, or headroom for the specified FIR is invalid; please reselect or reanalyze."
                ),
                isBlocking: true))
        }
        return plan
    }
}
