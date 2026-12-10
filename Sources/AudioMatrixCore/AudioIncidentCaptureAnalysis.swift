import Foundation

public struct AudioIncidentCaptureAnalysis: Equatable, Sendable {
    public let sampleCount: Int
    public let inputPeak: Double
    public let outputPeak: Double
    public let fittedLinearGain: Double?
    public let fittedGainDecibels: Double?
    public let correlation: Double?
    public let residualPeak: Double?
    public let residualRMS: Double?
    public let maximumInputStep: Double

    /// A direct, time-aligned route whose captured output differs from the
    /// input only by a scalar gain. This is deliberately a one-way finding:
    /// false can also mean that intentional delay/phase/FIR processing exists.
    public var isNearPerfectScalarTransfer: Bool {
        guard let correlation, let residualPeak, let residualRMS else { return false }
        let reference = max(outputPeak, 1e-12)
        return abs(correlation) >= 0.999_999
            && residualPeak <= max(1e-7, reference * 1e-5)
            && residualRMS <= max(1e-8, reference * 1e-6)
    }

    public static func analyze(
        input: [Float],
        output: [Float]
    ) -> AudioIncidentCaptureAnalysis? {
        guard input.count == output.count, !input.isEmpty else { return nil }

        var dotInputOutput = 0.0
        var inputEnergy = 0.0
        var outputEnergy = 0.0
        var inputPeak = 0.0
        var outputPeak = 0.0
        var maximumInputStep = 0.0
        var previousInput = Double(input[0])

        for index in input.indices {
            let source = Double(input[index])
            let destination = Double(output[index])
            guard source.isFinite, destination.isFinite else { return nil }
            dotInputOutput += source * destination
            inputEnergy += source * source
            outputEnergy += destination * destination
            inputPeak = max(inputPeak, abs(source))
            outputPeak = max(outputPeak, abs(destination))
            if index > input.startIndex {
                maximumInputStep = max(maximumInputStep, abs(source - previousInput))
            }
            previousInput = source
        }

        guard inputEnergy > 1e-24, outputEnergy > 1e-24 else {
            return .init(
                sampleCount: input.count,
                inputPeak: inputPeak,
                outputPeak: outputPeak,
                fittedLinearGain: nil,
                fittedGainDecibels: nil,
                correlation: nil,
                residualPeak: nil,
                residualRMS: nil,
                maximumInputStep: maximumInputStep
            )
        }

        let gain = dotInputOutput / inputEnergy
        let correlation = dotInputOutput / sqrt(inputEnergy * outputEnergy)
        var residualPeak = 0.0
        var residualEnergy = 0.0
        for index in input.indices {
            let residual = Double(output[index]) - gain * Double(input[index])
            residualPeak = max(residualPeak, abs(residual))
            residualEnergy += residual * residual
        }

        return .init(
            sampleCount: input.count,
            inputPeak: inputPeak,
            outputPeak: outputPeak,
            fittedLinearGain: gain,
            fittedGainDecibels: gain == 0 ? nil : 20 * log10(abs(gain)),
            correlation: correlation,
            residualPeak: residualPeak,
            residualRMS: sqrt(residualEnergy / Double(input.count)),
            maximumInputStep: maximumInputStep
        )
    }
}

/// Processing facts frozen when a two-point incident capture is armed.  The
/// classifier uses them only to decide whether same-sample scalar comparison
/// is valid; they never alter the realtime graph.
public struct AudioIncidentCaptureProcessingContext: Equatable, Sendable {
    public var activeMatrixInputCount: Int
    public var selectedMatrixGain: Double
    public var outputTrimTargetDecibels: Double
    public var outputPolarityInverted: Bool
    public var outputDelayMilliseconds: Double
    public var outputPhaseAlignmentEnabled: Bool
    public var playbackFIRInstalled: Bool
    public var realtimeLoudnessEnabled: Bool
    public var bassManagementEnabled: Bool

    public init(
        activeMatrixInputCount: Int,
        selectedMatrixGain: Double,
        outputTrimTargetDecibels: Double,
        outputPolarityInverted: Bool = false,
        outputDelayMilliseconds: Double = 0,
        outputPhaseAlignmentEnabled: Bool = false,
        playbackFIRInstalled: Bool = false,
        realtimeLoudnessEnabled: Bool = false,
        bassManagementEnabled: Bool = false
    ) {
        self.activeMatrixInputCount = activeMatrixInputCount
        self.selectedMatrixGain = selectedMatrixGain
        self.outputTrimTargetDecibels = outputTrimTargetDecibels
        self.outputPolarityInverted = outputPolarityInverted
        self.outputDelayMilliseconds = outputDelayMilliseconds
        self.outputPhaseAlignmentEnabled = outputPhaseAlignmentEnabled
        self.playbackFIRInstalled = playbackFIRInstalled
        self.realtimeLoudnessEnabled = realtimeLoudnessEnabled
        self.bassManagementEnabled = bassManagementEnabled
    }

