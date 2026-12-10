import AudioMatrixDSP
import Foundation

public enum MatrixMixMicrobenchmarkBackend: String, CaseIterable, Identifiable, Sendable {
    case scalarDense
    case scalarSparse
    case vdspDense
    case blasDense

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .scalarDense: return "C Dense"
        case .scalarSparse: return "C Sparse"
        case .vdspDense: return "vDSP_mmul"
        case .blasDense: return "BLAS sgemm"
        }
    }

    fileprivate var cValue: AMRMatrixMixBenchmarkBackend {
        switch self {
        case .scalarDense: return AMRMatrixMixBenchmarkBackendScalarDense
        case .scalarSparse: return AMRMatrixMixBenchmarkBackendScalarSparse
        case .vdspDense: return AMRMatrixMixBenchmarkBackendVDSPDense
        case .blasDense: return AMRMatrixMixBenchmarkBackendBLASDense
        }
    }
}

public struct MatrixMixMicrobenchmarkTiming: Equatable, Sendable {
    public var backend: MatrixMixMicrobenchmarkBackend
    public var averageMicroseconds: Double
    public var p50Microseconds: Double
    public var p95Microseconds: Double
    public var p99Microseconds: Double
    public var maximumMicroseconds: Double
    public var p99DeadlineUtilizationPercent: Double
}

public struct MatrixMixMicrobenchmarkScenario: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var activeCrosspointCount: Int
    public var totalCrosspointCount: Int
    public var timings: [MatrixMixMicrobenchmarkTiming]
    public var sparseResidualRMS: Double
    public var sparseMaximumResidual: Double
    public var vdspResidualRMS: Double
    public var vdspMaximumResidual: Double
    public var blasResidualRMS: Double
    public var blasMaximumResidual: Double

    public var densityPercent: Double {
        totalCrosspointCount > 0
            ? Double(activeCrosspointCount) / Double(totalCrosspointCount) * 100 : 0
    }

    public var numericalTolerancePassed: Bool {
        sparseResidualRMS < 1e-6 && sparseMaximumResidual < 1e-5
            && vdspResidualRMS < 1e-6 && vdspMaximumResidual < 1e-5
            && blasResidualRMS < 1e-6 && blasMaximumResidual < 1e-5
    }

    public var fastestP99Backend: MatrixMixMicrobenchmarkBackend? {
        guard numericalTolerancePassed else { return nil }
        return timings.min(by: { $0.p99Microseconds < $1.p99Microseconds })?.backend
    }
}

public struct MatrixMixMicrobenchmarkReport: Equatable, Sendable {
    public var sampleRate: Double
    public var callbackFrames: Int
    public var inputChannelCount: Int
    public var outputChannelCount: Int
    public var callbackCountPerScenario: Int
    public var scenarios: [MatrixMixMicrobenchmarkScenario]

    public var recommendation: String {
        guard let actual = scenarios.first(where: { $0.id == "actual" }) else {
            return L("沒有目前 Matrix 的可用量測。", "No measurement available for the current Matrix.")
        }
        guard actual.numericalTolerancePassed, let backend = actual.fastestP99Backend else {
            return L("數值 null test 未通過；不可採用候選 backend。", "Numerical null test failed; candidate backend must not be adopted.")
        }
        let density = String(format: "%.1f", actual.densityPercent)
        return L(
            "目前 routing（\(density)%）microkernel P99 最快：\(backend.title)。仍需整合完整 gain-ramp/delay/meter 後跑 IOProc A/B，才可改 production backend。",
            "Fastest microkernel P99 for current routing (\(density)%): \(backend.title). Full gain-ramp/delay/meter integration and IOProc A/B testing are still required before changing the production backend."
        )
    }
}

public enum MatrixMixMicrobenchmark {
    public static func run(
        sampleRate: Double,
        callbackFrames: Int,
        inputChannelCount: Int,
        outputChannelCount: Int,
        actualGains: [Float],
        simulatedDurationSeconds: Double = 0.25
    ) -> MatrixMixMicrobenchmarkReport? {
        let total = inputChannelCount * outputChannelCount
        guard sampleRate >= 8_000,
              callbackFrames > 0,
              inputChannelCount > 0,
              outputChannelCount > 0,
              actualGains.count == total,
              simulatedDurationSeconds > 0 else { return nil }
        let callbackCount = max(
            256,
            Int(ceil(sampleRate * simulatedDurationSeconds / Double(callbackFrames)))
        )
        let specifications: [(String, String, [Float])] = [
            ("actual", L("目前 Routing", "Current Routing"), actualGains),
            ("sparse-5", "5% Sparse", syntheticGains(
                inputCount: inputChannelCount, outputCount: outputChannelCount, density: 0.05)),
            ("mid-25", "25% Mixed", syntheticGains(
                inputCount: inputChannelCount, outputCount: outputChannelCount, density: 0.25)),
            ("dense-100", "100% Dense", syntheticGains(
                inputCount: inputChannelCount, outputCount: outputChannelCount, density: 1.0))
        ]
        let input = deterministicInput(
            channelCount: inputChannelCount,
            frameCount: callbackFrames
        )
        var scenarios: [MatrixMixMicrobenchmarkScenario] = []
        for (id, title, gains) in specifications {
            guard let scenario = runScenario(
                id: id,
                title: title,
                gains: gains,
                input: input,
                sampleRate: sampleRate,
                callbackFrames: callbackFrames,
                inputChannelCount: inputChannelCount,
                outputChannelCount: outputChannelCount,
                callbackCount: callbackCount
            ) else { return nil }
            scenarios.append(scenario)
        }
        return .init(
            sampleRate: sampleRate,
            callbackFrames: callbackFrames,
            inputChannelCount: inputChannelCount,
            outputChannelCount: outputChannelCount,
            callbackCountPerScenario: callbackCount,
            scenarios: scenarios
        )
    }

