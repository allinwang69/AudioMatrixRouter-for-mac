import AudioMatrixDSP
import Foundation

public struct LoudnessDSPBenchmarkResult: Identifiable, Sendable {
    public let id: String
    public let backend: LoudnessRuntimeBackend
    public let callbackCount: Int
    public let averageMicroseconds: Double
    public let p50Microseconds: Double
    public let p95Microseconds: Double
    public let p99Microseconds: Double
    public let maximumMicroseconds: Double
    public let p99DeadlineUtilizationPercent: Double
    public let maximumDeadlineUtilizationPercent: Double
    public let simulatedDeadlineMissCount: Int
    public let outputPeak: Double
    public let nonFiniteSampleCount: UInt64

    public var status: String {
        simulatedDeadlineMissCount == 0 ? "PASS" : L("超過模擬 callback deadline", "Exceeded simulated callback deadline")
    }

    public init(
        backend: LoudnessRuntimeBackend,
        callbackCount: Int,
        averageMicroseconds: Double,
        p50Microseconds: Double,
        p95Microseconds: Double,
        p99Microseconds: Double,
        maximumMicroseconds: Double,
        p99DeadlineUtilizationPercent: Double,
        maximumDeadlineUtilizationPercent: Double,
        simulatedDeadlineMissCount: Int,
        outputPeak: Double,
        nonFiniteSampleCount: UInt64
    ) {
        self.id = backend.rawValue
        self.backend = backend
        self.callbackCount = callbackCount
        self.averageMicroseconds = averageMicroseconds
        self.p50Microseconds = p50Microseconds
        self.p95Microseconds = p95Microseconds
        self.p99Microseconds = p99Microseconds
        self.maximumMicroseconds = maximumMicroseconds
        self.p99DeadlineUtilizationPercent = p99DeadlineUtilizationPercent
        self.maximumDeadlineUtilizationPercent = maximumDeadlineUtilizationPercent
        self.simulatedDeadlineMissCount = simulatedDeadlineMissCount
        self.outputPeak = outputPeak
        self.nonFiniteSampleCount = nonFiniteSampleCount
    }
}

public struct LoudnessDSPBenchmarkReport: Sendable {
    public let sampleRate: Double
    public let bufferFrames: Int
    public let filterTapCount: Int
    public let resultByBackend: [LoudnessDSPBenchmarkResult]
    public let recommendation: LoudnessRuntimeBackend?

    public init(
        sampleRate: Double,
        bufferFrames: Int,
        filterTapCount: Int,
        resultByBackend: [LoudnessDSPBenchmarkResult],
        recommendation: LoudnessRuntimeBackend?
    ) {
        self.sampleRate = sampleRate
        self.bufferFrames = bufferFrames
        self.filterTapCount = filterTapCount
        self.resultByBackend = resultByBackend
        self.recommendation = recommendation
    }
}

public enum LoudnessDSPBenchmark {
    public static func run(
        configuration: LoudnessRuntimeConfiguration,
        outputRoles: [CalibrationChannelRole],
        sampleRate: Double,
        bufferFrames: Int = 256,
        measuredCallbacks: Int = 1_000
    ) -> LoudnessDSPBenchmarkReport? {
        let safeConfiguration = configuration.normalized
        let safeFrames = min(2_048, max(32, bufferFrames))
        let benchmarkRoles = outputRoles.isEmpty ? [.fullRangeOther] : [outputRoles[0]]
        let filters = LoudnessFilterDesigner.design(
            configuration: safeConfiguration,
            outputRoles: benchmarkRoles,
            sampleRate: sampleRate
        )
        let results = LoudnessRuntimeBackend.allCases.compactMap { backend in
            runOne(
                backend: backend,
                filters: filters,
                sampleRate: sampleRate,
                bufferFrames: safeFrames,
                measuredCallbacks: max(100, measuredCallbacks)
            )
        }
        guard !results.isEmpty else { return nil }
        let recommendation = results.min {
            if $0.simulatedDeadlineMissCount != $1.simulatedDeadlineMissCount {
                return $0.simulatedDeadlineMissCount < $1.simulatedDeadlineMissCount
            }
            return $0.p99Microseconds < $1.p99Microseconds
        }?.backend
        return .init(
            sampleRate: sampleRate,
            bufferFrames: safeFrames,
            filterTapCount: filters.firTapCount,
            resultByBackend: results,
            recommendation: recommendation
        )
    }

