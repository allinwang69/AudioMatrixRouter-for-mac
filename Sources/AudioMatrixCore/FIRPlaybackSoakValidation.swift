import CryptoKit
import Foundation

public struct FIRPlaybackDeadlineMissEvent: Codable, Equatable, Sendable {
    public var sequence: UInt64
    public var callbackIndex: UInt64
    public var callbackOffsetFromSoakStart: UInt64
    public var callbackStartHostTime: UInt64
    public var callbackNanoseconds: UInt64
    public var deadlineNanoseconds: UInt64
    public var utilizationPercent: Double
    public var inputStageNanoseconds: UInt64
    public var matrixStageNanoseconds: UInt64
    public var firStageNanoseconds: UInt64
    public var primaryCopyStageNanoseconds: UInt64
    public var shadowStageNanoseconds: UInt64
    public var secondaryStageNanoseconds: UInt64

    public init(
        sequence: UInt64,
        callbackIndex: UInt64,
        callbackOffsetFromSoakStart: UInt64,
        callbackStartHostTime: UInt64 = 0,
        callbackNanoseconds: UInt64,
        deadlineNanoseconds: UInt64,
        utilizationPercent: Double,
        inputStageNanoseconds: UInt64 = 0,
        matrixStageNanoseconds: UInt64 = 0,
        firStageNanoseconds: UInt64 = 0,
        primaryCopyStageNanoseconds: UInt64 = 0,
        shadowStageNanoseconds: UInt64 = 0,
        secondaryStageNanoseconds: UInt64 = 0
    ) {
        self.sequence = sequence
        self.callbackIndex = callbackIndex
        self.callbackOffsetFromSoakStart = callbackOffsetFromSoakStart
        self.callbackStartHostTime = callbackStartHostTime
        self.callbackNanoseconds = callbackNanoseconds
        self.deadlineNanoseconds = deadlineNanoseconds
        self.utilizationPercent = utilizationPercent
        self.inputStageNanoseconds = inputStageNanoseconds
        self.matrixStageNanoseconds = matrixStageNanoseconds
        self.firStageNanoseconds = firStageNanoseconds
        self.primaryCopyStageNanoseconds = primaryCopyStageNanoseconds
        self.shadowStageNanoseconds = shadowStageNanoseconds
        self.secondaryStageNanoseconds = secondaryStageNanoseconds
    }

    public var dominantStage: String {
        let stages = [
            ("Input", inputStageNanoseconds),
            ("Matrix", matrixStageNanoseconds),
            ("FIR + Trim", firStageNanoseconds),
            ("Primary Copy", primaryCopyStageNanoseconds),
            ("Shadow", shadowStageNanoseconds),
            ("Secondary", secondaryStageNanoseconds)
        ]
        return stages.max(by: { $0.1 < $1.1 })?.0 ?? "Unknown"
    }
}

public struct FIRPlaybackStageTimingSample: Sendable {
    public var inputNanoseconds: Double
    public var matrixNanoseconds: Double
    public var firNanoseconds: Double
    public var primaryCopyNanoseconds: Double
    public var shadowNanoseconds: Double
    public var secondaryNanoseconds: Double

    public init(
        inputNanoseconds: Double,
        matrixNanoseconds: Double,
        firNanoseconds: Double,
        primaryCopyNanoseconds: Double,
        shadowNanoseconds: Double,
        secondaryNanoseconds: Double
    ) {
        self.inputNanoseconds = inputNanoseconds
        self.matrixNanoseconds = matrixNanoseconds
        self.firNanoseconds = firNanoseconds
        self.primaryCopyNanoseconds = primaryCopyNanoseconds
        self.shadowNanoseconds = shadowNanoseconds
        self.secondaryNanoseconds = secondaryNanoseconds
    }
}

