import Accelerate
import Foundation

public struct FIRSummedHeadroomLaneReport: Equatable, Sendable {
    public var logicalOutputIndex: Int
    public var speakerName: String
    public var activeMatrixInputCount: Int
    public var matrixAbsoluteGainSum: Double
    public var untrimmedFIRPeakGain: Double
    public var laneCorrectionGain: Double
    public var wetFIRPeakGain: Double
    public var complementaryCrossfadePeakGain: Double
    public var endToEndPeakBound: Double
    public var issues: [String]

    public var isSafe: Bool { issues.isEmpty }
    public var matrixPeakBoundDecibels: Double { Self.decibels(matrixAbsoluteGainSum) }
    public var wetFIRPeakGainDecibels: Double { Self.decibels(wetFIRPeakGain) }
    public var endToEndPeakBoundDecibels: Double { Self.decibels(endToEndPeakBound) }
    public var remainingHeadroomDecibels: Double {
        endToEndPeakBound > 0 && endToEndPeakBound.isFinite
            ? -Self.decibels(endToEndPeakBound) : .infinity
    }

    private static func decibels(_ linear: Double) -> Double {
        linear > 0 && linear.isFinite ? 20 * log10(linear) : -.infinity
    }

    public init(
        logicalOutputIndex: Int,
        speakerName: String,
        activeMatrixInputCount: Int,
        matrixAbsoluteGainSum: Double,
        untrimmedFIRPeakGain: Double,
        laneCorrectionGain: Double,
        wetFIRPeakGain: Double,
        complementaryCrossfadePeakGain: Double,
        endToEndPeakBound: Double,
        issues: [String]
    ) {
        self.logicalOutputIndex = logicalOutputIndex
        self.speakerName = speakerName
        self.activeMatrixInputCount = activeMatrixInputCount
        self.matrixAbsoluteGainSum = matrixAbsoluteGainSum
        self.untrimmedFIRPeakGain = untrimmedFIRPeakGain
        self.laneCorrectionGain = laneCorrectionGain
        self.wetFIRPeakGain = wetFIRPeakGain
        self.complementaryCrossfadePeakGain = complementaryCrossfadePeakGain
        self.endToEndPeakBound = endToEndPeakBound
        self.issues = issues
    }
}

public struct FIRSummedHeadroomReport: Equatable, Sendable {
    public var lanes: [FIRSummedHeadroomLaneReport]
    public var globalIssues: [String]

    public var isSafe: Bool { globalIssues.isEmpty && lanes.allSatisfy(\.isSafe) }
    public var maximumEndToEndPeakBound: Double {
        lanes.map(\.endToEndPeakBound).max() ?? 0
    }
    public var unsafeOutputIndices: [Int] {
        lanes.filter { !$0.isSafe }.map(\.logicalOutputIndex)
    }
    public var blockingSummary: String {
        let laneIssues = lanes.flatMap { lane in
            lane.issues.map { L("OUT \(lane.logicalOutputIndex + 1)：\($0)", "OUT \(lane.logicalOutputIndex + 1): \($0)") }
        }
        return (globalIssues + laneIssues).joined(separator: L("；", "; "))
    }

    public init(
        lanes: [FIRSummedHeadroomLaneReport],
        globalIssues: [String]
    ) {
        self.lanes = lanes
        self.globalIssues = globalIssues
    }
}

/// Offline-only FFT peak estimate. The runtime sentinel remains authoritative
/// for arbitrary waveform and inter-sample overloads.
public enum FIRFrequencyPeakGainEstimator {
    public static func maximumMagnitude(coefficients: [Float]) -> Double? {
        guard !coefficients.isEmpty,
              coefficients.count <= 1_048_576,
              coefficients.allSatisfy(\.isFinite),
              coefficients.count <= (Int.max / 2) else { return nil }
        let minimumCount = max(2_048, coefficients.count * 2)
        guard let transformCount = nextPowerOfTwo(minimumCount) else { return nil }
        var real = Array(repeating: 0.0, count: transformCount)
        let imaginary = Array(repeating: 0.0, count: transformCount)
        for index in coefficients.indices { real[index] = Double(coefficients[index]) }
        let transform: vDSP.DiscreteFourierTransform<Double>
        do {
            transform = try vDSP.DiscreteFourierTransform(
                count: transformCount,
                direction: .forward,
                transformType: .complexComplex,
                ofType: Double.self
            )
        } catch {
            return nil
        }
        let spectrum = transform.transform(real: real, imaginary: imaginary)
        var maximum = 0.0
        for index in 0...(transformCount / 2) {
            let magnitude = hypot(spectrum.real[index], spectrum.imaginary[index])
            guard magnitude.isFinite else { return nil }
            maximum = max(maximum, magnitude)
        }
        return maximum
    }

    private static func nextPowerOfTwo(_ value: Int) -> Int? {
        guard value > 0 else { return nil }
        var result = 1
        while result < value {
            guard result <= Int.max / 2 else { return nil }
            result <<= 1
        }
        return result
    }
}