    private static func runOne(
        backend: LoudnessRuntimeBackend,
        filters: LoudnessDesignedFilterSet,
        sampleRate: Double,
        bufferFrames: Int,
        measuredCallbacks: Int
    ) -> LoudnessDSPBenchmarkResult? {
        guard let processor = AMRLoudnessCreate(
            1,
            UInt32(bufferFrames),
            UInt32(filters.firTapCount),
            UInt32(filters.maximumSOSSectionCount),
            sampleRate
        ) else { return nil }
        defer { AMRLoudnessDestroy(processor) }

        let firBank = AMRLoudnessBeginFIRConfiguration(processor)
        guard firBank != UInt32.max else { return nil }
        let firConfigured = filters.firCoefficientsByChannel[0].withUnsafeBufferPointer { buffer in
            AMRLoudnessSetFIRChannel(
                processor,
                firBank,
                0,
                buffer.baseAddress!,
                UInt32(buffer.count)
            )
        }
        guard firConfigured, AMRLoudnessCommitFIRConfiguration(processor, firBank) else {
            return nil
        }

        let sosBank = AMRLoudnessBeginSOSConfiguration(processor)
        guard sosBank != UInt32.max else { return nil }
        let sosConfigured = filters.sosCoefficientsByChannel[0].withUnsafeBufferPointer { buffer in
            AMRLoudnessSetSOSChannel(
                processor,
                sosBank,
                0,
                buffer.baseAddress!,
                UInt32(filters.sosSectionCountsByChannel[0])
            )
        }
        guard sosConfigured, AMRLoudnessCommitSOSConfiguration(processor, sosBank) else {
            return nil
        }

        AMRLoudnessSetChannelEnabled(processor, 0, true)
        let cBackend: AMRLoudnessBackend = backend == .fir
            ? AMRLoudnessBackendFIR
            : AMRLoudnessBackendSOSBiquad
        AMRLoudnessSetBackend(processor, cBackend)
        let storage = BenchmarkPlanarStorage(frameCount: bufferFrames)
        var inputPointers = [UnsafePointer<Float>(storage.input)]
        var outputPointers = [UnsafeMutablePointer<Float>(storage.output)]
        inputPointers.withUnsafeMutableBufferPointer { inputBuffer in
            outputPointers.withUnsafeMutableBufferPointer { outputBuffer in
                for callback in 0..<200 {
                    fillInput(storage, phase: callback)
                    AMRLoudnessProcessPlanar(
                        processor,
                        inputBuffer.baseAddress!,
                        outputBuffer.baseAddress!,
                        UInt32(bufferFrames)
                    )
                }
            }
        }

        var durations: [UInt64] = []
        durations.reserveCapacity(measuredCallbacks)
        var peak = 0.0
        inputPointers.withUnsafeMutableBufferPointer { inputBuffer in
            outputPointers.withUnsafeMutableBufferPointer { outputBuffer in
                for callback in 0..<measuredCallbacks {
                    fillInput(storage, phase: callback + 200)
                    let start = DispatchTime.now().uptimeNanoseconds
                    AMRLoudnessProcessPlanar(
                        processor,
                        inputBuffer.baseAddress!,
                        outputBuffer.baseAddress!,
                        UInt32(bufferFrames)
                    )
                    durations.append(DispatchTime.now().uptimeNanoseconds - start)
                    for frame in 0..<bufferFrames {
                        peak = max(peak, abs(Double(storage.output[frame])))
                    }
                }
            }
        }
        let sorted = durations.sorted()
        let deadlineNanoseconds = Double(bufferFrames) / sampleRate * 1_000_000_000
        let average = Double(durations.reduce(0, +)) / Double(max(1, durations.count))
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        let p99 = percentile(sorted, 0.99)
        let maximum = Double(sorted.last ?? 0)
        var diagnostics = AMRLoudnessRuntimeDiagnostics()
        AMRLoudnessGetDiagnostics(processor, &diagnostics)
        return .init(
            backend: backend,
            callbackCount: durations.count,
            averageMicroseconds: average / 1_000,
            p50Microseconds: p50 / 1_000,
            p95Microseconds: p95 / 1_000,
            p99Microseconds: p99 / 1_000,
            maximumMicroseconds: maximum / 1_000,
            p99DeadlineUtilizationPercent: p99 / deadlineNanoseconds * 100,
            maximumDeadlineUtilizationPercent: maximum / deadlineNanoseconds * 100,
            simulatedDeadlineMissCount: durations.reduce(0) {
                $0 + (Double($1) > deadlineNanoseconds ? 1 : 0)
            },
            outputPeak: peak,
            nonFiniteSampleCount: diagnostics.nonFiniteSampleCount
        )
    }

    private static func fillInput(_ storage: BenchmarkPlanarStorage, phase: Int) {
        for frame in 0..<storage.frameCount {
            let position = Double(frame + phase * storage.frameCount)
            storage.input[frame] = Float(
                sin(position * 0.071) * 0.13 + sin(position * 0.193) * 0.05
            )
        }
    }

    private static func percentile(_ sorted: [UInt64], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let index = min(
            sorted.count - 1,
            max(0, Int(ceil(Double(sorted.count) * fraction)) - 1)
        )
        return Double(sorted[index])
    }
}

private final class BenchmarkPlanarStorage {
    let frameCount: Int
    let input: UnsafeMutablePointer<Float>
    let output: UnsafeMutablePointer<Float>

    init(frameCount: Int) {
        self.frameCount = frameCount
        input = .allocate(capacity: frameCount)
        output = .allocate(capacity: frameCount)
        input.initialize(repeating: 0, count: frameCount)
        output.initialize(repeating: 0, count: frameCount)
    }

    deinit {
        input.deinitialize(count: frameCount)
        output.deinitialize(count: frameCount)
        input.deallocate()
        output.deallocate()
    }
}
