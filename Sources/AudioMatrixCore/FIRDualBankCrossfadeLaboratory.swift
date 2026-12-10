import Foundation

public enum FIRCrossfadeBankSlot: String, Sendable {
    case a = "Bank A"
    case b = "Bank B"
}

public enum FIRCrossfadeMachineState: String, Sendable {
    case stableA
    case stableB
    case swapping
    case canceling
    case rollingBack
    case failedClosed
    case incompatible
}

public struct FIRCrossfadeBankDescriptor: Equatable, Sendable {
    public var id: UUID
    public var sampleRate: Double
    public var channelCount: Int
    public var latencySamples: Int

    public init(
        id: UUID = UUID(),
        sampleRate: Double,
        channelCount: Int,
        latencySamples: Int
    ) {
        self.id = id
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.latencySamples = latencySamples
    }
}

public struct FIRCrossfadeRenderResult: Sendable {
    public var output: [Float]
    public var bankBMix: [Float]
    public var nonFiniteSampleCount: Int
    public var peakBoundViolationCount: Int
}

/// Offline state machine and sample oracle. Inputs are already-rendered,
/// common-latency outputs from Bank A and Bank B; this type never touches the
/// playback graph or hardware.
public struct FIRDualBankCrossfadeMachine: Sendable {
    public let bankA: FIRCrossfadeBankDescriptor
    public let bankB: FIRCrossfadeBankDescriptor
    public private(set) var state: FIRCrossfadeMachineState
    public private(set) var stableSlot: FIRCrossfadeBankSlot = .a
    public private(set) var previousStableSlot: FIRCrossfadeBankSlot?
    public private(set) var bankBMix: Float = 0
    public private(set) var nonFiniteSampleCount = 0
    public private(set) var peakBoundViolationCount = 0

    private var transitionOrigin: FIRCrossfadeBankSlot = .a
    private var transitionTarget: FIRCrossfadeBankSlot = .a
    private var transitionStep: Float = 0
    private var transitionFramesRemaining = 0

    public init(bankA: FIRCrossfadeBankDescriptor, bankB: FIRCrossfadeBankDescriptor) {
        self.bankA = bankA
        self.bankB = bankB
        state = Self.compatible(bankA, bankB) ? .stableA : .incompatible
    }

    public var isCompatible: Bool { state != .incompatible }

    @discardableResult
    public mutating func requestSwap(
        to target: FIRCrossfadeBankSlot,
        rampFrames: Int
    ) -> Bool {
        guard isCompatible,
              rampFrames > 0,
              state == .stableA || state == .stableB,
              target != stableSlot else { return false }
        transitionOrigin = stableSlot
        transitionTarget = target
        startRamp(to: target, frames: rampFrames, state: .swapping)
        return true
    }

    @discardableResult
    public mutating func cancel(rampFrames: Int) -> Bool {
        guard state == .swapping, rampFrames > 0 else { return false }
        transitionTarget = transitionOrigin
        startRamp(to: transitionOrigin, frames: rampFrames, state: .canceling)
        return true
    }

    @discardableResult
    public mutating func rollback(rampFrames: Int) -> Bool {
        guard (state == .stableA || state == .stableB),
              let previousStableSlot,
              previousStableSlot != stableSlot,
              rampFrames > 0 else { return false }
        transitionOrigin = stableSlot
        transitionTarget = previousStableSlot
        startRamp(to: previousStableSlot, frames: rampFrames, state: .rollingBack)
        return true
    }

    public mutating func render(
        bankA bankAOutput: [Float],
        bankB bankBOutput: [Float]
    ) -> FIRCrossfadeRenderResult? {
        guard isCompatible, bankAOutput.count == bankBOutput.count else { return nil }
        var output = Array(repeating: Float.zero, count: bankAOutput.count)
        var mix = Array(repeating: bankBMix, count: bankAOutput.count)
        var callNonFiniteCount = 0
        var callPeakBoundViolationCount = 0
        for sample in bankAOutput.indices {
            advanceRampOneSample()
            mix[sample] = bankBMix
            let a = bankAOutput[sample]
            let b = bankBOutput[sample]
            guard a.isFinite, b.isFinite else {
                callNonFiniteCount += 1
                failClosed(a: a, b: b, output: &output[sample])
                mix[sample] = bankBMix
                continue
            }
            let value = a + (b - a) * bankBMix
            if !value.isFinite {
                callNonFiniteCount += 1
                failClosed(a: a, b: b, output: &output[sample])
                mix[sample] = bankBMix
                continue
            }
            output[sample] = value
            let convexPeakBound = max(abs(a), abs(b))
            if abs(value) > convexPeakBound + 0.000_002 {
                callPeakBoundViolationCount += 1
            }
        }
        nonFiniteSampleCount += callNonFiniteCount
        peakBoundViolationCount += callPeakBoundViolationCount
        return .init(
            output: output,
            bankBMix: mix,
            nonFiniteSampleCount: callNonFiniteCount,
            peakBoundViolationCount: callPeakBoundViolationCount
        )
    }