public enum FIRSummedHeadroomPlanner {
    private static let tolerance = 1e-5

    public static func evaluate(
        deployment: FIRPlaybackDeployment,
        configuration: RouterConfiguration
    ) -> FIRSummedHeadroomReport {
        var globalIssues: [String] = []
        guard configuration.matrixInputCount > 0,
              configuration.matrixOutputCount > 0,
              configuration.matrixGains.count
                == configuration.matrixInputCount * configuration.matrixOutputCount else {
            return .init(lanes: [], globalIssues: [L("Matrix topology／gain storage 無效。", "Matrix topology or gain storage is invalid.")])
        }
        let outputs = deployment.lanes.map(\.logicalOutputIndex)
        if Set(outputs).count != outputs.count {
            globalIssues.append(L("FIR deployment 含重複 logical output。", "FIR deployment contains duplicate logical outputs."))
        }

        let lanes = deployment.lanes.map { deployed -> FIRSummedHeadroomLaneReport in
            var issues: [String] = []
            let output = deployed.logicalOutputIndex
            guard (0..<configuration.matrixOutputCount).contains(output) else {
                return .init(
                    logicalOutputIndex: output,
                    speakerName: deployed.lane.speakerName,
                    activeMatrixInputCount: 0,
                    matrixAbsoluteGainSum: .infinity,
                    untrimmedFIRPeakGain: .infinity,
                    laneCorrectionGain: 0,
                    wetFIRPeakGain: .infinity,
                    complementaryCrossfadePeakGain: .infinity,
                    endToEndPeakBound: .infinity,
                    issues: [L("logical output 超出 Matrix topology。", "Logical output exceeds Matrix topology.")]
                )
            }
            let rowStart = output * configuration.matrixInputCount
            var activeInputs = 0
            var matrixSum = 0.0
            for input in 0..<configuration.matrixInputCount {
                let gain = Double(configuration.matrixGains[rowStart + input])
                if !gain.isFinite {
                    issues.append(L("Matrix gain 含 NaN／Infinity。", "Matrix gain contains NaN or Infinity."))
                    matrixSum = .infinity
                    break
                }
                if abs(gain) > 0.000_001 { activeInputs += 1 }
                matrixSum += abs(gain)
                if !matrixSum.isFinite {
                    issues.append(L("Matrix absolute gain sum overflow。", "Matrix absolute gain sum overflow."))
                    break
                }
            }
            if matrixSum > 1 + tolerance {
                issues.append(String(
                    format: L("Σ|Matrix gain| %.4f 超過 1；最壞同相信號會在 FIR 前裁切。", "Σ|Matrix gain| %.4f exceeds 1; worst-case in-phase signals will clip before FIR."),
                    matrixSum
                ))
            }

            let correctionGain = deployed.lane.mode == .correction
                ? Double(deployed.lane.linearCorrectionGain) : 1
            if !correctionGain.isFinite || correctionGain <= 0 || correctionGain > 1 {
                issues.append(L("lane correction gain 不是 attenuation-only。", "Lane correction gain is not attenuation-only."))
            }
            let untrimmedPeak = deployed.lane.mode == .correction
                ? FIRFrequencyPeakGainEstimator.maximumMagnitude(
                    coefficients: deployed.coefficients) ?? .infinity
                : 1
            if !untrimmedPeak.isFinite {
                issues.append(L("無法取得有限的 FIR frequency peak gain。", "Unable to compute a finite FIR frequency peak gain."))
            }
            let wetPeak = untrimmedPeak * correctionGain
            if !wetPeak.isFinite {
                issues.append(L("FIR peak × lane trim overflow。", "FIR peak × lane trim overflow."))
            } else if wetPeak > 1 + tolerance {
                issues.append(String(
                    format: L("trim 後 FIR peak gain %.4f（%+.2f dB）仍高於 unity。", "Trimmed FIR peak gain %.4f (%+.2f dB) still exceeds unity."),
                    wetPeak,
                    20 * log10(wetPeak)
                ))
            }
            let crossfadePeak = complementaryCrossfadePeakBound(
                first: 1,
                second: wetPeak
            ) ?? .infinity
            let endToEnd = matrixSum * crossfadePeak
            if !endToEnd.isFinite {
                issues.append(L("end-to-end peak bound overflow。", "End-to-end peak bound overflow."))
            } else if endToEnd > 1 + tolerance,
                      matrixSum <= 1 + tolerance,
                      wetPeak <= 1 + tolerance {
                issues.append(L("合併 Matrix／FIR bound 超過 unity。", "Combined Matrix/FIR bound exceeds unity."))
            }
            return .init(
                logicalOutputIndex: output,
                speakerName: deployed.lane.speakerName,
                activeMatrixInputCount: activeInputs,
                matrixAbsoluteGainSum: matrixSum,
                untrimmedFIRPeakGain: untrimmedPeak,
                laneCorrectionGain: correctionGain,
                wetFIRPeakGain: wetPeak,
                complementaryCrossfadePeakGain: crossfadePeak,
                endToEndPeakBound: endToEnd,
                issues: Array(Set(issues)).sorted()
            )
        }
        return .init(lanes: lanes, globalIssues: globalIssues)
    }

