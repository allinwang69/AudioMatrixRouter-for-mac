import AudioMatrixDSP
import Foundation

public struct FIRLaboratoryReport: Equatable, Sendable {
    public var deltaResidualRMS: Double
    public var knownDelaySamples: Int
    public var detectedDelaySamples: Int?
    public var impulseOutput: [Float]
    public var callbackFramePattern: [Int]
    public var partitionedResidualRMS: Double
    public var partitionedLatencySamples: Int
    public var partitionedBlockCount: UInt64

    public var deltaPassed: Bool { deltaResidualRMS < 1e-7 }
    public var delayPassed: Bool { detectedDelaySamples == knownDelaySamples }
    public var partitionedPassed: Bool { partitionedResidualRMS < 1e-5 }
    public var allPassed: Bool { deltaPassed && delayPassed && partitionedPassed }
}

/// Offline/control-thread fixture for the scalar numerical oracle. This is not
/// the future partitioned realtime convolver and is never connected to playback.
public enum FIRLaboratory {
    public static func run(knownDelaySamples: Int = 8) -> FIRLaboratoryReport? {
        let delay = min(48, max(1, knownDelaySamples))
        guard let convolver = AMRFIRReferenceCreate(64) else { return nil }
        defer { AMRFIRReferenceDestroy(convolver) }

        let pattern = [1, 7, 3, 11, 2, 5, 3]
        let input = (0..<32).map { index in Float(sin(Double(index) * 0.37)) * 0.5 }
        var deltaOutput = Array(repeating: Float.zero, count: input.count)
        let delta: [Float] = [1]
        guard delta.withUnsafeBufferPointer({ AMRFIRReferenceConfigure(convolver, $0.baseAddress!, 1) }) else {
            return nil
        }
        process(input: input, output: &deltaOutput, convolver: convolver, pattern: pattern)
        let residual = zip(input, deltaOutput).reduce(0.0) { result, pair in
            let difference = Double(pair.0 - pair.1)
            return result + difference * difference
        }
        let rms = sqrt(residual / Double(input.count))

        var coefficients = Array(repeating: Float.zero, count: delay + 1)
        coefficients[delay] = 1
        guard coefficients.withUnsafeBufferPointer({
            AMRFIRReferenceConfigure(convolver, $0.baseAddress!, UInt32($0.count))
        }) else { return nil }
        var impulse = Array(repeating: Float.zero, count: 64)
        impulse[0] = 1
        var impulseOutput = Array(repeating: Float.zero, count: impulse.count)
        process(input: impulse, output: &impulseOutput, convolver: convolver, pattern: pattern)
        let detected = impulseOutput.indices.max { abs(impulseOutput[$0]) < abs(impulseOutput[$1]) }

        let partitionSize = 16
        guard let partitioned = AMRPartitionedFIRCreate(128, UInt32(partitionSize)) else { return nil }
        defer { AMRPartitionedFIRDestroy(partitioned) }
        var comparisonFilter = Array(repeating: Float.zero, count: 37)
        comparisonFilter[0] = 0.5
        comparisonFilter[3] = -0.25
        comparisonFilter[16] = 0.125
        comparisonFilter[36] = 0.0625
        guard comparisonFilter.withUnsafeBufferPointer({ buffer in
            AMRFIRReferenceConfigure(convolver, buffer.baseAddress!, UInt32(buffer.count))
                && AMRPartitionedFIRConfigure(partitioned, buffer.baseAddress!, UInt32(buffer.count))
        }) else { return nil }
        var comparisonInput = Array(repeating: Float.zero, count: 192)
        for index in 0..<128 {
            comparisonInput[index] = Float(sin(Double(index) * 0.173)) * 0.4
        }
        comparisonInput[0] += 1
        var referenceOutput = Array(repeating: Float.zero, count: comparisonInput.count)
        var partitionedOutput = Array(repeating: Float.zero, count: comparisonInput.count)
        process(input: comparisonInput, output: &referenceOutput, convolver: convolver, pattern: pattern)
        processPartitioned(
            input: comparisonInput,
            output: &partitionedOutput,
            convolver: partitioned,
            pattern: pattern
        )
        var partitionedResidual = 0.0
        for index in comparisonInput.indices {
            let expected = index < partitionSize ? 0 : referenceOutput[index - partitionSize]
            let difference = Double(partitionedOutput[index] - expected)
            partitionedResidual += difference * difference
        }
        let partitionedRMS = sqrt(partitionedResidual / Double(comparisonInput.count))

        return .init(
            deltaResidualRMS: rms,
            knownDelaySamples: delay,
            detectedDelaySamples: detected,
            impulseOutput: impulseOutput,
            callbackFramePattern: pattern,
            partitionedResidualRMS: partitionedRMS,
            partitionedLatencySamples: Int(AMRPartitionedFIRGetLatency(partitioned)),
            partitionedBlockCount: AMRPartitionedFIRGetProcessedBlockCount(partitioned)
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
                    AMRFIRReferenceProcess(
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

    private static func processPartitioned(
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
}