public struct FIRPlaybackSoakEvaluationInput: Sendable {
    public var deploymentID: UUID
    public var admissionEvidenceChecksum: String
    public var sampleRate: Double
    public var bufferFrames: Int
    public var outputDeviceUIDs: [String]
    public var laneCount: Int
    public var correctionLaneCount: Int
    public var requestedDurationSeconds: Double
    public var observedDurationSeconds: Double
    public var startingOutput: AudioOutputRuntimeDiagnostics
    public var endingOutput: AudioOutputRuntimeDiagnostics
    public var startingFIR: FIRPlaybackRuntimeDiagnostics
    public var endingFIR: FIRPlaybackRuntimeDiagnostics
    public var startingHotSwap: FIRPlaybackHotSwapRuntimeDiagnostics
    public var endingHotSwap: FIRPlaybackHotSwapRuntimeDiagnostics
    public var polledDeadlineUtilizationPercent: [Double]
    public var polledCallbackIntervalDeviationNanoseconds: [Double]
    public var deadlineMissEvents: [FIRPlaybackDeadlineMissEvent]
    public var polledStageTimingSamples: [FIRPlaybackStageTimingSample]
    public var remainedInstalledAndWet: Bool
    public var failureReason: String?

    public init(
        deploymentID: UUID,
        admissionEvidenceChecksum: String,
        sampleRate: Double,
        bufferFrames: Int,
        outputDeviceUIDs: [String],
        laneCount: Int,
        correctionLaneCount: Int,
        requestedDurationSeconds: Double,
        observedDurationSeconds: Double,
        startingOutput: AudioOutputRuntimeDiagnostics,
        endingOutput: AudioOutputRuntimeDiagnostics,
        startingFIR: FIRPlaybackRuntimeDiagnostics,
        endingFIR: FIRPlaybackRuntimeDiagnostics,
        polledDeadlineUtilizationPercent: [Double],
        remainedInstalledAndWet: Bool,
        polledCallbackIntervalDeviationNanoseconds: [Double] = [],
        deadlineMissEvents: [FIRPlaybackDeadlineMissEvent] = [],
        polledStageTimingSamples: [FIRPlaybackStageTimingSample] = [],
        startingHotSwap: FIRPlaybackHotSwapRuntimeDiagnostics = .init(state: .stable),
        endingHotSwap: FIRPlaybackHotSwapRuntimeDiagnostics = .init(state: .stable),
        failureReason: String? = nil
    ) {
        self.deploymentID = deploymentID
        self.admissionEvidenceChecksum = admissionEvidenceChecksum
        self.sampleRate = sampleRate
        self.bufferFrames = bufferFrames
        self.outputDeviceUIDs = outputDeviceUIDs
        self.laneCount = laneCount
        self.correctionLaneCount = correctionLaneCount
        self.requestedDurationSeconds = requestedDurationSeconds
        self.observedDurationSeconds = observedDurationSeconds
        self.startingOutput = startingOutput
        self.endingOutput = endingOutput
        self.startingFIR = startingFIR
        self.endingFIR = endingFIR
        self.startingHotSwap = startingHotSwap
        self.endingHotSwap = endingHotSwap
        self.polledDeadlineUtilizationPercent = polledDeadlineUtilizationPercent
        self.polledCallbackIntervalDeviationNanoseconds =
            polledCallbackIntervalDeviationNanoseconds
        self.deadlineMissEvents = deadlineMissEvents
        self.polledStageTimingSamples = polledStageTimingSamples
        self.remainedInstalledAndWet = remainedInstalledAndWet
        self.failureReason = failureReason
    }
}

