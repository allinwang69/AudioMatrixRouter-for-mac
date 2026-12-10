import Foundation

/// Destructive reset consent belongs to one profile/output, not a sticky
/// global checkbox that carries across a sequence of imports.
public struct OutputTimingResetIntent: Equatable, Sendable {
    public var profileID: UUID
    public var channelID: String
    public init(profileID: UUID, channelID: String) {
        self.profileID = profileID
        self.channelID = channelID
    }
    public func matches(profileID: UUID, channelID: String) -> Bool {
        self.profileID == profileID && self.channelID == channelID
    }
}

/// The configured, steady-state correction transfer, matching the realtime
/// fractional delay and first-order all-pass implementation. It does NOT
/// include the speaker, room, FIR bank, or certify acoustic alignment.
public enum OutputTimingVisualization {
    public struct Point: Equatable, Sendable {
        public var frequencyHz: Double
        public var delayPhaseDegrees: Double
        public var allPassPhaseDegrees: Double
        public var combinedPhaseDegrees: Double
        public var magnitudeDB: Double
    }

    public static func isNeutral(_ channel: CalibrationChannel) -> Bool {
        channel.delayMilliseconds == 0 && !channel.invertPolarity
            && (channel.phaseAlignmentEnabled != true || (channel.phaseLagDegrees ?? 0) < 0.01)
    }

    public static func point(
        channel: CalibrationChannel, frequencyHz: Double, sampleRate: Double
    ) -> Point? {
        guard sampleRate.isFinite, sampleRate > 0, frequencyHz.isFinite,
              frequencyHz > 0, frequencyHz < sampleRate / 2 else { return nil }
        var settings = channel
        settings.normalize()
        let omega = 2 * Double.pi * frequencyHz / sampleRate
        // C stores both the millisecond parameter and target sample count as Float.
        let samples = Double(Float(Float(settings.delayMilliseconds) * Float(sampleRate) / 1_000))
        let whole = floor(samples)
        let fraction = samples - whole
        let real = (1 - fraction) * cos(-omega * whole)
            + fraction * cos(-omega * (whole + 1))
        let imag = (1 - fraction) * sin(-omega * whole)
            + fraction * sin(-omega * (whole + 1))
        let delayPhase = atan2(imag, real) * 180 / .pi
        var allPassPhase = 0.0
        if settings.phaseAlignmentEnabled == true, (settings.phaseLagDegrees ?? 0) >= 0.01 {
            let reference = min(0.45 * sampleRate, max(10,
                Double(Float(settings.phaseReferenceFrequencyHz ?? (settings.role?.isLowFrequency == true ? 80 : 1_000)))))
            let lag = Double(Float(settings.phaseLagDegrees ?? 0))
            let ratio = tan(.pi * lag / 360) / tan(.pi * reference / sampleRate)
            let coefficient = Double(min(Float(0.9999), max(Float(-0.9999),
                Float((1 - ratio) / (1 + ratio)))))
            // H(z) = (a + z^-1) / (1 + a*z^-1).
            allPassPhase = (atan2(-sin(omega), coefficient + cos(omega))
                - atan2(-coefficient * sin(omega), 1 + coefficient * cos(omega))) * 180 / .pi
        }
        return Point(
            frequencyHz: frequencyHz,
            delayPhaseDegrees: wrap(delayPhase),
            allPassPhaseDegrees: wrap(allPassPhase),
            combinedPhaseDegrees: wrap(delayPhase + allPassPhase + (settings.invertPolarity ? 180 : 0)),
            magnitudeDB: 20 * log10(max(1e-15, hypot(real, imag)))
        )
    }

    public static func curve(channel: CalibrationChannel, sampleRate: Double) -> [Point] {
        let upper = min(20_000, sampleRate * 0.45)
        guard upper > 20 else { return [] }
        return (0..<161).compactMap { index in
            point(channel: channel, frequencyHz: 20 * pow(upper / 20, Double(index) / 160),
                  sampleRate: sampleRate)
        }
    }

    public static func wrap(_ degrees: Double) -> Double {
        var result = degrees.truncatingRemainder(dividingBy: 360)
        if result > 180 { result -= 360 }
        if result < -180 { result += 360 }
        return result
    }
}

/// Only two independent captures from THIS run may satisfy its batch result.
/// An older successful pair must never hide an incomplete or failed new run.
public enum ESSBatchEvidence {
    /// A single-output request must never fall back to all outputs, another
    /// speaker, or an ambiguous duplicate when its selection becomes stale.
    public static func singleTarget(
        channelID: String?, targets: [LevelCalibrationTarget]
    ) -> [LevelCalibrationTarget] {
        guard let channelID else { return [] }
        let matches = targets.filter { $0.channelID == channelID }
        return matches.count == 1 ? matches : []
    }

    public static func pairedSteps(
        targets: [LevelCalibrationTarget]
    ) -> [(target: LevelCalibrationTarget, take: Int)] {
        targets.sorted {
            if $0.role.isLowFrequency != $1.role.isLowFrequency { return !$0.role.isLowFrequency }
            if $0.outputIndex != $1.outputIndex { return $0.outputIndex < $1.outputIndex }
            return $0.channelID < $1.channelID
        }.flatMap { target in (1...2).map { (target: target, take: $0) } }
    }

    public static func matchesCurrentPair(
        captured: [MeasurementSessionID], checked: [MeasurementSessionID]
    ) -> Bool {
        captured.count == 2 && Set(captured).count == 2
            && checked.count == 2 && Set(captured) == Set(checked)
    }
}
