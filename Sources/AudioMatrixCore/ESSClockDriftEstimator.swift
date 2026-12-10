import Foundation

public struct ESSClockDriftWindowEstimate: Equatable, Sendable {
    public var referenceTimeSeconds: Double
    public var delaySamples: Double
    public var absoluteCorrelation: Double
}

public struct ESSClockDriftEstimate: Equatable, Sendable {
    /// Positive means the captured sweep occupies more nominal-rate samples
    /// than the output reference. This is a relative rate estimate, not an
    /// absolute calibration of either clock.
    public var estimatedPartsPerMillion: Double
    public var interceptDelaySamples: Double
    public var regressionRSquared: Double
    public var residualRMSMicroseconds: Double
    public var medianAbsoluteCorrelation: Double
    public var analyzedSampleRate: Double
    public var windows: [ESSClockDriftWindowEstimate]
    public var reliable: Bool
}

public enum ESSClockDriftEstimator {
    public static func estimate(
        excitation: [Float],
        capture: [Float],
        preRollFrames: Int,
        sampleRate: Double,
        approximateArrivalMilliseconds: Double
    ) throws -> ESSClockDriftEstimate {
        guard excitation.count >= 4_096,
              capture.count > excitation.count / 2,
              preRollFrames >= 0,
              sampleRate >= 8_000,
              sampleRate <= 384_000,
              approximateArrivalMilliseconds.isFinite else {
            throw error(L("Clock-drift estimate 的 sweep／capture metadata 無效。", "Invalid sweep or capture metadata for clock-drift estimation."))
        }

        // Offline decimation bounds search cost. The ppm result still describes
        // the relative rate of the original output and capture clocks.
        let decimation = max(1, Int(ceil(sampleRate / 48_000)))
        let analyzedRate = sampleRate / Double(decimation)
        let reference = strideSamples(excitation, factor: decimation)
        let recorded = strideSamples(capture, factor: decimation)
        let preRoll = Double(preRollFrames) / Double(decimation)
        let approximateArrival = approximateArrivalMilliseconds * analyzedRate / 1_000
        let halfWindow = max(192, Int((0.0125 * analyzedRate).rounded()))
        let fractions = [0.30, 0.40, 0.50, 0.60, 0.70, 0.80, 0.90]
        let centers = fractions.map { Double(reference.count - 1) * $0 }
        let anchorCenter = Double(reference.count - 1) * 0.55

        // Solve the common offset at the sweep midpoint first. Expressing scale
        // around this anchor prevents fixed latency from being mistaken for ppm.
        let anchorSearch = max(16, Int((0.020 * analyzedRate).rounded()))
        guard let anchor = bestIntegerLag(
            reference: reference,
            recorded: recorded,
            referenceCenter: anchorCenter,
            predictedCaptureCenter: preRoll + approximateArrival + anchorCenter,
            halfWindow: halfWindow,
            search: anchorSearch
        ) else {
            throw error(L("Clock-drift estimate 無法鎖定 sweep 中段。", "Clock-drift estimator failed to lock onto the sweep midpoint."))
        }

        let initialAnchoredCaptureCenter = preRoll + approximateArrival + anchorCenter + anchor.lag
        func scoreAndOffset(ppm: Double) -> (score: Double, offset: Double) {
            let scale = 1 + ppm / 1_000_000
            var bestScore = -Double.infinity
            var bestOffset = 0.0
            var offset = -6.0
            while offset <= 6.001 {
                var correlationSum = 0.0
                var validCount = 0
                for center in centers {
                    let correlation = warpedCorrelation(
                        reference: reference,
                        recorded: recorded,
                        referenceCenter: center,
                        captureCenter: initialAnchoredCaptureCenter + offset
                            + (center - anchorCenter) * scale,
                        scale: scale,
                        halfWindow: halfWindow
                    )
                    if correlation.isFinite {
                        correlationSum += abs(correlation)
                        validCount += 1
                    }
                }
                let candidateScore = validCount == centers.count
                    ? correlationSum / Double(validCount)
                    : -.infinity
                if candidateScore > bestScore {
                    bestScore = candidateScore
                    bestOffset = offset
                }
                offset += 0.5
            }
            return (bestScore, bestOffset)
        }

        let score: (Double) -> Double = { scoreAndOffset(ppm: $0).score }
        var bestPPM = searchScale(from: -2_000, through: 2_000, step: 20, score: score)
        bestPPM = searchScale(from: bestPPM - 30, through: bestPPM + 30, step: 1, score: score)
        bestPPM = searchScale(from: bestPPM - 2, through: bestPPM + 2, step: 0.1, score: score)
        let anchoredCaptureCenter = initialAnchoredCaptureCenter
            + scoreAndOffset(ppm: bestPPM).offset
        let scale = 1 + bestPPM / 1_000_000

        // Inspect small per-window residuals after choosing the time scale. Those
        // residuals make false high-correlation locks fail the reliability gate.
        let residualSearch = max(4, Int((0.0015 * analyzedRate).rounded()))
        var estimates: [ESSClockDriftWindowEstimate] = []
        var localResiduals: [Double] = []
        for center in centers {
            let predictedCaptureCenter = anchoredCaptureCenter + (center - anchorCenter) * scale
            guard let local = bestIntegerLag(
                reference: reference,
                recorded: recorded,
                referenceCenter: center,
                predictedCaptureCenter: predictedCaptureCenter,
                halfWindow: halfWindow,
                search: residualSearch,
                captureScale: scale
            ) else { continue }
            let residualLag = refinedPeakLag(scores: local.scores, peakIndex: local.peakIndex)
                - Double(residualSearch)
            let delay = predictedCaptureCenter + residualLag - preRoll - center
            localResiduals.append(residualLag)
            estimates.append(.init(
                referenceTimeSeconds: center / analyzedRate,
                delaySamples: delay,
                absoluteCorrelation: local.absoluteCorrelation
            ))
        }
        guard estimates.count >= 5 else {
            throw error(L("Clock-drift estimate 沒有足夠的有效時間窗。", "Clock-drift estimator does not have enough valid time windows."))
        }

        let x = estimates.map { $0.referenceTimeSeconds * analyzedRate }
        let y = estimates.map(\.delaySamples)
        let meanX = x.reduce(0, +) / Double(x.count)
        let meanY = y.reduce(0, +) / Double(y.count)
        let denominator = x.reduce(0) { $0 + ($1 - meanX) * ($1 - meanX) }
        guard denominator > 0 else { throw error(L("Clock-drift regression time span 無效。", "Invalid clock-drift regression time span.")) }
        let regressionSlope = zip(x, y).reduce(0) { partial, pair in
            partial + (pair.0 - meanX) * (pair.1 - meanY)
        } / denominator
        let regressionIntercept = meanY - regressionSlope * meanX
        let regressionResiduals = zip(x, y).map { $0.1 - (regressionIntercept + regressionSlope * $0.0) }
        let totalSquares = y.reduce(0) { $0 + ($1 - meanY) * ($1 - meanY) }
        let residualSquares = regressionResiduals.reduce(0) { $0 + $1 * $1 }
        let rSquared = totalSquares > 1.0e-12
            ? max(0, min(1, 1 - residualSquares / totalSquares))
            : 1

        let sortedLocalResiduals = localResiduals.sorted()
        let medianResidual = sortedLocalResiduals[sortedLocalResiduals.count / 2]
        let residualRMS = sqrt(localResiduals.reduce(0) {
            $0 + ($1 - medianResidual) * ($1 - medianResidual)
        } / Double(localResiduals.count))
        let residualMicroseconds = residualRMS / analyzedRate * 1_000_000
        let correlations = estimates.map(\.absoluteCorrelation).sorted()
        let medianCorrelation = correlations[correlations.count / 2]
        let observationSpanSeconds = ((x.max() ?? 0) - (x.min() ?? 0)) / analyzedRate
        let intercept = approximateArrival + anchor.lag
            - anchorCenter * (scale - 1)
            + medianResidual
        let reliable = observationSpanSeconds >= 1.2
            && medianCorrelation >= 0.35
            && residualMicroseconds <= 100
            && (abs(bestPPM) < 5 || rSquared >= 0.60)

        return .init(
            estimatedPartsPerMillion: bestPPM,
            interceptDelaySamples: intercept,
            regressionRSquared: rSquared,
            residualRMSMicroseconds: residualMicroseconds,
            medianAbsoluteCorrelation: medianCorrelation,
            analyzedSampleRate: analyzedRate,
            windows: estimates,
            reliable: reliable
        )
    }

