import Foundation

/// Control-plane proof that the complete attenuation snapshot owned by the
/// app is the same snapshot currently exposed by the realtime graph.  This
/// intentionally compares target gain, not current gain: current gain is
/// allowed to move during the click-free ramp after a valid submission.
public enum OutputTrimContractState: String, Equatable, Sendable {
    case inactive
    case waiting
    case passed
    case failed
}

public enum OutputTrimContractIssue: String, Equatable, Sendable {
    case none
    case diagnosticsUnavailable
    case channelCountMismatch
    case invalidExpectedTarget
    case invalidRuntimeTarget
    case inconsistentGeneration
    case targetMismatch
}

public struct OutputTrimContractMismatch: Equatable, Sendable {
    public var outputIndex: Int
    public var expectedDecibels: Double
    public var observedDecibels: Double
    public var absoluteErrorDecibels: Double

    public init(
        outputIndex: Int,
        expectedDecibels: Double,
        observedDecibels: Double,
        absoluteErrorDecibels: Double
    ) {
        self.outputIndex = outputIndex
        self.expectedDecibels = expectedDecibels
        self.observedDecibels = observedDecibels
        self.absoluteErrorDecibels = absoluteErrorDecibels
    }
}

public struct OutputTrimContractAudit: Equatable, Sendable {
    public var state: OutputTrimContractState
    public var issue: OutputTrimContractIssue
    public var expectedOutputCount: Int
    public var observedOutputCount: Int
    public var snapshotGeneration: UInt64
    public var toleranceDecibels: Double
    public var maximumAbsoluteErrorDecibels: Double
    public var invalidExpectedOutputIndices: [Int]
    public var invalidRuntimeOutputIndices: [Int]
    public var mismatches: [OutputTrimContractMismatch]

    public init(
        state: OutputTrimContractState = .inactive,
        issue: OutputTrimContractIssue = .none,
        expectedOutputCount: Int = 0,
        observedOutputCount: Int = 0,
        snapshotGeneration: UInt64 = 0,
        toleranceDecibels: Double = 0.02,
        maximumAbsoluteErrorDecibels: Double = 0,
        invalidExpectedOutputIndices: [Int] = [],
        invalidRuntimeOutputIndices: [Int] = [],
        mismatches: [OutputTrimContractMismatch] = []
    ) {
        self.state = state
        self.issue = issue
        self.expectedOutputCount = expectedOutputCount
        self.observedOutputCount = observedOutputCount
        self.snapshotGeneration = snapshotGeneration
        self.toleranceDecibels = toleranceDecibels
        self.maximumAbsoluteErrorDecibels = maximumAbsoluteErrorDecibels
        self.invalidExpectedOutputIndices = invalidExpectedOutputIndices
        self.invalidRuntimeOutputIndices = invalidRuntimeOutputIndices
        self.mismatches = mismatches
    }

    public var passed: Bool { state == .passed }
}

public enum OutputTrimContractAuditor {
    public static func audit(
        expectedDecibels: [Double]?,
        runtimeDiagnostics: [OutputLevelTrimRuntimeDiagnostics],
        toleranceDecibels requestedTolerance: Double = 0.02,
        permittedLFELimitedOutputs: Set<Int> = []
    ) -> OutputTrimContractAudit {
        let tolerance = requestedTolerance.isFinite && requestedTolerance >= 0
            ? requestedTolerance
            : 0.02
        guard let expectedDecibels else {
            return .init(
                state: .inactive,
                expectedOutputCount: 0,
                observedOutputCount: runtimeDiagnostics.count,
                snapshotGeneration: runtimeDiagnostics.first?.snapshotGeneration ?? 0,
                toleranceDecibels: tolerance
            )
        }
        guard !runtimeDiagnostics.isEmpty else {
            return .init(
                state: .waiting,
                issue: .diagnosticsUnavailable,
                expectedOutputCount: expectedDecibels.count,
                observedOutputCount: 0,
                toleranceDecibels: tolerance
            )
        }

        let generation = runtimeDiagnostics[0].snapshotGeneration
        let invalidExpected = expectedDecibels.indices.filter {
            let db = expectedDecibels[$0]
            return !db.isFinite
                || db < LowFrequencyLevelAlignment.minimumFinalGainDB
                || db > (permittedLFELimitedOutputs.contains($0) ? 10 : 0)
        }
        let invalidRuntime = runtimeDiagnostics.indices.filter {
            let gain = runtimeDiagnostics[$0].targetLinearGain
            let protected = permittedLFELimitedOutputs.contains($0)
                && runtimeDiagnostics[$0].lfeProtectionMode == 2
            return !gain.isFinite || gain <= 0 || gain > (protected ? Float(pow(10, 0.5)) : 1)
        }
        let generations = Set(runtimeDiagnostics.map(\.snapshotGeneration))

        var mismatches: [OutputTrimContractMismatch] = []
        var maximumError = 0.0
        if invalidExpected.isEmpty && invalidRuntime.isEmpty {
            let comparableCount = min(expectedDecibels.count, runtimeDiagnostics.count)
            mismatches.reserveCapacity(comparableCount)
            for output in 0..<comparableCount {
                let observed = runtimeDiagnostics[output].targetDecibels
                let error = abs(expectedDecibels[output] - observed)
                maximumError = max(maximumError, error)
                if error > tolerance {
                    mismatches.append(.init(
                        outputIndex: output,
                        expectedDecibels: expectedDecibels[output],
                        observedDecibels: observed,
                        absoluteErrorDecibels: error
                    ))
                }
            }
        }

        let issue: OutputTrimContractIssue
        if expectedDecibels.count != runtimeDiagnostics.count {
            issue = .channelCountMismatch
        } else if !invalidExpected.isEmpty {
            issue = .invalidExpectedTarget
        } else if !invalidRuntime.isEmpty {
            issue = .invalidRuntimeTarget
        } else if generations.count != 1 {
            issue = .inconsistentGeneration
        } else if !mismatches.isEmpty {
            issue = .targetMismatch
        } else {
            issue = .none
        }

        return .init(
            state: issue == .none ? .passed : .failed,
            issue: issue,
            expectedOutputCount: expectedDecibels.count,
            observedOutputCount: runtimeDiagnostics.count,
            snapshotGeneration: generation,
            toleranceDecibels: tolerance,
            maximumAbsoluteErrorDecibels: maximumError,
            invalidExpectedOutputIndices: invalidExpected,
            invalidRuntimeOutputIndices: invalidRuntime,
            mismatches: mismatches
        )
    }
}
