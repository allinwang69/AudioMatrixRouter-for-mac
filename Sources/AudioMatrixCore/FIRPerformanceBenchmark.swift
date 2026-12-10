import AudioMatrixDSP
import Foundation

public struct FIRBenchmarkScenario: Equatable, Sendable {
    public var sampleRate: Double
    public var callbackFrames: Int

    public init(sampleRate: Double, callbackFrames: Int) {
        self.sampleRate = sampleRate
        self.callbackFrames = callbackFrames
    }
}

public struct FIRBenchmarkResult: Identifiable, Equatable, Sendable {
    public var sampleRate: Double
    public var callbackFrames: Int
    public var simulatedDurationSeconds: Double
    public var processingSeconds: Double
    public var averageDeadlineUtilizationPercent: Double
    public var peakDeadlineUtilizationPercent: Double
    public var simulatedDeadlineMissCount: Int
    public var callbackCount: Int
    public var processedPartitionCount: UInt64

    public var id: String { "\(Int(sampleRate))-\(callbackFrames)" }
    public var realtimeFactor: Double {
        processingSeconds > 0 ? simulatedDurationSeconds / processingSeconds : .infinity
    }
    public var metEverySimulatedDeadline: Bool { simulatedDeadlineMissCount == 0 }
}

public struct FIRPerformanceBenchmarkReport: Equatable, Sendable {
    public var tapCount: Int
    public var partitionSize: Int
    public var latencySamples: Int
    public var filterLoadWhileRunningWasRejected: Bool
    public var results: [FIRBenchmarkResult]

    public var controlContractPassed: Bool { filterLoadWhileRunningWasRejected }
    public var metEverySimulatedDeadline: Bool {
        !results.isEmpty && results.allSatisfy(\.metEverySimulatedDeadline)
    }
}

/// An offline stress harness for the realtime process function. It runs on the
/// caller's thread and deliberately stays disconnected from every Core Audio IOProc.
/// A "deadline miss" here is simulated from wall time, not a device underrun.
public enum FIRPerformanceBenchmark {
    public static let standardScenarios: [FIRBenchmarkScenario] = [
        .init(sampleRate: 48_000, callbackFrames: 64),
        .init(sampleRate: 48_000, callbackFrames: 256),
        .init(sampleRate: 96_000, callbackFrames: 64),
        .init(sampleRate: 96_000, callbackFrames: 256)
    ]

