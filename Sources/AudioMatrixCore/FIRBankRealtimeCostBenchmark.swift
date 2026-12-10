import AudioMatrixDSP
import Foundation

public enum FIRBankRealtimeCostMode: String, CaseIterable, Identifiable, Sendable {
    case dryOnly
    case parallelCorrection
    case correctionWithPeakEstimator

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .dryOnly: return "Dry-only delta"
        case .parallelCorrection: return "Parallel FIR + crossfade"
        case .correctionWithPeakEstimator: return "+ 4× peak estimator"
        }
    }
}

public struct FIRBankRealtimeCostResult: Identifiable, Equatable, Sendable {
    public var mode: FIRBankRealtimeCostMode
    public var callbackCount: Int
    public var averageMicroseconds: Double
    public var p50Microseconds: Double
    public var p95Microseconds: Double
    public var p99Microseconds: Double
    public var maximumMicroseconds: Double
    public var averageDeadlineUtilizationPercent: Double
    public var p99DeadlineUtilizationPercent: Double
    public var maximumDeadlineUtilizationPercent: Double
    public var simulatedDeadlineMissCount: Int

    public var id: String { mode.id }
}

public struct FIRBankRealtimeCostReport: Equatable, Sendable {
    public var sampleRate: Double
    public var callbackFrames: Int
    public var laneCount: Int
    public var tapCount: Int
    public var partitionSize: Int
    public var simulatedDurationSeconds: Double
    public var results: [FIRBankRealtimeCostResult]

    public func result(_ mode: FIRBankRealtimeCostMode) -> FIRBankRealtimeCostResult? {
        results.first { $0.mode == mode }
    }

    public var parallelCorrectionIncrementPercent: Double? {
        increment(from: .dryOnly, to: .parallelCorrection)
    }

    public var peakEstimatorIncrementPercent: Double? {
        increment(from: .parallelCorrection, to: .correctionWithPeakEstimator)
    }

    public var recommendation: String {
        guard let dry = result(.dryOnly),
              let correction = result(.parallelCorrection),
              let peak = result(.correctionWithPeakEstimator) else {
            return L("資料不足，暫不做向量化決策。", "Insufficient data; deferring vectorization decision.")
        }
        if correction.p99DeadlineUtilizationPercent >= 50
            || correction.simulatedDeadlineMissCount > 0 {
            return L("優先量測並向量化頻域 complex MAC；其次檢查 dry/wet crossfade。", "Prioritize profiling and vectorizing the frequency-domain complex MAC; next inspect dry/wet crossfade.")
        }
        if peak.p99DeadlineUtilizationPercent >= 50
            || (peakEstimatorIncrementPercent ?? 0) >= 30 {
            return L("4× peak FIR 是主要候選；先做 vDSP 向量化原型並以相同測試 A/B。", "The 4× peak FIR is the main candidate; prototype vDSP vectorization and run an A/B test under the same workload.")
        }
        if dry.p99DeadlineUtilizationPercent >= 35 {
            return L("基礎 bank 成本偏高；先檢查記憶體流量與 lane 數，不急著只改單一迴圈。", "Baseline bank cost is elevated; inspect memory traffic and lane count before optimizing a single loop.")
        }
        return L("目前 P99 有足夠餘裕；保留純 C 路徑，等真實 IOProc 數據再決定 vDSP A/B。", "Current P99 has sufficient headroom; keep the pure C path and wait for real IOProc data before deciding on vDSP A/B.")
    }

    private func increment(
        from baselineMode: FIRBankRealtimeCostMode,
        to measuredMode: FIRBankRealtimeCostMode
    ) -> Double? {
        guard let baseline = result(baselineMode)?.averageMicroseconds,
              let measured = result(measuredMode)?.averageMicroseconds,
              baseline > 0 else { return nil }
        return (measured / baseline - 1) * 100
    }
}

/// Offline wall-clock profiling of the exact FIR bank process API. Accelerate
/// setup, filter loading and warm-up are excluded. Results describe this run's
/// scheduling conditions and are not Core Audio underrun measurements.
public enum FIRBankRealtimeCostBenchmark {
    public static func run(
        sampleRate: Double,
        callbackFrames: Int,
        laneCount: Int,
        simulatedDurationSeconds: Double = 2,
        tapCount: Int = 32_768,
        partitionSize: Int = 256
    ) -> FIRBankRealtimeCostReport? {
        guard sampleRate >= 8_000,
              callbackFrames > 0,
              laneCount > 0,
              laneCount <= Int(AMR_MAX_FIR_BANK_CHANNELS),
              simulatedDurationSeconds > 0,
              tapCount > 0,
              partitionSize > 0 else { return nil }
        var results: [FIRBankRealtimeCostResult] = []
        for mode in FIRBankRealtimeCostMode.allCases {
            guard let result = measure(
                mode: mode,
                sampleRate: sampleRate,
                callbackFrames: callbackFrames,
                laneCount: laneCount,
                simulatedDurationSeconds: simulatedDurationSeconds,
                tapCount: tapCount,
                partitionSize: partitionSize
            ) else { return nil }
            results.append(result)
        }
        return .init(
            sampleRate: sampleRate,
            callbackFrames: callbackFrames,
            laneCount: laneCount,
            tapCount: tapCount,
            partitionSize: partitionSize,
            simulatedDurationSeconds: simulatedDurationSeconds,
            results: results
        )
    }

