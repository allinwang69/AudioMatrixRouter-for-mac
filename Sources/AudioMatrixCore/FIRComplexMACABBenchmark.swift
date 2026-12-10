import AudioMatrixDSP
import Foundation

public struct FIRComplexMACABTiming: Equatable, Sendable {
    public var averageMicroseconds: Double
    public var p50Microseconds: Double
    public var p95Microseconds: Double
    public var p99Microseconds: Double
    public var maximumMicroseconds: Double
    public var p99DeadlineUtilizationPercent: Double
}

public struct FIRComplexMACABReport: Equatable, Sendable {
    public var sampleRate: Double
    public var callbackFrames: Int
    public var tapCount: Int
    public var partitionSize: Int
    public var callbackCount: Int
    public var scalar: FIRComplexMACABTiming
    public var vdsp: FIRComplexMACABTiming
    public var residualRMS: Double
    public var maximumResidual: Double

    public var numericalTolerancePassed: Bool {
        residualRMS < 1e-6 && maximumResidual < 1e-5
    }
    public var averageSpeedup: Double {
        vdsp.averageMicroseconds > 0 ? scalar.averageMicroseconds / vdsp.averageMicroseconds : 0
    }
    public var p99Speedup: Double {
        vdsp.p99Microseconds > 0 ? scalar.p99Microseconds / vdsp.p99Microseconds : 0
    }
    public var decision: String {
        guard numericalTolerancePassed else {
            return L("REJECT：vDSP 與 scalar 數值殘差超出容許範圍。", "REJECT: numerical residual between vDSP and scalar exceeds tolerance.")
        }
        if averageSpeedup >= 1.10 && p99Speedup >= 1.05 {
            return L("CANDIDATE：vDSP 同時改善平均與 P99；仍須真實 IOProc 驗證後才能改預設。", "CANDIDATE: vDSP improves both average and P99; real IOProc verification is still required before changing the default.")
        }
        if averageSpeedup < 0.95 || p99Speedup < 0.95 {
            return L("KEEP SCALAR：這組設定下 vDSP 沒有成本優勢。", "KEEP SCALAR: vDSP shows no cost advantage under this configuration.")
        }
        return L("INCONCLUSIVE：差距小於採用門檻，先保留 scalar。", "INCONCLUSIVE: difference is below the adoption threshold; keep scalar for now.")
    }
}