    private static func compatible(
        _ lhs: FIRCrossfadeBankDescriptor,
        _ rhs: FIRCrossfadeBankDescriptor
    ) -> Bool {
        lhs.sampleRate.isFinite
            && rhs.sampleRate.isFinite
            && lhs.sampleRate >= 8_000
            && abs(lhs.sampleRate - rhs.sampleRate) < 0.5
            && lhs.channelCount > 0
            && lhs.channelCount == rhs.channelCount
            && lhs.latencySamples > 0
            && lhs.latencySamples == rhs.latencySamples
    }

    private mutating func startRamp(
        to slot: FIRCrossfadeBankSlot,
        frames: Int,
        state: FIRCrossfadeMachineState
    ) {
        let targetMix: Float = slot == .b ? 1 : 0
        transitionStep = (targetMix - bankBMix) / Float(frames)
        transitionFramesRemaining = frames
        self.state = state
    }

    private mutating func advanceRampOneSample() {
        guard transitionFramesRemaining > 0 else { return }
        bankBMix += transitionStep
        transitionFramesRemaining -= 1
        if transitionFramesRemaining == 0 {
            bankBMix = transitionTarget == .b ? 1 : 0
            let completedState = state
            let departedSlot = stableSlot
            stableSlot = transitionTarget
            if completedState == .swapping || completedState == .rollingBack {
                previousStableSlot = departedSlot
            }
            state = stableSlot == .a ? .stableA : .stableB
            transitionStep = 0
        }
    }

    private mutating func failClosed(
        a: Float,
        b: Float,
        output: inout Float
    ) {
        let preferred = stableSlot == .a ? a : b
        let alternate = stableSlot == .a ? b : a
        output = preferred.isFinite ? preferred : (alternate.isFinite ? alternate : 0)
        bankBMix = stableSlot == .b ? 1 : 0
        transitionFramesRemaining = 0
        transitionStep = 0
        state = .failedClosed
    }
}

public struct FIRDualBankCrossfadeLaboratoryReport: Sendable {
    public var identicalBankMaximumResidual: Float
    public var segmentationMaximumResidual: Float
    public var differentBankPeak: Float
    public var differentBankPeakBound: Float
    public var cancelReturnedToA: Bool
    public var rollbackReturnedToA: Bool
    public var nonFiniteFailedClosed: Bool
    public var incompatibleLatencyRejected: Bool
    public var transitionOutput: [Float]
    public var transitionBankBMix: [Float]

    public var allPassed: Bool {
        identicalBankMaximumResidual <= 0.000_001
            && segmentationMaximumResidual <= 0.000_001
            && differentBankPeak <= differentBankPeakBound + 0.000_002
            && cancelReturnedToA
            && rollbackReturnedToA
            && nonFiniteFailedClosed
            && incompatibleLatencyRejected
    }
}