    private static func measure(
        mode: FIRBankRealtimeCostMode,
        sampleRate: Double,
        callbackFrames: Int,
        laneCount: Int,
        simulatedDurationSeconds: Double,
        tapCount: Int,
        partitionSize: Int
    ) -> FIRBankRealtimeCostResult? {
        guard let bank = AMRFIRBankCreate(
            UInt32(laneCount), UInt32(tapCount), UInt32(partitionSize)) else { return nil }
        defer { AMRFIRBankDestroy(bank) }
        let coefficients = FIRPerformanceBenchmark.lowPassCoefficients(tapCount: tapCount)
        for channel in 0..<laneCount {
            let configured = coefficients.withUnsafeBufferPointer {
                AMRFIRBankConfigureChannel(
                    bank, UInt32(channel), $0.baseAddress!, UInt32($0.count), 0.5)
            }
            guard configured,
                  AMRFIRBankSetCorrectionEnabled(
                    bank, UInt32(channel), mode != .dryOnly) else { return nil }
        }
        AMRFIRBankSetWetMix(bank, mode == .dryOnly ? 0 : 1, 0)
        AMRFIRBankSetInterSamplePeakEstimatorEnabled(
            bank, mode == .correctionWithPeakEstimator)

        let input = CostPlanarStorage(channelCount: laneCount, frameCount: callbackFrames)
        let output = CostPlanarStorage(channelCount: laneCount, frameCount: callbackFrames)
        fillInput(input)
        guard AMRFIRBankBeginProcessing(bank) else { return nil }
        for _ in 0..<16 { process(bank: bank, input: input, output: output, frames: callbackFrames) }
        AMRFIRBankEndProcessing(bank)
        AMRFIRBankReset(bank)
        guard AMRFIRBankBeginProcessing(bank) else { return nil }

        let targetFrames = max(callbackFrames, Int(sampleRate * simulatedDurationSeconds))
        let targetCallbacks = max(1, (targetFrames + callbackFrames - 1) / callbackFrames)
        var durations = [UInt64]()
        durations.reserveCapacity(targetCallbacks)
        for _ in 0..<targetCallbacks {
            let start = DispatchTime.now().uptimeNanoseconds
            process(bank: bank, input: input, output: output, frames: callbackFrames)
            durations.append(DispatchTime.now().uptimeNanoseconds - start)
        }
        AMRFIRBankEndProcessing(bank)

        let sorted = durations.sorted()
        let deadlineNanoseconds = Double(callbackFrames) / sampleRate * 1_000_000_000
        let averageNanoseconds = Double(durations.reduce(UInt64.zero, +)) / Double(durations.count)
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        let p99 = percentile(sorted, 0.99)
        let maximum = Double(sorted.last ?? 0)
        return .init(
            mode: mode,
            callbackCount: durations.count,
            averageMicroseconds: averageNanoseconds / 1_000,
            p50Microseconds: p50 / 1_000,
            p95Microseconds: p95 / 1_000,
            p99Microseconds: p99 / 1_000,
            maximumMicroseconds: maximum / 1_000,
            averageDeadlineUtilizationPercent: averageNanoseconds / deadlineNanoseconds * 100,
            p99DeadlineUtilizationPercent: p99 / deadlineNanoseconds * 100,
            maximumDeadlineUtilizationPercent: maximum / deadlineNanoseconds * 100,
            simulatedDeadlineMissCount: durations.reduce(0) {
                $0 + (Double($1) > deadlineNanoseconds ? 1 : 0)
            }
        )
    }

    private static func percentile(_ sorted: [UInt64], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let index = min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * fraction)) - 1))
        return Double(sorted[index])
    }

    private static func process(
        bank: OpaquePointer,
        input: CostPlanarStorage,
        output: CostPlanarStorage,
        frames: Int
    ) {
        let inputPointers = input.pointers.map { UnsafePointer<Float>($0) }
        var outputPointers = output.pointers
        inputPointers.withUnsafeBufferPointer { inputBuffer in
            outputPointers.withUnsafeMutableBufferPointer { outputBuffer in
                AMRFIRBankProcessPlanar(
                    bank, inputBuffer.baseAddress!, outputBuffer.baseAddress!, UInt32(frames))
            }
        }
    }

    private static func fillInput(_ storage: CostPlanarStorage) {
        for channel in 0..<storage.channelCount {
            for frame in 0..<storage.frameCount {
                let position = Double(frame + channel * 17)
                storage[channel][frame] = Float(
                    sin(position * 0.071) * 0.13 + sin(position * 0.193) * 0.05)
            }
        }
    }
}

private final class CostPlanarStorage {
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
