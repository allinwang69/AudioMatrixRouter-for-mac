import Foundation

/// Composes attenuation-only stages without rewriting calibration results.
public enum OutputSafetyGainPolicy {
    public static let minimumDecibels = -48.0
    public static let maximumDecibels = 0.0
    public static let defaultLowFrequencySafetyDecibels = -18.0

    public static func normalizedAttenuation(_ value: Double) -> Double? {
        guard value.isFinite,
              (minimumDecibels...maximumDecibels).contains(value) else { return nil }
        return value
    }

    public static func composedDecibels(
        calibration: Double,
        master: Double = 0,
        night: Double,
        lowFrequencySafety: Double,
        isLowFrequency: Bool
    ) -> Double? {
        guard let calibration = normalizedAttenuation(calibration),
              let master = normalizedAttenuation(master),
              let night = normalizedAttenuation(night),
              let lowFrequencySafety = normalizedAttenuation(lowFrequencySafety) else {
            return nil
        }
        let sum = calibration + master + night
            + (isLowFrequency ? lowFrequencySafety : 0)
        return max(minimumDecibels, min(maximumDecibels, sum))
    }
}