    private struct LagSearchResult {
        var lag: Double
        var absoluteCorrelation: Double
        var scores: [Double]
        var peakIndex: Int
    }

    private static func searchScale(
        from start: Double,
        through end: Double,
        step: Double,
        score: (Double) -> Double
    ) -> Double {
        var candidate = start
        var bestCandidate = start
        var bestScore = -Double.infinity
        while candidate <= end + step * 0.25 {
            let candidateScore = score(candidate)
            if candidateScore > bestScore {
                bestScore = candidateScore
                bestCandidate = candidate
            }
            candidate += step
        }
        return bestCandidate
    }

    private static func bestIntegerLag(
        reference: [Double],
        recorded: [Double],
        referenceCenter: Double,
        predictedCaptureCenter: Double,
        halfWindow: Int,
        search: Int,
        captureScale: Double = 1
    ) -> LagSearchResult? {
        let scores = (-search...search).map { lag in
            warpedCorrelation(
                reference: reference,
                recorded: recorded,
                referenceCenter: referenceCenter,
                captureCenter: predictedCaptureCenter + Double(lag),
                scale: captureScale,
                halfWindow: halfWindow
            )
        }
        guard let peakIndex = scores.indices.max(by: {
            abs(scores[$0]) < abs(scores[$1])
        }), scores[peakIndex].isFinite else { return nil }
        return .init(
            lag: Double(peakIndex - search),
            absoluteCorrelation: abs(scores[peakIndex]),
            scores: scores,
            peakIndex: peakIndex
        )
    }

