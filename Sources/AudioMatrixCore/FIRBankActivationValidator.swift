import AudioMatrixDSP
import Foundation

public struct FIRBankActivationValidationReport: Equatable, Sendable {
    public var laneCount: Int
    public var correctionLaneCount: Int
    public var latencySamples: Int
    public var maximumDryResidual: Double
    public var maximumCorrectionGainResidual: Double
    public var maximumSegmentationResidual: Double
    public var nonFiniteSampleCount: UInt64
    public var overloadSampleCount: UInt64
    public var fixedProcessedBlockCount: UInt64
    public var irregularProcessedBlockCount: UInt64
    public var irregularCallbackPattern: [Int]

    public var passed: Bool {
        laneCount > 0
            && latencySamples > 0
            && maximumDryResidual < 1e-6
            && maximumCorrectionGainResidual < 1e-6
            && maximumSegmentationResidual < 1e-6
            && nonFiniteSampleCount == 0
            && overloadSampleCount == 0
            && fixedProcessedBlockCount == irregularProcessedBlockCount
    }
}

/// Offline, deterministic admission test for one complete FIR bank. It verifies
/// the latency-matched dry boundary, bank-wide wet ramp and callback-boundary
/// invariance without touching the live Matrix render path.
public enum FIRBankActivationValidator {
    public static func validate(
        plan: FIRBankPlan,
        validatedAssets: [FIRFilterID: ValidatedFIRCoefficientAsset]
    ) -> FIRBankActivationValidationReport? {
        guard plan.canLoad,
              let dryBank = makeBank(plan: plan, validatedAssets: validatedAssets),
              let correctionBank = makeBank(plan: plan, validatedAssets: validatedAssets),
              let fixedBank = makeBank(plan: plan, validatedAssets: validatedAssets),
              let irregularBank = makeBank(plan: plan, validatedAssets: validatedAssets) else {
            return nil
        }
        defer {
            AMRFIRBankDestroy(dryBank)
            AMRFIRBankDestroy(correctionBank)
            AMRFIRBankDestroy(fixedBank)
            AMRFIRBankDestroy(irregularBank)
        }

        let laneCount = plan.lanes.count
        let latency = Int(AMRFIRBankGetLatency(dryBank))
        guard latency == plan.partitionSize else { return nil }
        let frameCount = latency * 4 + 37
        let dryInput = PlanarFloatStorage(channelCount: laneCount, frameCount: frameCount)
        let dryOutput = PlanarFloatStorage(channelCount: laneCount, frameCount: frameCount)
        for channel in 0..<laneCount { dryInput[channel][0] = Float(channel + 1) * 0.01 }
        AMRFIRBankSetWetMix(dryBank, 0, 0)
        guard AMRFIRBankBeginProcessing(dryBank) else { return nil }
        process(bank: dryBank, input: dryInput, output: dryOutput, pattern: [plan.partitionSize])
        AMRFIRBankEndProcessing(dryBank)

        var maximumDryResidual = 0.0
        for channel in 0..<laneCount {
            for frame in 0..<frameCount {
                let expected = frame == latency ? Double(channel + 1) * 0.01 : 0
                maximumDryResidual = max(
                    maximumDryResidual,
                    abs(Double(dryOutput[channel][frame]) - expected)
                )
            }
        }

        let correctionInput = PlanarFloatStorage(
            channelCount: laneCount,
            frameCount: frameCount
        )
        let correctionOutput = PlanarFloatStorage(
            channelCount: laneCount,
            frameCount: frameCount
        )
        for channel in 0..<laneCount { correctionInput[channel][0] = 0.01 }
        AMRFIRBankSetWetMix(correctionBank, 1, 0)
        guard AMRFIRBankBeginProcessing(correctionBank) else { return nil }
        process(
            bank: correctionBank,
            input: correctionInput,
            output: correctionOutput,
            pattern: [1, 7, max(1, latency - 3), latency + 5]
        )
        AMRFIRBankEndProcessing(correctionBank)
        var maximumCorrectionGainResidual = 0.0
        for (channel, lane) in plan.lanes.enumerated() {
            let coefficients: [Float]
            switch lane.mode {
            case .latencyMatchedDelta:
                coefficients = [1]
            case .correction:
                guard let filterID = lane.filterID,
                      let asset = validatedAssets[filterID] else { return nil }
                coefficients = asset.asset.coefficients
            }
            let gain = lane.mode == .correction
                ? Double(lane.linearCorrectionGain) : 1
            for frame in 0..<frameCount {
                let coefficientIndex = frame - latency
                let expected = coefficientIndex >= 0
                        && coefficientIndex < coefficients.count
                    ? Double(coefficients[coefficientIndex]) * gain * 0.01 : 0
                maximumCorrectionGainResidual = max(
                    maximumCorrectionGainResidual,
                    abs(Double(correctionOutput[channel][frame]) - expected)
                )
            }
        }

        let input = PlanarFloatStorage(channelCount: laneCount, frameCount: frameCount)
        fillDeterministicProbe(input)
        let fixedOutput = PlanarFloatStorage(channelCount: laneCount, frameCount: frameCount)
        let irregularOutput = PlanarFloatStorage(channelCount: laneCount, frameCount: frameCount)
        AMRFIRBankSetWetMix(fixedBank, 0, 0)
        AMRFIRBankSetWetMix(irregularBank, 0, 0)
        guard AMRFIRBankBeginProcessing(fixedBank),
              AMRFIRBankBeginProcessing(irregularBank) else { return nil }
        let rampFrames = UInt32(max(1, latency * 2))
        AMRFIRBankSetWetMix(fixedBank, 1, rampFrames)
        AMRFIRBankSetWetMix(irregularBank, 1, rampFrames)
        let irregularPattern = [1, 7, max(1, latency - 3), latency + 5, 13, 2]
        process(bank: fixedBank, input: input, output: fixedOutput, pattern: [plan.partitionSize])
        process(bank: irregularBank, input: input, output: irregularOutput, pattern: irregularPattern)

        var maximumSegmentationResidual = 0.0
        for channel in 0..<laneCount {
            for frame in 0..<frameCount {
                maximumSegmentationResidual = max(
                    maximumSegmentationResidual,
                    abs(Double(fixedOutput[channel][frame] - irregularOutput[channel][frame]))
                )
            }
        }
        let nonFinite = AMRFIRBankGetNonFiniteSampleCount(fixedBank)
            + AMRFIRBankGetNonFiniteSampleCount(irregularBank)
        let overloads = AMRFIRBankGetOverloadSampleCount(fixedBank)
            + AMRFIRBankGetOverloadSampleCount(irregularBank)
        let fixedBlocks = (0..<laneCount).reduce(UInt64.zero) {
            $0 + AMRFIRBankGetProcessedBlockCount(fixedBank, UInt32($1))
        }
        let irregularBlocks = (0..<laneCount).reduce(UInt64.zero) {
            $0 + AMRFIRBankGetProcessedBlockCount(irregularBank, UInt32($1))
        }
        AMRFIRBankEndProcessing(fixedBank)
        AMRFIRBankEndProcessing(irregularBank)
        return .init(
            laneCount: laneCount,
            correctionLaneCount: plan.correctionLaneCount,
            latencySamples: latency,
            maximumDryResidual: maximumDryResidual,
            maximumCorrectionGainResidual: maximumCorrectionGainResidual,
            maximumSegmentationResidual: maximumSegmentationResidual,
            nonFiniteSampleCount: nonFinite,
            overloadSampleCount: overloads,
            fixedProcessedBlockCount: fixedBlocks,
            irregularProcessedBlockCount: irregularBlocks,
            irregularCallbackPattern: irregularPattern
        )
    }