public enum FIRDualBankCrossfadeLaboratory {
    public static func run() -> FIRDualBankCrossfadeLaboratoryReport {
        let descriptorA = FIRCrossfadeBankDescriptor(
            sampleRate: 96_000, channelCount: 12, latencySamples: 256)
        let descriptorB = FIRCrossfadeBankDescriptor(
            sampleRate: 96_000, channelCount: 12, latencySamples: 256)
        let frameCount = 128
        let signal = (0..<frameCount).map {
            Float(sin(Double($0) * 2 * .pi / 19) * 0.72)
        }

        var identical = FIRDualBankCrossfadeMachine(bankA: descriptorA, bankB: descriptorB)
        _ = identical.requestSwap(to: .b, rampFrames: 73)
        let identicalResult = identical.render(bankA: signal, bankB: signal)
        let identicalResidual = zip(identicalResult?.output ?? [], signal)
            .map { abs($0 - $1) }.max() ?? .infinity

        var contiguous = FIRDualBankCrossfadeMachine(bankA: descriptorA, bankB: descriptorB)
        var segmented = FIRDualBankCrossfadeMachine(bankA: descriptorA, bankB: descriptorB)
        _ = contiguous.requestSwap(to: .b, rampFrames: 73)
        _ = segmented.requestSwap(to: .b, rampFrames: 73)
        let bankBSignal = signal.enumerated().map { index, value in
            value * 0.55 + Float(cos(Double(index) * 2 * .pi / 11) * 0.12)
        }
        let contiguousOutput = contiguous.render(bankA: signal, bankB: bankBSignal)?.output ?? []
        var segmentedOutput: [Float] = []
        let pattern = [3, 17, 1, 29, 8, 31, 5, 34]
        var offset = 0
        for count in pattern where offset < frameCount {
            let end = min(frameCount, offset + count)
            let result = segmented.render(
                bankA: Array(signal[offset..<end]),
                bankB: Array(bankBSignal[offset..<end])
            )
            segmentedOutput.append(contentsOf: result?.output ?? [])
            offset = end
        }
        if offset < frameCount {
            let result = segmented.render(
                bankA: Array(signal[offset..<frameCount]),
                bankB: Array(bankBSignal[offset..<frameCount])
            )
            segmentedOutput.append(contentsOf: result?.output ?? [])
        }
        let segmentationResidual = zip(contiguousOutput, segmentedOutput)
            .map { abs($0 - $1) }.max() ?? .infinity

        var different = FIRDualBankCrossfadeMachine(bankA: descriptorA, bankB: descriptorB)
        _ = different.requestSwap(to: .b, rampFrames: 64)
        let bankAConstant = Array(repeating: Float(0.8), count: 64)
        let bankBConstant = Array(repeating: Float(-0.6), count: 64)
        let differentResult = different.render(bankA: bankAConstant, bankB: bankBConstant)
        let differentPeak = differentResult?.output.map(abs).max() ?? .infinity

        var cancel = FIRDualBankCrossfadeMachine(bankA: descriptorA, bankB: descriptorB)
        _ = cancel.requestSwap(to: .b, rampFrames: 8)
        _ = cancel.render(bankA: [0, 0, 0], bankB: [1, 1, 1])
        _ = cancel.cancel(rampFrames: 3)
        _ = cancel.render(bankA: [0, 0, 0], bankB: [1, 1, 1])

        var rollback = FIRDualBankCrossfadeMachine(bankA: descriptorA, bankB: descriptorB)
        _ = rollback.requestSwap(to: .b, rampFrames: 4)
        _ = rollback.render(bankA: [0, 0, 0, 0], bankB: [1, 1, 1, 1])
        let rollbackAccepted = rollback.rollback(rampFrames: 4)
        _ = rollback.render(bankA: [0, 0, 0, 0], bankB: [1, 1, 1, 1])

        var nonFinite = FIRDualBankCrossfadeMachine(bankA: descriptorA, bankB: descriptorB)
        _ = nonFinite.requestSwap(to: .b, rampFrames: 4)
        let nonFiniteResult = nonFinite.render(bankA: [0.25], bankB: [.nan])

        let incompatibleB = FIRCrossfadeBankDescriptor(
            sampleRate: 96_000, channelCount: 12, latencySamples: 128)
        var incompatible = FIRDualBankCrossfadeMachine(
            bankA: descriptorA, bankB: incompatibleB)
        let incompatibleRejected = !incompatible.requestSwap(to: .b, rampFrames: 64)

        return .init(
            identicalBankMaximumResidual: identicalResidual,
            segmentationMaximumResidual: segmentationResidual,
            differentBankPeak: differentPeak,
            differentBankPeakBound: 0.8,
            cancelReturnedToA: cancel.state == .stableA && cancel.bankBMix == 0,
            rollbackReturnedToA: rollbackAccepted
                && rollback.state == .stableA && rollback.bankBMix == 0,
            nonFiniteFailedClosed: nonFinite.state == .failedClosed
                && nonFiniteResult?.nonFiniteSampleCount == 1
                && nonFiniteResult?.output.allSatisfy(\.isFinite) == true,
            incompatibleLatencyRejected: incompatible.state == .incompatible
                && incompatibleRejected,
            transitionOutput: differentResult?.output ?? [],
            transitionBankBMix: differentResult?.bankBMix ?? []
        )
    }
}