    public var scalarComparisonAmbiguities: [AudioIncidentCaptureAmbiguity] {
        var result: [AudioIncidentCaptureAmbiguity] = []
        if activeMatrixInputCount != 1 {
            result.append(.nonExclusiveMatrixPath)
        }
        if !selectedMatrixGain.isFinite || abs(selectedMatrixGain) <= 0.000_001 {
            result.append(.invalidSelectedMatrixGain)
        }
        if !outputTrimTargetDecibels.isFinite
            || outputTrimTargetDecibels < LowFrequencyLevelAlignment.minimumFinalGainDB
            || outputTrimTargetDecibels > 10 {
            result.append(.invalidOutputTrimTarget)
        }
        if abs(outputDelayMilliseconds) > 0.000_001 {
            result.append(.outputDelayActive)
        }
        if outputPhaseAlignmentEnabled {
            result.append(.outputPhaseAlignmentActive)
        }
        if playbackFIRInstalled {
            result.append(.playbackFIRInstalled)
        }
        if realtimeLoudnessEnabled {
            result.append(.realtimeLoudnessActive)
        }
        if bassManagementEnabled { result.append(.bassManagementActive) }
        return result
    }
}

public enum AudioIncidentCaptureVerdict: String, Equatable, Sendable {
    /// The two captured points differ only by one fixed scalar.  This is
    /// strong evidence that the captured digital path did not create a burst.
    case digitalPathPreserved
    /// A path that should be scalar-only produced an unexplained residual.
    case routerPathDivergence
    /// Intentional or changing processing makes the two-point comparison
    /// unable to assign responsibility.
    case indeterminate
    /// There was not enough finite signal to perform a useful comparison.
    case insufficientSignal
}

public enum AudioIncidentCaptureAmbiguity: String, Equatable, Hashable, Sendable {
    case analysisUnavailable
    case insufficientSignalEnergy
    case processingContextUnavailable
    case processingChangedDuringCapture
    case nonExclusiveMatrixPath
    case invalidSelectedMatrixGain
    case invalidOutputTrimTarget
    case outputDelayActive
    case outputPhaseAlignmentActive
    case playbackFIRInstalled
    case realtimeLoudnessActive
    case bassManagementActive
}

public struct AudioIncidentCaptureClassification: Equatable, Sendable {
    public var verdict: AudioIncidentCaptureVerdict
    public var ambiguities: [AudioIncidentCaptureAmbiguity]

    public init(
        verdict: AudioIncidentCaptureVerdict,
        ambiguities: [AudioIncidentCaptureAmbiguity] = []
    ) {
        self.verdict = verdict
        self.ambiguities = ambiguities
    }

    public var isActionableRouterDivergence: Bool {
        verdict == .routerPathDivergence
    }
}

public enum AudioIncidentCaptureClassifier {
    /// Produces a conservative four-state verdict.  A non-scalar result is
    /// actionable only when the selected route was exclusive, stable and had
    /// no intentional time/frequency processing.  This avoids calling normal
    /// FIR, all-pass or loudness behavior a random-noise bug.
    public static func classify(
        analysis: AudioIncidentCaptureAnalysis?,
        context: AudioIncidentCaptureProcessingContext?,
        processingContextStable: Bool
    ) -> AudioIncidentCaptureClassification {
        guard let analysis else {
            return .init(
                verdict: .insufficientSignal,
                ambiguities: [.analysisUnavailable]
            )
        }

        if analysis.isNearPerfectScalarTransfer {
            return .init(verdict: .digitalPathPreserved)
        }

        // A completely silent window cannot establish either a clean scalar
        // path or an unexplained residual. One-sided energy remains useful:
        // on a transparent route, output without input (or vice versa) is a
        // real digital-path divergence.
        if analysis.inputPeak <= 1e-12 && analysis.outputPeak <= 1e-12 {
            return .init(
                verdict: .insufficientSignal,
                ambiguities: [.insufficientSignalEnergy]
            )
        }

        guard let context else {
            return .init(
                verdict: .indeterminate,
                ambiguities: [.processingContextUnavailable]
            )
        }

        var ambiguities = context.scalarComparisonAmbiguities
        if !processingContextStable {
            ambiguities.insert(.processingChangedDuringCapture, at: 0)
        }

        guard ambiguities.isEmpty else {
            return .init(verdict: .indeterminate, ambiguities: ambiguities)
        }
        return .init(verdict: .routerPathDivergence)
    }
}