public struct FIRPlaybackSoakEvidence: Codable, Equatable, Identifiable, Sendable {
    public var schemaVersion: Int
    public var id: UUID
    public var createdAt: Date
    public var appVersion: String
    public var appBuild: String
    public var deploymentID: UUID
    public var admissionEvidenceChecksum: String
    public var sampleRate: Double
    public var bufferFrames: Int
    public var outputDeviceUIDs: [String]
    public var laneCount: Int
    public var correctionLaneCount: Int
    public var requestedDurationSeconds: Double
    public var observedDurationSeconds: Double
    public var pollCount: Int
    public var callbackCount: UInt64
    public var renderedFrameCount: UInt64
    public var deadlineMissCount: UInt64
    public var deadlineMissRatePPM: Double
    public var maximumRetainedConsecutiveDeadlineMisses: UInt64
    public var retainedDeadlineMissEventCount: Int
    public var unretainedDeadlineMissEventCount: UInt64
    public var deadlineMissEvents: [FIRPlaybackDeadlineMissEvent]
    public var processorOverloadMonitoringAvailable: Bool
    public var processorOverloadCount: UInt64
    public var polledP50DeadlineUtilizationPercent: Double
    public var polledP95DeadlineUtilizationPercent: Double
    public var polledP99DeadlineUtilizationPercent: Double
    public var polledMaximumDeadlineUtilizationPercent: Double
    public var polledP50CallbackIntervalJitterMicroseconds: Double
    public var polledP95CallbackIntervalJitterMicroseconds: Double
    public var polledP99CallbackIntervalJitterMicroseconds: Double
    public var polledMaximumCallbackIntervalJitterMicroseconds: Double
    public var polledP99InputStageMicroseconds: Double
    public var polledP99MatrixStageMicroseconds: Double
    public var polledP99FIRStageMicroseconds: Double
    public var polledP99PrimaryCopyStageMicroseconds: Double
    public var polledP99ShadowStageMicroseconds: Double
    public var polledP99SecondaryStageMicroseconds: Double
    public var startingWetMix: Double
    public var endingWetMix: Double
    public var automaticDryFallbackCount: UInt64
    public var protectionFallbackCount: UInt64
    public var overloadSampleCount: UInt64
    public var estimatedInterSampleOverloadCount: UInt64
    public var nonFiniteSampleCount: UInt64
    public var startingHotSwapGeneration: UInt64
    public var endingHotSwapGeneration: UInt64
    public var completedHotSwapCount: UInt64
    public var canceledHotSwapCount: UInt64
    public var failedHotSwapCount: UInt64
    public var completedRequestedDuration: Bool
    public var remainedInstalledAndWet: Bool
    public var failureReason: String?
    public var admitted: Bool
    public var integritySHA256: String
}

public struct FIRPlaybackSoakEvidenceStore {
    public let directoryURL: URL

    public init(directoryURL: URL? = nil) {
        let root = CalibrationConfigurationStore().fileURL.deletingLastPathComponent()
        self.directoryURL = directoryURL
            ?? root.appendingPathComponent("PlaybackSoakEvidence", isDirectory: true)
    }

    public func makeAndSave(
        input: FIRPlaybackSoakEvaluationInput,
        appVersion: String,
        appBuild: String
    ) throws -> (evidence: FIRPlaybackSoakEvidence, fileURL: URL) {
        var evidence = Self.evaluate(input: input, appVersion: appVersion, appBuild: appBuild)
        let checksumPayload = try Self.encoder.encode(evidence)
        evidence.integritySHA256 = SHA256.hash(data: checksumPayload)
            .map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let filename = "playback-soak-\(evidence.createdAt.timeIntervalSince1970)-\(evidence.id.uuidString).json"
        let url = directoryURL.appendingPathComponent(filename)
        try Self.encoder.encode(evidence).write(to: url, options: .atomic)
        return (evidence, url)
    }

    public func verify(_ evidence: FIRPlaybackSoakEvidence) -> Bool {
        var payload = evidence
        let expected = payload.integritySHA256
        payload.integritySHA256 = ""
        guard let data = try? Self.encoder.encode(payload) else { return false }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return !expected.isEmpty && expected == actual
    }

