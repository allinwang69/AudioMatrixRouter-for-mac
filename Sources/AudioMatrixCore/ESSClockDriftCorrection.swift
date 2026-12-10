import Foundation

public struct ESSClockDriftCorrectionReport: Equatable, Sendable {
    public var originalPartsPerMillion: Double
    public var residualPartsPerMillion: Double
    public var residualReliable: Bool
    public var correctedArrivalMilliseconds: Double
    public var correctedTimingConfidence: Double
    public var correctedImpulsePositive: Bool
    public var correctedFrequencyResponse: [CalibrationFrequencyPoint]
    public var passed: Bool
    public var unnormalizedFrequencyResponse: [CalibrationFrequencyPoint] = []
}

public enum ESSClockDriftCorrector {
    /// Returns a derived capture on the output-reference timebase. The raw asset
    /// is never changed. Fixed acoustic/interface latency is preserved by
    /// scaling around the estimated sweep-arrival origin rather than frame zero.
    public static func correctedCapture(
        _ capture: [Float],
        preRollFrames: Int,
        sampleRate: Double,
        estimate: ESSClockDriftEstimate
    ) throws -> [Float] {
        guard !capture.isEmpty,
              preRollFrames >= 0,
              estimate.reliable,
              sampleRate.isFinite,
              sampleRate >= 8_000,
              estimate.analyzedSampleRate.isFinite,
              estimate.analyzedSampleRate > 0,
              estimate.estimatedPartsPerMillion.isFinite,
              abs(estimate.estimatedPartsPerMillion) <= 2_500,
              estimate.interceptDelaySamples.isFinite else {
            throw error(L("Clock-drift correction 的 capture／estimate 無效或不可靠。", "Capture or estimate for clock-drift correction is invalid or unreliable."))
        }
        let analysisScale = sampleRate / estimate.analyzedSampleRate
        let anchor = Double(preRollFrames) + estimate.interceptDelaySamples * analysisScale
        return try correctedCapture(
            capture,
            anchorFrame: anchor,
            partsPerMillion: estimate.estimatedPartsPerMillion,
            reliable: estimate.reliable
        )
    }

    public static func correctedCapture(
        _ capture: [Float],
        anchorFrame: Double,
        partsPerMillion: Double,
        reliable: Bool
    ) throws -> [Float] {
        guard !capture.isEmpty,
              anchorFrame.isFinite,
              reliable,
              partsPerMillion.isFinite,
              abs(partsPerMillion) <= 2_500 else {
            throw error(L("Clock-drift correction 的 pilot estimate 無效或不可靠。", "Pilot estimate for clock-drift correction is invalid or unreliable."))
        }
        let scale = 1 + partsPerMillion / 1_000_000
        guard scale > 0 else { throw error(L("Clock-drift correction scale 無效。", "Invalid clock-drift correction scale.")) }
        var corrected = Array(repeating: Float.zero, count: capture.count)
        for outputIndex in corrected.indices {
            let sourcePosition = anchorFrame + (Double(outputIndex) - anchorFrame) * scale
            guard sourcePosition >= 0,
                  sourcePosition < Double(capture.count - 1) else { continue }
            corrected[outputIndex] = Float(windowedSincSample(capture, at: sourcePosition))
        }
        return corrected
    }

    private static func windowedSincSample(_ samples: [Float], at position: Double) -> Double {
        let center = Int(floor(position))
        let radius = 16
        if center - radius + 1 < 0 || center + radius >= samples.count {
            let lower = max(0, min(samples.count - 2, center))
            let fraction = position - Double(lower)
            return Double(samples[lower]) * (1 - fraction)
                + Double(samples[lower + 1]) * fraction
        }
        var sum = 0.0
        var weightSum = 0.0
        for index in (center - radius + 1)...(center + radius) {
            let distance = position - Double(index)
            let weight = sinc(distance) * sinc(distance / Double(radius))
            sum += Double(samples[index]) * weight
            weightSum += weight
        }
        return sum / max(1.0e-15, weightSum)
    }

    private static func sinc(_ value: Double) -> Double {
        if abs(value) < 1.0e-12 { return 1 }
        let phase = Double.pi * value
        return sin(phase) / phase
    }

    private static func error(_ message: String) -> NSError {
        NSError(
            domain: "AudioMatrixRouter.ESSClockDriftCorrection",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