    private static func runScenario(
        id: String,
        title: String,
        gains: [Float],
        input: [Float],
        sampleRate: Double,
        callbackFrames: Int,
        inputChannelCount: Int,
        outputChannelCount: Int,
        callbackCount: Int
    ) -> MatrixMixMicrobenchmarkScenario? {
        let context = gains.withUnsafeBufferPointer {
            AMRMatrixMixBenchmarkCreate(
                UInt32(inputChannelCount),
                UInt32(outputChannelCount),
                UInt32(callbackFrames),
                $0.baseAddress!,
                $0.count
            )
        }
        guard let context else { return nil }
        defer { AMRMatrixMixBenchmarkDestroy(context) }
        let outputCount = outputChannelCount * callbackFrames
        var outputs = Dictionary(
            uniqueKeysWithValues: MatrixMixMicrobenchmarkBackend.allCases.map {
                ($0, Array(repeating: Float.zero, count: outputCount))
            }
        )
        for _ in 0..<16 {
            for backend in MatrixMixMicrobenchmarkBackend.allCases {
                guard process(context, backend: backend, input: input, output: &outputs[backend]!)
                else { return nil }
            }
        }
        var durations = Dictionary(
            uniqueKeysWithValues: MatrixMixMicrobenchmarkBackend.allCases.map {
                ($0, [UInt64]())
            }
        )
        for callback in 0..<callbackCount {
            let backends = Array(MatrixMixMicrobenchmarkBackend.allCases)
            let startIndex = callback % backends.count
            for offset in 0..<backends.count {
                let backend = backends[(startIndex + offset) % backends.count]
                let elapsed = measure {
                    _ = process(
                        context,
                        backend: backend,
                        input: input,
                        output: &outputs[backend]!
                    )
                }
                durations[backend, default: []].append(elapsed)
            }
        }
        let reference = outputs[.scalarDense]!
        let sparseResidual = residual(reference, outputs[.scalarSparse]!)
        let vdspResidual = residual(reference, outputs[.vdspDense]!)
        let blasResidual = residual(reference, outputs[.blasDense]!)
        let deadlineNanoseconds = Double(callbackFrames) / sampleRate * 1_000_000_000
        let timings = MatrixMixMicrobenchmarkBackend.allCases.map {
            timing($0, durations[$0]!, deadlineNanoseconds: deadlineNanoseconds)
        }
        return .init(
            id: id,
            title: title,
            activeCrosspointCount: Int(AMRMatrixMixBenchmarkGetActiveCrosspointCount(context)),
            totalCrosspointCount: inputChannelCount * outputChannelCount,
            timings: timings,
            sparseResidualRMS: sparseResidual.rms,
            sparseMaximumResidual: sparseResidual.maximum,
            vdspResidualRMS: vdspResidual.rms,
            vdspMaximumResidual: vdspResidual.maximum,
            blasResidualRMS: blasResidual.rms,
            blasMaximumResidual: blasResidual.maximum
        )
    }

    private static func process(
        _ context: OpaquePointer,
        backend: MatrixMixMicrobenchmarkBackend,
        input: [Float],
        output: inout [Float]
    ) -> Bool {
        input.withUnsafeBufferPointer { inputBuffer in
            output.withUnsafeMutableBufferPointer { outputBuffer in
                AMRMatrixMixBenchmarkProcess(
                    context,
                    backend.cValue,
                    inputBuffer.baseAddress!,
                    outputBuffer.baseAddress!
                )
            }
        }
    }

    private static func timing(
        _ backend: MatrixMixMicrobenchmarkBackend,
        _ values: [UInt64],
        deadlineNanoseconds: Double
    ) -> MatrixMixMicrobenchmarkTiming {
        let sorted = values.sorted()
        let average = Double(values.reduce(0, +)) / Double(max(1, values.count))
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        let p99 = percentile(sorted, 0.99)
        return .init(
            backend: backend,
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

    private static func residual(_ reference: [Float], _ candidate: [Float])
        -> (rms: Double, maximum: Double) {
        var energy = 0.0
        var maximum = 0.0
        for index in reference.indices {
            let difference = abs(Double(reference[index] - candidate[index]))
            energy += difference * difference
            maximum = max(maximum, difference)
        }
        return (sqrt(energy / Double(max(1, reference.count))), maximum)
    }

    private static func measure(_ operation: () -> Void) -> UInt64 {
        let start = DispatchTime.now().uptimeNanoseconds
        operation()
        return DispatchTime.now().uptimeNanoseconds - start
    }

    private static func deterministicInput(channelCount: Int, frameCount: Int) -> [Float] {
        let count = channelCount * frameCount
        var result = Array(repeating: Float.zero, count: count)
        for index in 0..<count {
            let position = Double(index)
            let sine = sin(position * 0.017) * 0.19
            let cosine = cos(position * 0.071) * 0.07
            result[index] = Float(sine + cosine)
        }
        return result
    }

    private static func syntheticGains(
        inputCount: Int,
        outputCount: Int,
        density: Double
    ) -> [Float] {
        var gains = Array(repeating: Float.zero, count: inputCount * outputCount)
        let threshold = UInt64(max(0, min(10_000, Int(density * 10_000))))
        for output in 0..<outputCount {
            for input in 0..<inputCount {
                let index = output * inputCount + input
                let hash = UInt64(index &* 1_103_515_245 &+ 12_345) % 10_000
                if hash < threshold || (density > 0 && input == output % inputCount) {
                    gains[index] = Float(((index * 37) % 23) + 1) / 32
                }
            }
        }
        return gains
    }
}
