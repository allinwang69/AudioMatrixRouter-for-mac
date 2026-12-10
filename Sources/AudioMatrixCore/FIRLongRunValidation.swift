import AudioMatrixDSP
import Foundation

public struct FIRLongRunValidationReport: Equatable, Sendable {
    public var sampleRate: Double
    public var simulatedDurationSeconds: Double
    public var tapCount: Int
    public var partitionSize: Int
    public var fixedCallbackFrames: Int
    public var irregularCallbackPattern: [Int]
    public var residualRMS: Double
    public var maximumResidual: Double
    public var discontinuityCount: Int
    public var nonFiniteSampleCount: Int
    public var fixedBlockCount: UInt64
    public var irregularBlockCount: UInt64
    public var outputRMS: Double

    public var passed: Bool {
        residualRMS < 1e-7
            && maximumResidual < 1e-6
            && discontinuityCount == 0
            && nonFiniteSampleCount == 0
            && fixedBlockCount == irregularBlockCount
            && outputRMS.isFinite
    }
}

/// Compares one continuous render against an aggressively irregular callback
/// segmentation. Identical sample streams prove callback boundaries do not add
/// gaps, duplicate samples, or discontinuities in the partitioned engine.
public enum FIRLongRunValidation {
    public static func run(
        simulatedDurationSeconds: Double = 5,
        sampleRate: Double = 96_000,
        tapCount: Int = 32_768,
        partitionSize: Int = 256
    ) -> FIRLongRunValidationReport? {
        guard simulatedDurationSeconds > 0,
              sampleRate > 0,
              tapCount > 0,
              partitionSize > 0,
              tapCount <= Int(UInt32.max),
              partitionSize <= Int(UInt32.max),
              let fixed = AMRPartitionedFIRCreate(UInt32(tapCount), UInt32(partitionSize)) else {
            return nil
        }
        defer { AMRPartitionedFIRDestroy(fixed) }
        guard let irregular = AMRPartitionedFIRCreate(UInt32(tapCount), UInt32(partitionSize)) else {
            return nil
        }
        defer { AMRPartitionedFIRDestroy(irregular) }

        let coefficients = FIRPerformanceBenchmark.lowPassCoefficients(tapCount: tapCount)
        let configured = coefficients.withUnsafeBufferPointer { buffer in
            AMRPartitionedFIRConfigure(fixed, buffer.baseAddress!, UInt32(buffer.count))
                && AMRPartitionedFIRConfigure(irregular, buffer.baseAddress!, UInt32(buffer.count))
        }
        guard configured,
              AMRPartitionedFIRBeginProcessing(fixed),
              AMRPartitionedFIRBeginProcessing(irregular) else { return nil }
        defer {
            AMRPartitionedFIREndProcessing(fixed)
            AMRPartitionedFIREndProcessing(irregular)
        }

        let frameCount = max(1, Int((sampleRate * simulatedDurationSeconds).rounded()))
        let input = deterministicNoise(frameCount: frameCount)
        var fixedOutput = Array(repeating: Float.zero, count: frameCount)
        var irregularOutput = Array(repeating: Float.zero, count: frameCount)
        let irregularPattern = [17, 64, 1, 255, 33, 128, 7, 211]
        process(input: input, output: &fixedOutput, convolver: fixed, pattern: [256])
        process(input: input, output: &irregularOutput, convolver: irregular, pattern: irregularPattern)

        var residualEnergy = 0.0
        var outputEnergy = 0.0
        var maximumResidual = 0.0
        var discontinuities = 0
        var nonFinite = 0
        for index in fixedOutput.indices {
            let a = Double(fixedOutput[index])
            let b = Double(irregularOutput[index])
            if !a.isFinite || !b.isFinite { nonFinite += 1 }
            let difference = abs(a - b)
            residualEnergy += difference * difference
            outputEnergy += a * a
            maximumResidual = max(maximumResidual, difference)
            if difference > 1e-6 { discontinuities += 1 }
        }
        return .init(
            sampleRate: sampleRate,
            simulatedDurationSeconds: Double(frameCount) / sampleRate,
            tapCount: tapCount,
            partitionSize: partitionSize,
            fixedCallbackFrames: 256,
            irregularCallbackPattern: irregularPattern,
            residualRMS: sqrt(residualEnergy / Double(frameCount)),
            maximumResidual: maximumResidual,
            discontinuityCount: discontinuities,
            nonFiniteSampleCount: nonFinite,
            fixedBlockCount: AMRPartitionedFIRGetProcessedBlockCount(fixed),
            irregularBlockCount: AMRPartitionedFIRGetProcessedBlockCount(irregular),
            outputRMS: sqrt(outputEnergy / Double(frameCount))
        )
    }

    private static func process(
        input: [Float],
        output: inout [Float],
        convolver: OpaquePointer,
        pattern: [Int]
    ) {
        input.withUnsafeBufferPointer { inputBuffer in
            output.withUnsafeMutableBufferPointer { outputBuffer in
                var offset = 0
                var patternIndex = 0
                while offset < input.count {
                    let frames = min(pattern[patternIndex % pattern.count], input.count - offset)
                    AMRPartitionedFIRProcess(
                        convolver,
                        inputBuffer.baseAddress! + offset,
                        outputBuffer.baseAddress! + offset,
                        UInt32(frames)
                    )
                    offset += frames
                    patternIndex += 1
                }
            }
        }
    }

    private static func deterministicNoise(frameCount: Int) -> [Float] {
        var state: UInt32 = 0x1234_5678
        return (0..<frameCount).map { _ in
            state = 1_664_525 &* state &+ 1_013_904_223
            return (Float(state) / Float(UInt32.max) * 2 - 1) * 0.25
        }
    }
}