    public static func run(
        simulatedDurationSeconds: Double = 5,
        tapCount: Int = 32_768,
        partitionSize: Int = 256,
        scenarios: [FIRBenchmarkScenario] = standardScenarios
    ) -> FIRPerformanceBenchmarkReport? {
        guard simulatedDurationSeconds > 0,
              tapCount > 0,
              partitionSize > 0,
              tapCount <= Int(UInt32.max),
              partitionSize <= Int(UInt32.max),
              !scenarios.isEmpty else { return nil }

        let coefficients = lowPassCoefficients(tapCount: tapCount)
        var results: [FIRBenchmarkResult] = []
        var loadGuardPassed = true
        var latencySamples: Int?

        for scenario in scenarios {
            guard scenario.sampleRate > 0,
                  scenario.callbackFrames > 0,
                  let convolver = AMRPartitionedFIRCreate(UInt32(tapCount), UInt32(partitionSize)) else {
                return nil
            }
            defer { AMRPartitionedFIRDestroy(convolver) }

            let configured = coefficients.withUnsafeBufferPointer { buffer in
                AMRPartitionedFIRConfigure(convolver, buffer.baseAddress!, UInt32(buffer.count))
            }
            guard configured else { return nil }
            latencySamples = Int(AMRPartitionedFIRGetLatency(convolver))

            // Warm Accelerate setup/cache outside the measured run.
            let input = deterministicInput(frameCount: scenario.callbackFrames)
            var output = Array(repeating: Float.zero, count: scenario.callbackFrames)
            guard AMRPartitionedFIRBeginProcessing(convolver) else { return nil }
            input.withUnsafeBufferPointer { inputBuffer in
                output.withUnsafeMutableBufferPointer { outputBuffer in
                    for _ in 0..<8 {
                        AMRPartitionedFIRProcess(
                            convolver,
                            inputBuffer.baseAddress!,
                            outputBuffer.baseAddress!,
                            UInt32(scenario.callbackFrames)
                        )
                    }
                }
            }
            AMRPartitionedFIREndProcessing(convolver)
            AMRPartitionedFIRReset(convolver)

            guard AMRPartitionedFIRBeginProcessing(convolver) else { return nil }
            let rejectedWhileRunning = coefficients.withUnsafeBufferPointer { buffer in
                !AMRPartitionedFIRConfigure(convolver, buffer.baseAddress!, UInt32(buffer.count))
            }
            loadGuardPassed = loadGuardPassed && rejectedWhileRunning

            let totalFrames = max(1, Int((scenario.sampleRate * simulatedDurationSeconds).rounded()))
            var processedFrames = 0
            var callbackCount = 0
            var totalProcessingNanoseconds: UInt64 = 0
            var peakUtilization = 0.0
            var deadlineMisses = 0

            input.withUnsafeBufferPointer { inputBuffer in
                output.withUnsafeMutableBufferPointer { outputBuffer in
                    while processedFrames < totalFrames {
                        let frames = min(scenario.callbackFrames, totalFrames - processedFrames)
                        let start = DispatchTime.now().uptimeNanoseconds
                        AMRPartitionedFIRProcess(
                            convolver,
                            inputBuffer.baseAddress!,
                            outputBuffer.baseAddress!,
                            UInt32(frames)
                        )
                        let elapsed = DispatchTime.now().uptimeNanoseconds - start
                        let deadline = Double(frames) / scenario.sampleRate * 1_000_000_000
                        let utilization = Double(elapsed) / deadline * 100
                        totalProcessingNanoseconds += elapsed
                        peakUtilization = max(peakUtilization, utilization)
                        if Double(elapsed) > deadline { deadlineMisses += 1 }
                        processedFrames += frames
                        callbackCount += 1
                    }
                }
            }
            AMRPartitionedFIREndProcessing(convolver)

            let audioSeconds = Double(totalFrames) / scenario.sampleRate
            let processingSeconds = Double(totalProcessingNanoseconds) / 1_000_000_000
            results.append(.init(
                sampleRate: scenario.sampleRate,
                callbackFrames: scenario.callbackFrames,
                simulatedDurationSeconds: audioSeconds,
                processingSeconds: processingSeconds,
                averageDeadlineUtilizationPercent: processingSeconds / audioSeconds * 100,
                peakDeadlineUtilizationPercent: peakUtilization,
                simulatedDeadlineMissCount: deadlineMisses,
                callbackCount: callbackCount,
                processedPartitionCount: AMRPartitionedFIRGetProcessedBlockCount(convolver)
            ))
        }

        guard let latencySamples else { return nil }
        return .init(
            tapCount: tapCount,
            partitionSize: partitionSize,
            latencySamples: latencySamples,
            filterLoadWhileRunningWasRejected: loadGuardPassed,
            results: results
        )
    }

    private static func deterministicInput(frameCount: Int) -> [Float] {
        (0..<frameCount).map { index in
            let position = Double(index)
            let low = sin(position * 0.071) * 0.31
            let high = sin(position * 0.193) * 0.13
            return Float(low + high)
        }
    }

    static func lowPassCoefficients(tapCount: Int) -> [Float] {
        let center = Double(tapCount - 1) / 2
        let normalizedCutoff = 0.08
        var coefficients = Array(repeating: Float.zero, count: tapCount)
        for index in coefficients.indices {
            let distance = Double(index) - center
            let sinc = abs(distance) < 1e-12
                ? 2 * normalizedCutoff
                : sin(2 * .pi * normalizedCutoff * distance) / (.pi * distance)
            let window = tapCount == 1
                ? 1
                : 0.54 - 0.46 * cos(2 * .pi * Double(index) / Double(tapCount - 1))
            coefficients[index] = Float(sinc * window)
        }
        let sum = coefficients.reduce(0) { $0 + Double($1) }
        guard abs(sum) > 1e-12 else { return coefficients }
        for index in coefficients.indices { coefficients[index] /= Float(sum) }
        return coefficients
    }
}