    public static func evaluate(
        input: FIRPlaybackSoakEvaluationInput,
        appVersion: String,
        appBuild: String,
        createdAt: Date = Date()
    ) -> FIRPlaybackSoakEvidence {
        let callbacks = delta(input.endingOutput.callbackCount, input.startingOutput.callbackCount)
        let frames = delta(
            input.endingOutput.renderedFrameCount, input.startingOutput.renderedFrameCount)
        let misses = delta(
            input.endingOutput.deadlineMissCount, input.startingOutput.deadlineMissCount)
        let processorOverloads = delta(
            input.endingOutput.processorOverloadCount,
            input.startingOutput.processorOverloadCount)
        let fallbacks = delta(
            input.endingFIR.automaticDryFallbackCount,
            input.startingFIR.automaticDryFallbackCount)
        let protectionFallbacks = delta(
            input.endingFIR.protectionFallbackCount,
            input.startingFIR.protectionFallbackCount)
        let overloads = delta(
            input.endingFIR.overloadSampleCount, input.startingFIR.overloadSampleCount)
        let interSampleOverloads = delta(
            input.endingFIR.estimatedInterSampleOverloadCount,
            input.startingFIR.estimatedInterSampleOverloadCount)
        let nonFinite = delta(
            input.endingFIR.nonFiniteSampleCount, input.startingFIR.nonFiniteSampleCount)
        let completedHotSwaps = delta(
            input.endingHotSwap.completedSwapCount,
            input.startingHotSwap.completedSwapCount)
        let canceledHotSwaps = delta(
            input.endingHotSwap.canceledSwapCount,
            input.startingHotSwap.canceledSwapCount)
        let failedHotSwaps = delta(
            input.endingHotSwap.failedSwapCount,
            input.startingHotSwap.failedSwapCount)
        let remainedOnOneStableBank = input.startingHotSwap.state == .stable
            && input.endingHotSwap.state == .stable
            && input.startingHotSwap.generation == input.endingHotSwap.generation
            && completedHotSwaps == 0
            && canceledHotSwaps == 0
            && failedHotSwaps == 0
        let samples = input.polledDeadlineUtilizationPercent
            .filter { $0.isFinite && $0 >= 0 }.sorted()
        let jitterSamples = input.polledCallbackIntervalDeviationNanoseconds
            .filter { $0.isFinite && $0 >= 0 }.map { $0 / 1_000 }.sorted()
        let missEvents = input.deadlineMissEvents
            .filter {
                $0.callbackIndex > input.startingOutput.callbackCount
                    && $0.callbackIndex <= input.endingOutput.callbackCount
            }
            .sorted { $0.callbackIndex < $1.callbackIndex }
        let maximumConsecutiveMisses = maximumConsecutiveMissCount(missEvents)
        let missRatePPM = callbacks > 0
            ? Double(misses) / Double(callbacks) * 1_000_000 : 0
        let overloadMonitoringAvailable =
            input.startingOutput.processorOverloadMonitoringAvailable
                && input.endingOutput.processorOverloadMonitoringAvailable
        let stageSamples = input.polledStageTimingSamples
        let completed = input.requestedDurationSeconds > 0
            && input.observedDurationSeconds >= input.requestedDurationSeconds
        let p99 = percentile(samples, fraction: 0.99)
        var failureReason = input.failureReason
        if failureReason == nil && !completed {
            failureReason = L("沒有完成要求的 soak 時間。", "Did not complete the requested soak duration.")
        } else if failureReason == nil && !input.remainedInstalledAndWet {
            failureReason = L("FIR 沒有在整段期間維持 installed／100% wet。", "FIR did not remain installed and 100% wet throughout the soak.")
        } else if failureReason == nil && !overloadMonitoringAvailable {
            failureReason = L("Primary output 不支援 Core Audio processor-overload 監聽。", "Primary output does not support Core Audio processor-overload monitoring.")
        } else if failureReason == nil && processorOverloads > 0 {
            failureReason = L("Core Audio 確認 \(processorOverloads) 次 processor overload。", "Core Audio reported \(processorOverloads) processor overload(s).")
        } else if failureReason == nil && misses > 0 {
            failureReason = String(
                format: L(
                    "期間新增 %llu 次 soft execution overrun（%.2f ppm）。",
                    "%llu new soft execution overrun(s) occurred during the soak (%.2f ppm)."
                ),
                misses,
                missRatePPM
            )
        } else if failureReason == nil && fallbacks > 0 {
            failureReason = L("期間觸發 \(fallbacks) 次 automatic dry fallback。", "Triggered \(fallbacks) automatic dry fallback(s) during the soak.")
        } else if failureReason == nil && protectionFallbacks > 0 {
            failureReason = L("期間觸發 \(protectionFallbacks) 次同 callback FIR 保護。", "Triggered \(protectionFallbacks) same-callback FIR protection event(s) during the soak.")
        } else if failureReason == nil && overloads > 0 {
            failureReason = L("期間偵測到 \(overloads) 個 overloaded samples。", "Detected \(overloads) overloaded sample(s) during the soak.")
        } else if failureReason == nil && interSampleOverloads > 0 {
            failureReason = L("期間偵測到 \(interSampleOverloads) 個 estimated inter-sample overloads。", "Detected \(interSampleOverloads) estimated inter-sample overload(s) during the soak.")
        } else if failureReason == nil && nonFinite > 0 {
            failureReason = L("期間偵測到 \(nonFinite) 個 non-finite samples。", "Detected \(nonFinite) non-finite sample(s) during the soak.")
        } else if failureReason == nil && !remainedOnOneStableBank {
            failureReason = L("期間 FIR bank generation 或 hot-swap 計數發生變化。", "FIR bank generation or hot-swap counters changed during the soak.")
        } else if failureReason == nil && (callbacks == 0 || frames == 0) {
            failureReason = L("期間沒有可驗證的 primary-output callback／frames。", "No verifiable primary-output callbacks or frames were recorded during the soak.")
        } else if failureReason == nil && samples.isEmpty {
            failureReason = L("期間沒有取得 deadline utilization observations。", "No deadline utilization observations were recorded during the soak.")
        } else if failureReason == nil && p99 >= 80 {
            failureReason = String(
                format: L("Polled P99 %.1f%% 超過 80%% admission 上限。", "Polled P99 %.1f%% exceeds the 80%% admission ceiling."),
                p99
            )
        } else if failureReason == nil && (
            !input.startingFIR.installed
                || !input.endingFIR.installed
                || input.startingFIR.currentWetMix < 0.999
                || input.startingFIR.targetWetMix < 0.999
                || input.endingFIR.currentWetMix < 0.999
                || input.endingFIR.targetWetMix < 0.999
        ) {
            failureReason = L("起點或終點不是 installed／100% wet。", "Start or end state was not installed at 100% wet.")
        } else if failureReason == nil && (
            input.sampleRate <= 0
                || input.bufferFrames <= 0
                || input.outputDeviceUIDs.isEmpty
                || input.admissionEvidenceChecksum.isEmpty
                || input.laneCount <= 0
        ) {
            failureReason = L("Soak topology／admission metadata 不完整。", "Soak topology or admission metadata is incomplete.")
        } else if failureReason == nil && input.correctionLaneCount <= 0 {
            failureReason = L("沒有 correction lane；全 delta soak 不能關閉 FIR exit gate。", "No correction lane present; an all-delta soak cannot close the FIR exit gate.")
        }
        let admitted = completed
            && failureReason == nil
            && input.remainedInstalledAndWet
            && input.startingFIR.installed
            && input.endingFIR.installed
            && input.startingFIR.currentWetMix >= 0.999
            && input.startingFIR.targetWetMix >= 0.999
            && input.endingFIR.currentWetMix >= 0.999
            && input.endingFIR.targetWetMix >= 0.999
            && callbacks > 0
            && frames > 0
            && misses == 0
            && overloadMonitoringAvailable
            && processorOverloads == 0
            && fallbacks == 0
            && protectionFallbacks == 0
            && overloads == 0
            && interSampleOverloads == 0
            && nonFinite == 0
            && remainedOnOneStableBank
            && !samples.isEmpty
            && p99 < 80
            && input.sampleRate > 0
            && input.bufferFrames > 0
            && !input.outputDeviceUIDs.isEmpty
            && !input.admissionEvidenceChecksum.isEmpty
            && input.laneCount > 0
            && input.correctionLaneCount > 0
        return .init(
            schemaVersion: 11,
            id: UUID(),
            createdAt: createdAt,
            appVersion: appVersion,
            appBuild: appBuild,
            deploymentID: input.deploymentID,
            admissionEvidenceChecksum: input.admissionEvidenceChecksum,
            sampleRate: input.sampleRate,
            bufferFrames: input.bufferFrames,
            outputDeviceUIDs: input.outputDeviceUIDs,
            laneCount: input.laneCount,
            correctionLaneCount: input.correctionLaneCount,
            requestedDurationSeconds: input.requestedDurationSeconds,
            observedDurationSeconds: input.observedDurationSeconds,
            pollCount: samples.count,
            callbackCount: callbacks,
            renderedFrameCount: frames,
            deadlineMissCount: misses,
            deadlineMissRatePPM: missRatePPM,
            maximumRetainedConsecutiveDeadlineMisses: maximumConsecutiveMisses,
            retainedDeadlineMissEventCount: missEvents.count,
            unretainedDeadlineMissEventCount:
                misses > UInt64(missEvents.count) ? misses - UInt64(missEvents.count) : 0,
            deadlineMissEvents: missEvents,
            processorOverloadMonitoringAvailable: overloadMonitoringAvailable,
            processorOverloadCount: processorOverloads,
            polledP50DeadlineUtilizationPercent: percentile(samples, fraction: 0.50),
            polledP95DeadlineUtilizationPercent: percentile(samples, fraction: 0.95),
            polledP99DeadlineUtilizationPercent: p99,
            polledMaximumDeadlineUtilizationPercent: samples.last ?? 0,
            polledP50CallbackIntervalJitterMicroseconds:
                percentile(jitterSamples, fraction: 0.50),
            polledP95CallbackIntervalJitterMicroseconds:
                percentile(jitterSamples, fraction: 0.95),
            polledP99CallbackIntervalJitterMicroseconds:
                percentile(jitterSamples, fraction: 0.99),
            polledMaximumCallbackIntervalJitterMicroseconds: jitterSamples.last ?? 0,
            polledP99InputStageMicroseconds: stagePercentile(
                stageSamples.map(\.inputNanoseconds)),
            polledP99MatrixStageMicroseconds: stagePercentile(
                stageSamples.map(\.matrixNanoseconds)),
            polledP99FIRStageMicroseconds: stagePercentile(
                stageSamples.map(\.firNanoseconds)),
            polledP99PrimaryCopyStageMicroseconds: stagePercentile(
                stageSamples.map(\.primaryCopyNanoseconds)),
            polledP99ShadowStageMicroseconds: stagePercentile(
                stageSamples.map(\.shadowNanoseconds)),
            polledP99SecondaryStageMicroseconds: stagePercentile(
                stageSamples.map(\.secondaryNanoseconds)),
            startingWetMix: input.startingFIR.currentWetMix,
            endingWetMix: input.endingFIR.currentWetMix,
            automaticDryFallbackCount: fallbacks,
            protectionFallbackCount: protectionFallbacks,
            overloadSampleCount: overloads,
            estimatedInterSampleOverloadCount: interSampleOverloads,
            nonFiniteSampleCount: nonFinite,
            startingHotSwapGeneration: input.startingHotSwap.generation,
            endingHotSwapGeneration: input.endingHotSwap.generation,
            completedHotSwapCount: completedHotSwaps,
            canceledHotSwapCount: canceledHotSwaps,
            failedHotSwapCount: failedHotSwaps,
            completedRequestedDuration: completed,
            remainedInstalledAndWet: input.remainedInstalledAndWet,
            failureReason: failureReason,
            admitted: admitted,
            integritySHA256: ""
        )
    }

    private static func delta(_ ending: UInt64, _ starting: UInt64) -> UInt64 {
        ending >= starting ? ending - starting : 0
    }

    private static func percentile(_ values: [Double], fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let index = min(
            values.count - 1,
            max(0, Int(ceil(Double(values.count) * fraction)) - 1)
        )
        return values[index]
    }

    private static func maximumConsecutiveMissCount(
        _ events: [FIRPlaybackDeadlineMissEvent]
    ) -> UInt64 {
        guard let first = events.first else { return 0 }
        var maximum: UInt64 = 1
        var current: UInt64 = 1
        var previous = first.callbackIndex
        for event in events.dropFirst() {
            current = event.callbackIndex == previous + 1 ? current + 1 : 1
            maximum = max(maximum, current)
            previous = event.callbackIndex
        }
        return maximum
    }

    private static func stagePercentile(_ nanoseconds: [Double]) -> Double {
        percentile(
            nanoseconds.filter { $0.isFinite && $0 >= 0 }.map { $0 / 1_000 }.sorted(),
            fraction: 0.99
        )
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