    private static func makeBank(
        plan: FIRBankPlan,
        validatedAssets: [FIRFilterID: ValidatedFIRCoefficientAsset]
    ) -> OpaquePointer? {
        guard let bank = AMRFIRBankCreate(
            UInt32(plan.lanes.count), UInt32(plan.maximumTapCount), UInt32(plan.partitionSize)
        ) else { return nil }
        for (index, lane) in plan.lanes.enumerated() {
            let coefficients: [Float]
            switch lane.mode {
            case .latencyMatchedDelta:
                coefficients = [1]
            case .correction:
                guard let filterID = lane.filterID,
                      let asset = validatedAssets[filterID],
                      abs(asset.asset.sampleRate - plan.sampleRate) < 0.5,
                      asset.asset.tapCount <= plan.maximumTapCount else {
                    AMRFIRBankDestroy(bank)
                    return nil
                }
                coefficients = asset.asset.coefficients
            }
            let configured = coefficients.withUnsafeBufferPointer {
                AMRFIRBankConfigureChannel(
                    bank, UInt32(index), $0.baseAddress!, UInt32($0.count),
                    lane.linearCorrectionGain)
            }
            guard configured,
                  AMRFIRBankSetCorrectionEnabled(
                    bank, UInt32(index), lane.mode == .correction) else {
                AMRFIRBankDestroy(bank)
                return nil
            }
        }
        return bank
    }

    private static func process(
        bank: OpaquePointer,
        input: PlanarFloatStorage,
        output: PlanarFloatStorage,
        pattern: [Int]
    ) {
        var offset = 0
        var patternIndex = 0
        while offset < input.frameCount {
            let frames = min(pattern[patternIndex % pattern.count], input.frameCount - offset)
            let inputPointers = input.pointers.map { UnsafePointer($0.advanced(by: offset)) }
            var outputPointers = output.pointers.map { $0.advanced(by: offset) }
            inputPointers.withUnsafeBufferPointer { inputBuffer in
                outputPointers.withUnsafeMutableBufferPointer { outputBuffer in
                    AMRFIRBankProcessPlanar(
                        bank, inputBuffer.baseAddress!, outputBuffer.baseAddress!, UInt32(frames))
                }
            }
            offset += frames
            patternIndex += 1
        }
    }

    private static func fillDeterministicProbe(_ storage: PlanarFloatStorage) {
        var state: UInt32 = 0x9e37_79b9
        for frame in 0..<storage.frameCount {
            for channel in 0..<storage.channelCount {
                state = 1_664_525 &* state &+ 1_013_904_223
                storage[channel][frame] = (Float(state) / Float(UInt32.max) * 2 - 1) * 0.05
            }
        }
    }
}

private final class PlanarFloatStorage {
    let channelCount: Int
    let frameCount: Int
    let pointers: [UnsafeMutablePointer<Float>]

    init(channelCount: Int, frameCount: Int) {
        self.channelCount = channelCount
        self.frameCount = frameCount
        pointers = (0..<channelCount).map { _ in
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: frameCount)
            pointer.initialize(repeating: 0, count: frameCount)
            return pointer
        }
    }

    deinit {
        for pointer in pointers {
            pointer.deinitialize(count: frameCount)
            pointer.deallocate()
        }
    }

    subscript(channel: Int) -> UnsafeMutablePointer<Float> { pointers[channel] }
}