/// Interleaves scalar-first and vDSP-first callbacks to reduce cache/thermal
/// ordering bias. Both engines receive the exact same continuous sample stream.
public enum FIRComplexMACABBenchmark {
    public static func run(
        sampleRate: Double,
        callbackFrames: Int,
        simulatedDurationSeconds: Double = 2,
        tapCount: Int = 32_768,
        partitionSize: Int = 256
    ) -> FIRComplexMACABReport? {
        guard sampleRate >= 8_000,
              callbackFrames > 0,
              simulatedDurationSeconds > 0,
              tapCount > 0,
              partitionSize > 0,
              let scalar = AMRPartitionedFIRCreate(UInt32(tapCount), UInt32(partitionSize)),
              let vdsp = AMRPartitionedFIRCreate(UInt32(tapCount), UInt32(partitionSize)) else {
            return nil
        }
        defer {
            AMRPartitionedFIRDestroy(scalar)
            AMRPartitionedFIRDestroy(vdsp)
        }
        let coefficients = FIRPerformanceBenchmark.lowPassCoefficients(tapCount: tapCount)
        let configured = coefficients.withUnsafeBufferPointer {
            AMRPartitionedFIRConfigure(scalar, $0.baseAddress!, UInt32($0.count))
                && AMRPartitionedFIRConfigure(vdsp, $0.baseAddress!, UInt32($0.count))
        }
        guard configured,
              AMRPartitionedFIRSetComplexMACBackend(scalar, AMRFIRComplexMACBackendScalar),
              AMRPartitionedFIRSetComplexMACBackend(vdsp, AMRFIRComplexMACBackendVDSP) else {
            return nil
        }

        let callbackCount = max(
            32,
            Int(ceil(sampleRate * simulatedDurationSeconds / Double(callbackFrames)))
        )
        let frameCount = callbackCount * callbackFrames
        let input = deterministicInput(frameCount: frameCount)
        var scalarOutput = Array(repeating: Float.zero, count: frameCount)
        var vdspOutput = Array(repeating: Float.zero, count: frameCount)

        guard AMRPartitionedFIRBeginProcessing(scalar),
              AMRPartitionedFIRBeginProcessing(vdsp) else { return nil }
        let warmFrames = min(frameCount, callbackFrames * 16)
        input.withUnsafeBufferPointer { inputBuffer in
            scalarOutput.withUnsafeMutableBufferPointer { scalarBuffer in
                vdspOutput.withUnsafeMutableBufferPointer { vdspBuffer in
                    AMRPartitionedFIRProcess(
                        scalar, inputBuffer.baseAddress!, scalarBuffer.baseAddress!, UInt32(warmFrames))
                    AMRPartitionedFIRProcess(
                        vdsp, inputBuffer.baseAddress!, vdspBuffer.baseAddress!, UInt32(warmFrames))
                }
            }
        }
        AMRPartitionedFIREndProcessing(scalar)
        AMRPartitionedFIREndProcessing(vdsp)
        AMRPartitionedFIRReset(scalar)
        AMRPartitionedFIRReset(vdsp)
        scalarOutput = Array(repeating: 0, count: frameCount)
        vdspOutput = Array(repeating: 0, count: frameCount)
        guard AMRPartitionedFIRBeginProcessing(scalar),
              AMRPartitionedFIRBeginProcessing(vdsp) else { return nil }

        var scalarDurations = [UInt64]()
        var vdspDurations = [UInt64]()
        scalarDurations.reserveCapacity(callbackCount)
        vdspDurations.reserveCapacity(callbackCount)
        input.withUnsafeBufferPointer { inputBuffer in
            scalarOutput.withUnsafeMutableBufferPointer { scalarBuffer in
                vdspOutput.withUnsafeMutableBufferPointer { vdspBuffer in
                    for callback in 0..<callbackCount {
                        let offset = callback * callbackFrames
                        let inputPointer = inputBuffer.baseAddress! + offset
                        let scalarPointer = scalarBuffer.baseAddress! + offset
                        let vdspPointer = vdspBuffer.baseAddress! + offset
                        if callback.isMultiple(of: 2) {
                            scalarDurations.append(measure {
                                AMRPartitionedFIRProcess(
                                    scalar, inputPointer, scalarPointer, UInt32(callbackFrames))
                            })
                            vdspDurations.append(measure {
                                AMRPartitionedFIRProcess(
                                    vdsp, inputPointer, vdspPointer, UInt32(callbackFrames))
                            })
                        } else {
                            vdspDurations.append(measure {
                                AMRPartitionedFIRProcess(
                                    vdsp, inputPointer, vdspPointer, UInt32(callbackFrames))
                            })
                            scalarDurations.append(measure {
                                AMRPartitionedFIRProcess(
                                    scalar, inputPointer, scalarPointer, UInt32(callbackFrames))
                            })
                        }
                    }
                }
            }
        }
        AMRPartitionedFIREndProcessing(scalar)
        AMRPartitionedFIREndProcessing(vdsp)

        var residualEnergy = 0.0
        var maximumResidual = 0.0
        for index in 0..<frameCount {
            let residual = abs(Double(scalarOutput[index] - vdspOutput[index]))
            residualEnergy += residual * residual
            maximumResidual = max(maximumResidual, residual)
        }
        let deadlineNanoseconds = Double(callbackFrames) / sampleRate * 1_000_000_000
        return .init(
            sampleRate: sampleRate,
            callbackFrames: callbackFrames,
            tapCount: tapCount,
            partitionSize: partitionSize,
            callbackCount: callbackCount,
            scalar: timing(scalarDurations, deadlineNanoseconds: deadlineNanoseconds),
            vdsp: timing(vdspDurations, deadlineNanoseconds: deadlineNanoseconds),
            residualRMS: sqrt(residualEnergy / Double(frameCount)),
            maximumResidual: maximumResidual
        )
    }

    private static func measure(_ operation: () -> Void) -> UInt64 {
        let start = DispatchTime.now().uptimeNanoseconds
        operation()
        return DispatchTime.now().uptimeNanoseconds - start
    }

    private static func timing(
        _ durations: [UInt64],
        deadlineNanoseconds: Double
    ) -> FIRComplexMACABTiming {
        let sorted = durations.sorted()
        let average = Double(durations.reduce(UInt64.zero, +)) / Double(max(1, durations.count))
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        let p99 = percentile(sorted, 0.99)
        return .init(
            averageMicroseconds: average / 1_000,
            p50Microseconds: p50 / 1_000,
            p95Microseconds: p95 / 1_000,
            p99Microseconds: p99 / 1_000,
            maximumMicroseconds: Double(sorted.last ?? 0) / 1_000,
            p99DeadlineUtilizationPercent: p99 / deadlineNanoseconds * 100
        )
    }

    private static func percentile(_ sorted: [UInt64], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let index = min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * fraction)) - 1))
        return Double(sorted[index])
    }

    private static func deterministicInput(frameCount: Int) -> [Float] {
        (0..<frameCount).map { index in
            let position = Double(index)
            return Float(sin(position * 0.017) * 0.21 + cos(position * 0.071) * 0.09)
        }
    }
}
