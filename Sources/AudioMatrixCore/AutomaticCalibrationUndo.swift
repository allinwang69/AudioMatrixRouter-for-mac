import Foundation

/// Saved in the same atomic profile JSON as pending playback changes.
public struct AutomaticCalibrationUndo: Codable, Equatable, Sendable {
    public var job: UUID
    public var original: CalibrationChannel
    public var applied: LFEInBandCalibration.Report
    public var restoresTiming: Bool
    public var previousPlan: CommonTimingPlan?
    public var previousBatch: CommonTimingCaptureBatch?
    public var timingPlanID: UUID?
    public init(job: UUID, channel: CalibrationChannel, applied: LFEInBandCalibration.Report,
                profile: CalibrationProfile, timing: Bool) {
        self.job = job
        original = channel
        self.applied = applied
        restoresTiming = timing
        previousPlan = timing ? profile.commonTimingPlan : nil
        previousBatch = timing ? profile.commonTimingCaptureBatch : nil
    }
}

extension CalibrationProfile {
    @discardableResult public mutating func restoreAutomaticTrial() -> Bool {
        guard let undo = automaticTrialUndo else { return false }
        if let i = channels.firstIndex(where: { $0.id == undo.original.id && $0.physicalSpeakerID == undo.original.physicalSpeakerID }),
           channels[i].lfeInBandAlignment == undo.applied, channels[i].levelTrimDB == 0,
           channels[i].lowFrequencyLevelAlignment == nil {
            channels[i].levelTrimDB = undo.original.levelTrimDB
            channels[i].lowFrequencyLevelAlignment = undo.original.lowFrequencyLevelAlignment
            channels[i].lfeInBandAlignment = undo.original.lfeInBandAlignment
        }
        if undo.restoresTiming {
            if let plan = commonTimingPlan, plan.id == undo.timingPlanID, let submitted = plan.appliedChannels {
                for i in channels.indices {
                    guard let old = plan.originalChannels.first(where: { $0.id == channels[i].id }),
                          let target = submitted.first(where: { $0.id == old.id }),
                          channels[i].physicalSpeakerID == target.physicalSpeakerID else { continue }
                    if channels[i].delayMilliseconds == target.delayMilliseconds { channels[i].delayMilliseconds = old.delayMilliseconds }
                    if channels[i].invertPolarity == target.invertPolarity { channels[i].invertPolarity = old.invertPolarity }
                    if channels[i].phaseAlignmentEnabled == target.phaseAlignmentEnabled,
                       channels[i].phaseReferenceFrequencyHz == target.phaseReferenceFrequencyHz,
                       channels[i].phaseLagDegrees == target.phaseLagDegrees {
                        channels[i].phaseAlignmentEnabled = old.phaseAlignmentEnabled
                        channels[i].phaseReferenceFrequencyHz = old.phaseReferenceFrequencyHz
                        channels[i].phaseLagDegrees = old.phaseLagDegrees
                    }
                }
            }
            commonTimingPlan = undo.previousPlan
            commonTimingCaptureBatch = undo.previousBatch
        }
        automaticTrialUndo = nil
        return true
    }
}