    /// Re-evaluates only the live Matrix portion while retaining the offline
    /// FIR peak analysis. This is suitable for a UI gain edit and performs no
    /// FFT or allocation proportional to the FIR tap count.
    public static func reevaluateMatrix(
        report: FIRSummedHeadroomReport,
        configuration: RouterConfiguration
    ) -> FIRSummedHeadroomReport {
        guard configuration.matrixInputCount > 0,
              configuration.matrixOutputCount > 0,
              configuration.matrixGains.count
                == configuration.matrixInputCount * configuration.matrixOutputCount else {
            return .init(lanes: report.lanes, globalIssues: [
                L("Matrix topology／gain storage 無效。", "Matrix topology or gain storage is invalid.")
            ])
        }
        let lanes = report.lanes.map { previous -> FIRSummedHeadroomLaneReport in
            let output = previous.logicalOutputIndex
            guard (0..<configuration.matrixOutputCount).contains(output) else {
                var invalid = previous
                invalid.matrixAbsoluteGainSum = .infinity
                invalid.endToEndPeakBound = .infinity
                invalid.issues = [L("logical output 超出 Matrix topology。", "Logical output exceeds Matrix topology.")]
                return invalid
            }
            let rowStart = output * configuration.matrixInputCount
            var activeInputs = 0
            var matrixSum = 0.0
            var issues: [String] = []
            for input in 0..<configuration.matrixInputCount {
                let gain = Double(configuration.matrixGains[rowStart + input])
                guard gain.isFinite else {
                    matrixSum = .infinity
                    issues.append(L("Matrix gain 含 NaN／Infinity。", "Matrix gain contains NaN or Infinity."))
                    break
                }
                if abs(gain) > 0.000_001 { activeInputs += 1 }
                matrixSum += abs(gain)
            }
            if !matrixSum.isFinite {
                issues.append(L("Matrix absolute gain sum overflow。", "Matrix absolute gain sum overflow."))
            } else if matrixSum > 1 + tolerance {
                issues.append(String(
                    format: L("Σ|Matrix gain| %.4f 超過 1；最壞同相信號會在 FIR 前裁切。", "Σ|Matrix gain| %.4f exceeds 1; worst-case in-phase signals will clip before FIR."),
                    matrixSum
                ))
            }
            if !previous.laneCorrectionGain.isFinite || previous.laneCorrectionGain <= 0
                || previous.laneCorrectionGain > 1 {
                issues.append(L("lane correction gain 不是 attenuation-only。", "Lane correction gain is not attenuation-only."))
            }
            if !previous.untrimmedFIRPeakGain.isFinite {
                issues.append(L("無法取得有限的 FIR frequency peak gain。", "Unable to compute a finite FIR frequency peak gain."))
            }
            if !previous.wetFIRPeakGain.isFinite {
                issues.append(L("FIR peak × lane trim overflow。", "FIR peak × lane trim overflow."))
            } else if previous.wetFIRPeakGain > 1 + tolerance {
                issues.append(String(
                    format: L("trim 後 FIR peak gain %.4f（%+.2f dB）仍高於 unity。", "Trimmed FIR peak gain %.4f (%+.2f dB) still exceeds unity."),
                    previous.wetFIRPeakGain,
                    20 * log10(previous.wetFIRPeakGain)
                ))
            }
            let endToEnd = matrixSum * previous.complementaryCrossfadePeakGain
            if !endToEnd.isFinite {
                issues.append(L("end-to-end peak bound overflow。", "End-to-end peak bound overflow."))
            } else if endToEnd > 1 + tolerance,
                      matrixSum <= 1 + tolerance,
                      previous.wetFIRPeakGain <= 1 + tolerance {
                issues.append(L("合併 Matrix／FIR bound 超過 unity。", "Combined Matrix/FIR bound exceeds unity."))
            }
            var updated = previous
            updated.activeMatrixInputCount = activeInputs
            updated.matrixAbsoluteGainSum = matrixSum
            updated.endToEndPeakBound = endToEnd
            updated.issues = Array(Set(issues)).sorted()
            return updated
        }
        return .init(lanes: lanes, globalIssues: report.globalIssues)
    }

    /// Complementary non-negative A/B weights form a convex combination, so
    /// the worst bound is the larger endpoint—not their sum and not +6 dB.
    public static func complementaryCrossfadePeakBound(
        first: Double,
        second: Double
    ) -> Double? {
        guard first.isFinite, second.isFinite, first >= 0, second >= 0 else { return nil }
        return max(first, second)
    }
}
