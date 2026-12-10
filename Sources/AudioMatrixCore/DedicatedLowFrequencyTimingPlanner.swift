import Foundation

public struct DedicatedLowFrequencyTimingMeasurement: Equatable, Sendable {
    public var channelID: String
    public var role: CalibrationChannelRole
    public var arrivalMilliseconds: Double
    public var frequencyResponse: [CalibrationFrequencyPoint]

    public init(
        channelID: String,
        role: CalibrationChannelRole,
        arrivalMilliseconds: Double,
        frequencyResponse: [CalibrationFrequencyPoint]
    ) {
        self.channelID = channelID
        self.role = role
        self.arrivalMilliseconds = arrivalMilliseconds
        self.frequencyResponse = frequencyResponse
    }
}

public struct DedicatedLowFrequencyTimingAdjustment: Equatable, Sendable {
    public var channelID: String
    public var delayMilliseconds: Double
    public var invertPolarity: Bool
    public var phaseReferenceFrequencyHz: Double
    public var phaseLagDegrees: Double
}

public struct DedicatedLowFrequencyTimingPlan: Equatable, Sendable {
    public var referenceChannelID: String
    public var commonArrivalMilliseconds: Double
    public var fullRangeDelayMilliseconds: [String: Double]
    public var lowFrequencyAdjustments: [DedicatedLowFrequencyTimingAdjustment]
}

public enum DedicatedLowFrequencyTimingPlanner {
    public static func makePlan(
        profileChannels: [CalibrationChannel],
        eligibleFullRangeChannelIDs: Set<String>,
        lowFrequencyMeasurements: [DedicatedLowFrequencyTimingMeasurement],
        preferredReferenceChannelID: String?
    ) -> DedicatedLowFrequencyTimingPlan? {
        let fullRangeChannels = profileChannels.filter { channel in
            let role = channel.role ?? .unassigned
            return eligibleFullRangeChannelIDs.contains(channel.id)
                && channel.isIncluded
                && role != .unassigned
                && !role.isLowFrequency
                // Imported independent ESS evidence has no common time origin
                // with this calibration run and cannot become its reference.
                && channel.automaticESSMeasurementSessionID == nil
                && channel.automaticArrivalMilliseconds?.isFinite == true
                && (channel.automaticTimingConfidence ?? 0) >= 0.20
        }
        let referenceCandidates = fullRangeChannels.filter {
            phaseDegrees(in: $0.frequencyResponse, at: 80) != nil
        }
        let reference = referenceCandidates.first(where: {
            $0.id == preferredReferenceChannelID
        })
            ?? referenceCandidates.first(where: { $0.role == .frontLeft })
            ?? referenceCandidates.first(where: { $0.role == .frontRight })
            ?? referenceCandidates.first
        guard let reference,
              !lowFrequencyMeasurements.isEmpty,
              lowFrequencyMeasurements.allSatisfy({
                  $0.role.isLowFrequency
                      && $0.arrivalMilliseconds.isFinite
                      && !$0.frequencyResponse.isEmpty
              })
        else { return nil }

        let fullArrivals = fullRangeChannels.compactMap(\.automaticArrivalMilliseconds)
        let lowArrivals = lowFrequencyMeasurements.map(\.arrivalMilliseconds)
        guard let commonArrival = (fullArrivals + lowArrivals).max(),
              commonArrival.isFinite else { return nil }

        var fullRangeDelays: [String: Double] = [:]
        for channel in fullRangeChannels {
            guard let arrival = channel.automaticArrivalMilliseconds else { return nil }
            let delay = commonArrival - arrival
            guard delay >= 0, delay <= 100 else { return nil }
            fullRangeDelays[channel.id] = delay
        }
        guard let referenceDelay = fullRangeDelays[reference.id] else { return nil }

        let channelsByID = Dictionary(uniqueKeysWithValues: profileChannels.map { ($0.id, $0) })
        var adjustments: [DedicatedLowFrequencyTimingAdjustment] = []
        adjustments.reserveCapacity(lowFrequencyMeasurements.count)
        for measurement in lowFrequencyMeasurements {
            guard let channel = channelsByID[measurement.channelID] else { return nil }
            let frequency = channel.phaseReferenceFrequencyHz ?? 80
            guard frequency.isFinite, frequency >= 10, frequency <= 20_000,
                  let targetPhase = phaseDegrees(
                      in: measurement.frequencyResponse,
                      at: frequency
                  ),
                  let referencePhase = phaseDegrees(
                      in: reference.frequencyResponse,
                      at: frequency
                  ) else { return nil }
            let delay = commonArrival - measurement.arrivalMilliseconds
            guard delay >= 0, delay <= 100 else { return nil }
            let targetAfterDelay = targetPhase - 360 * frequency * delay / 1_000
            let referenceAfterDelay = referencePhase
                - 360 * frequency * referenceDelay / 1_000
            let desiredCorrection = SweepMeasurementAnalyzer.wrappedDegrees(
                referenceAfterDelay - targetAfterDelay
            )
            let inverted: Bool
            let lag: Double
            if desiredCorrection <= 0 {
                inverted = false
                lag = min(179, -desiredCorrection)
            } else {
                inverted = true
                lag = min(179, max(0, 180 - desiredCorrection))
            }
            adjustments.append(.init(
                channelID: measurement.channelID,
                delayMilliseconds: delay,
                invertPolarity: inverted,
                phaseReferenceFrequencyHz: frequency,
                phaseLagDegrees: lag
            ))
        }
        guard adjustments.count == lowFrequencyMeasurements.count else { return nil }
        return .init(
            referenceChannelID: reference.id,
            commonArrivalMilliseconds: commonArrival,
            fullRangeDelayMilliseconds: fullRangeDelays,
            lowFrequencyAdjustments: adjustments
        )
    }

    private static func phaseDegrees(
        in points: [CalibrationFrequencyPoint]?,
        at frequencyHz: Double
    ) -> Double? {
        guard frequencyHz.isFinite, frequencyHz > 0,
              let points, !points.isEmpty,
              let lower = points.map(\.frequencyHz).min(),
              let upper = points.map(\.frequencyHz).max(),
              lower <= frequencyHz, upper >= frequencyHz else { return nil }
        return points.min(by: {
            abs(log($0.frequencyHz / frequencyHz))
                < abs(log($1.frequencyHz / frequencyHz))
        })?.phaseDegrees
    }
}