    private static func refinedPeakLag(scores: [Double], peakIndex: Int) -> Double {
        var refined = Double(peakIndex)
        if peakIndex > 0, peakIndex + 1 < scores.count {
            let left = abs(scores[peakIndex - 1])
            let middle = abs(scores[peakIndex])
            let right = abs(scores[peakIndex + 1])
            let denominator = left - 2 * middle + right
            if abs(denominator) > 1.0e-12 {
                refined += 0.5 * (left - right) / denominator
            }
        }
        return refined
    }

    private static func strideSamples(_ samples: [Float], factor: Int) -> [Double] {
        stride(from: 0, to: samples.count, by: factor).map { Double(samples[$0]) }
    }

    private static func warpedCorrelation(
        reference: [Double],
        recorded: [Double],
        referenceCenter: Double,
        captureCenter: Double,
        scale: Double,
        halfWindow: Int
    ) -> Double {
        let referenceStart = Int(referenceCenter.rounded()) - halfWindow
        let count = halfWindow * 2
        guard referenceStart >= 0, referenceStart + count <= reference.count else {
            return .nan
        }
        var dot = 0.0
        var referenceEnergy = 0.0
        var recordedEnergy = 0.0
        let denominator = Double(max(1, count - 1))
        for index in 0..<count {
            let referenceIndex = referenceStart + index
            let offset = Double(referenceIndex) - referenceCenter
            let recordedPosition = captureCenter + offset * scale
            guard recordedPosition >= 0,
                  recordedPosition < Double(recorded.count - 1) else { return .nan }
            let lower = Int(recordedPosition)
            let fraction = recordedPosition - Double(lower)
            let recordedSample: Double
            if lower >= 1, lower + 2 < recorded.count {
                recordedSample = cubic(
                    recorded[lower - 1],
                    recorded[lower],
                    recorded[lower + 1],
                    recorded[lower + 2],
                    fraction: fraction
                )
            } else {
                recordedSample = recorded[lower] * (1 - fraction)
                    + recorded[lower + 1] * fraction
            }
            let window = 0.5 - 0.5 * cos(2 * Double.pi * Double(index) / denominator)
            let lhs = reference[referenceIndex] * window
            let rhs = recordedSample * window
            dot += lhs * rhs
            referenceEnergy += lhs * lhs
            recordedEnergy += rhs * rhs
        }
        return dot / sqrt(max(1.0e-30, referenceEnergy * recordedEnergy))
    }

    private static func cubic(
        _ previous: Double,
        _ lower: Double,
        _ upper: Double,
        _ next: Double,
        fraction: Double
    ) -> Double {
        let a = -0.5 * previous + 1.5 * lower - 1.5 * upper + 0.5 * next
        let b = previous - 2.5 * lower + 2 * upper - 0.5 * next
        let c = -0.5 * previous + 0.5 * upper
        return ((a * fraction + b) * fraction + c) * fraction + lower
    }

    private static func error(_ message: String) -> NSError {
        NSError(
            domain: "AudioMatrixRouter.ESSClockDrift",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
