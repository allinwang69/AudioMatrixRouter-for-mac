import Foundation

/// Resolve only this physical output's uncorrected measurements. An explicit
/// DRC source is retained even if its gate later fails, so failure is visible
/// rather than hidden by silently substituting a different take.
public enum OutputCorrectionMeasurement {
    public static func restoringEvidence(
        in channel: CalibrationChannel,
        from previous: CalibrationChannel,
        restoreTiming: Bool
    ) -> CalibrationChannel {
        guard channel.id == previous.id else { return channel }
        var result = channel
        result.automaticESSMeasurementSessionID = previous.automaticESSMeasurementSessionID
        result.frequencyResponse = previous.frequencyResponse
        result.automaticArrivalMilliseconds = previous.automaticArrivalMilliseconds
        result.automaticImpulsePositive = previous.automaticImpulsePositive
        result.automaticTimingConfidence = previous.automaticTimingConfidence
        result.automaticTimingAt = previous.automaticTimingAt
        if restoreTiming {
            result.delayMilliseconds = previous.delayMilliseconds
            result.invertPolarity = previous.invertPolarity
            result.phaseAlignmentEnabled = previous.phaseAlignmentEnabled
            result.phaseLagDegrees = previous.phaseLagDegrees
            result.timingCorrectionResetAt = previous.timingCorrectionResetAt
        }
        return result
    }

    public static func resolve(
        speakerID: PhysicalSpeakerID,
        endpoint: PhysicalSpeakerEndpointBinding,
        sampleRate: Double,
        sessions: [MeasurementProvenance],
        preferredSessionIDs: [MeasurementSessionID],
        compatibleSessionIDs: Set<MeasurementSessionID>
    ) -> MeasurementProvenance? {
        let candidates = sessions.filter {
            $0.physicalSpeakerID == speakerID && $0.endpointBinding == endpoint
                && abs($0.sampleRate - sampleRate) < 0.5
                && $0.appliedFIRFilterID == nil
        }
        if let id = preferredSessionIDs.first {
            // Missing or incompatible explicit provenance is a visible failure.
            return candidates.first { $0.id == id }
        }
        return candidates.filter {
            compatibleSessionIDs.contains($0.id)
        }.sorted {
            $0.createdAt == $1.createdAt ? $0.id.rawValue > $1.id.rawValue : $0.createdAt > $1.createdAt
        }.first
    }

    /// Import provenance and derived evidence. ESS does not measure absolute
    /// SPL, and pilot-normalized repeatability is not a common acoustic clock
    /// across independently restarted outputs. Keep playback corrections unless
    /// the user explicitly requests clearing obsolete timing settings.
    public static func importing(
        into channel: CalibrationChannel,
        speakerID: PhysicalSpeakerID,
        session: MeasurementProvenance,
        report: RawESSReanalysisReport,
        magnitudeEligible: Bool,
        profileCompatible: Bool,
        resetTiming: Bool
    ) -> CalibrationChannel? {
        guard session.physicalSpeakerID == speakerID,
              channel.physicalSpeakerID == nil || channel.physicalSpeakerID == speakerID,
              session.endpointBinding.deviceUID == channel.endpoint.deviceUID,
              session.endpointBinding.channel == channel.endpoint.channel,
              abs(session.sampleRate - channel.endpoint.sampleRate) < 0.5,
              session.appliedFIRFilterID == nil,
              report.sessionID == session.id, report.passed,
              magnitudeEligible, profileCompatible,
              !report.repeatabilityFrequencyResponse.isEmpty,
              report.arrivalMilliseconds.isFinite else { return nil }
        var result = channel
        result.essMeasurementSourceSessionID = session.id
        result.automaticESSMeasurementSessionID = session.id
        result.frequencyResponse = report.repeatabilityFrequencyResponse
        result.automaticArrivalMilliseconds = report.clockDriftCorrection?.passed == true
            ? report.clockDriftCorrection?.correctedArrivalMilliseconds : report.arrivalMilliseconds
        result.automaticImpulsePositive = report.repeatabilityImpulsePositive
        result.automaticTimingConfidence = report.timingConfidence
        result.automaticTimingAt = session.createdAt
        if resetTiming {
            result.delayMilliseconds = 0
            result.invertPolarity = false
            result.phaseAlignmentEnabled = false
            result.phaseLagDegrees = 0
            result.timingCorrectionResetAt = Date()
        }
        result.normalize()
        return result
    }
}
