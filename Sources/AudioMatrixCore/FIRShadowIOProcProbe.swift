import AudioMatrixDSP
import CryptoKit
import Foundation

public enum FIRShadowProbeBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case scalar
    case vdsp

    public var id: String { rawValue }
    public var title: String { self == .scalar ? "Scalar" : "vDSP_zvma" }
    var cValue: AMRFIRComplexMACBackend {
        self == .scalar ? AMRFIRComplexMACBackendScalar : AMRFIRComplexMACBackendVDSP
    }
}

public enum FIRShadowProbeRunState: String, Codable, Sendable {
    case unavailable
    case idle
    case running
    case complete
}

public struct FIRShadowIOProcProbeSnapshot: Equatable, Sendable {
    public var state: FIRShadowProbeRunState
    public var backend: FIRShadowProbeBackend
    public var targetCallbackCount: Int
    public var completedCallbackCount: Int
    public var deadlineMissCount: UInt64
    public var nonFiniteSampleCount: UInt64
    public var frameCapacityExceededCount: UInt64
    public var lastFrameCount: Int
    public var firstFrameCount: Int
    public var sampleRate: Double
    public var probeDurationsNanoseconds: [UInt64]
    public var fullCallbackDurationsNanoseconds: [UInt64]

    public init(
        state: FIRShadowProbeRunState,
        backend: FIRShadowProbeBackend,
        targetCallbackCount: Int,
        completedCallbackCount: Int,
        deadlineMissCount: UInt64,
        nonFiniteSampleCount: UInt64,
        frameCapacityExceededCount: UInt64,
        lastFrameCount: Int,
        sampleRate: Double,
        probeDurationsNanoseconds: [UInt64],
        fullCallbackDurationsNanoseconds: [UInt64],
        firstFrameCount: Int? = nil
    ) {
        self.state = state
        self.backend = backend
        self.targetCallbackCount = targetCallbackCount
        self.completedCallbackCount = completedCallbackCount
        self.deadlineMissCount = deadlineMissCount
        self.nonFiniteSampleCount = nonFiniteSampleCount
        self.frameCapacityExceededCount = frameCapacityExceededCount
        self.lastFrameCount = lastFrameCount
        self.firstFrameCount = firstFrameCount ?? lastFrameCount
        self.sampleRate = sampleRate
        self.probeDurationsNanoseconds = probeDurationsNanoseconds
        self.fullCallbackDurationsNanoseconds = fullCallbackDurationsNanoseconds
    }

    public var progress: Double {
        targetCallbackCount > 0
            ? min(1, Double(completedCallbackCount) / Double(targetCallbackCount)) : 0
    }
    public var passed: Bool {
        state == .complete
            && completedCallbackCount == targetCallbackCount
            && deadlineMissCount == 0
            && nonFiniteSampleCount == 0
            && frameCapacityExceededCount == 0
            && firstFrameCount > 0 && firstFrameCount == lastFrameCount
            && !probeDurationsNanoseconds.isEmpty
    }
    public var probeP99Microseconds: Double { percentile(probeDurationsNanoseconds, 0.99) / 1_000 }
    public var fullCallbackP99Microseconds: Double {
        percentile(fullCallbackDurationsNanoseconds, 0.99) / 1_000
    }
    public var fullCallbackP99DeadlineUtilizationPercent: Double {
        guard sampleRate > 0, lastFrameCount > 0 else { return 0 }
        let deadline = Double(lastFrameCount) / sampleRate * 1_000_000_000
        return percentile(fullCallbackDurationsNanoseconds, 0.99) / deadline * 100
    }

    private func percentile(_ values: [UInt64], _ fraction: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let index = min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * fraction)) - 1))
        return Double(sorted[index])
    }
}

public struct FIRAdmissionEvidence: Codable, Equatable, Identifiable, Sendable {
    public var schemaVersion: Int
    public var id: UUID
    public var createdAt: Date
    public var appVersion: String
    public var appBuild: String
    public var outputDeviceUIDs: [String]
    public var sampleRate: Double
    public var callbackFrames: Int
    public var backend: FIRShadowProbeBackend
    public var targetCallbackCount: Int
    public var completedCallbackCount: Int
    public var probeP99Microseconds: Double
    public var fullCallbackP99Microseconds: Double
    public var fullCallbackP99DeadlineUtilizationPercent: Double
    public var deadlineMissCount: UInt64
    public var nonFiniteSampleCount: UInt64
    public var offlineResidualRMS: Double?
    public var offlineMaximumResidual: Double?
    public var qualifiedLaneCount: Int
    public var qualifiedTapCount: Int
    public var qualifiedPartitionSize: Int
    public var bankP99DeadlineUtilizationPercent: Double
    public var bankSimulatedDeadlineMissCount: Int
    public var admitted: Bool
    public var integritySHA256: String
    // Absent in older evidence, whose requested and observed sizes had to match.
    public var requestedBufferFrames: Int?

    public var qualifiedRequestedBufferFrames: Int { requestedBufferFrames ?? callbackFrames }
}

public struct FIRAdmissionEvidenceStore {
    public let directoryURL: URL

    public init(directoryURL: URL? = nil) {
        let root = CalibrationConfigurationStore().fileURL.deletingLastPathComponent()
        self.directoryURL = directoryURL
            ?? root.appendingPathComponent("AdmissionEvidence", isDirectory: true)
    }

    public static func admissionFailures(
        snapshot: FIRShadowIOProcProbeSnapshot,
        offlineAB: FIRComplexMACABReport?,
        offlineBankCost: FIRBankRealtimeCostReport?
    ) -> [String] {
        var failures: [String] = []
        if snapshot.firstFrameCount != snapshot.lastFrameCount {
            failures.append(L("測試期間回呼大小改變（\(snapshot.firstFrameCount) → \(snapshot.lastFrameCount) frames）", "Callback size changed during test (\(snapshot.firstFrameCount) → \(snapshot.lastFrameCount) frames)"))
        }
        if snapshot.state != .complete || snapshot.completedCallbackCount != snapshot.targetCallbackCount
            || snapshot.probeDurationsNanoseconds.isEmpty {
            failures.append(L("回呼樣本不足（\(snapshot.completedCallbackCount)/\(snapshot.targetCallbackCount)）", "Insufficient callback samples (\(snapshot.completedCallbackCount)/\(snapshot.targetCallbackCount))"))
        }
        if snapshot.frameCapacityExceededCount > 0 {
            failures.append(L("回呼大小超出引擎容量", "Callback size exceeded engine capacity"))
        }
        if snapshot.deadlineMissCount > 0 {
            failures.append(L("真實回呼超時 \(snapshot.deadlineMissCount) 次", "Real callback missed deadline \(snapshot.deadlineMissCount) time(s)"))
        }
        if snapshot.nonFiniteSampleCount > 0 {
            failures.append(L("真實回呼有 \(snapshot.nonFiniteSampleCount) 個無效樣本", "Real callback produced \(snapshot.nonFiniteSampleCount) non-finite sample(s)"))
        }
        if snapshot.backend != .scalar { failures.append(L("播放驗證需要 Scalar 後端", "Playback verification requires the Scalar backend")) }
        if snapshot.fullCallbackP99DeadlineUtilizationPercent >= 80 {
            failures.append(String(
                format: L("真實回呼 P99 %.1f%%，須低於 80%%", "Real callback P99 is %.1f%%, must be below 80%%"),
                snapshot.fullCallbackP99DeadlineUtilizationPercent
            ))
        }
        guard let offlineAB, let offlineBankCost,
              let bankPeak = offlineBankCost.result(.correctionWithPeakEstimator) else {
            failures.append(L("缺少 Bank Cost 或 Scalar ↔ vDSP A/B 報告", "Missing Bank Cost or Scalar ↔ vDSP A/B report"))
            return failures
        }
        if offlineAB.callbackFrames != snapshot.lastFrameCount
            || offlineBankCost.callbackFrames != snapshot.lastFrameCount {
            failures.append(L("實際回呼 \(snapshot.lastFrameCount) frames，Bank Cost \(offlineBankCost.callbackFrames)／A/B \(offlineAB.callbackFrames) frames", "Actual callback is \(snapshot.lastFrameCount) frames, vs. Bank Cost \(offlineBankCost.callbackFrames) / A/B \(offlineAB.callbackFrames) frames"))
        }
        if abs(offlineAB.sampleRate - snapshot.sampleRate) >= 0.5
            || abs(offlineBankCost.sampleRate - snapshot.sampleRate) >= 0.5
            || offlineAB.tapCount != offlineBankCost.tapCount
            || offlineAB.partitionSize != offlineBankCost.partitionSize {
            failures.append(L("離線報告的取樣率、taps 或 partition 不相符", "Offline report sample rate, taps, or partition size do not match"))
        }
        if bankPeak.simulatedDeadlineMissCount > 0 {
            failures.append(L("Bank Cost 模擬超時 \(bankPeak.simulatedDeadlineMissCount) 次", "Bank Cost simulated \(bankPeak.simulatedDeadlineMissCount) deadline miss(es)"))
        }
        if bankPeak.p99DeadlineUtilizationPercent >= 80 {
            failures.append(String(
                format: L("Bank Cost P99 %.1f%%，須低於 80%%", "Bank Cost P99 is %.1f%%, must be below 80%%"),
                bankPeak.p99DeadlineUtilizationPercent
            ))
        }
        if !offlineAB.numericalTolerancePassed { failures.append(L("Scalar ↔ vDSP A/B 數值誤差超標", "Scalar ↔ vDSP A/B numerical error exceeds tolerance")) }
        return failures
    }

    public func makeAndSave(
        snapshot: FIRShadowIOProcProbeSnapshot,
        appVersion: String,
        appBuild: String,
        outputDeviceUIDs: [String],
        offlineAB: FIRComplexMACABReport?,
        offlineBankCost: FIRBankRealtimeCostReport?,
        requestedBufferFrames: Int? = nil
    ) throws -> (evidence: FIRAdmissionEvidence, fileURL: URL) {
        let bankPeak = offlineBankCost?.result(.correctionWithPeakEstimator)
        let failures = Self.admissionFailures(snapshot: snapshot, offlineAB: offlineAB,
                                              offlineBankCost: offlineBankCost)
        var evidence = FIRAdmissionEvidence(
            schemaVersion: 11,
            id: UUID(),
            createdAt: Date(),
            appVersion: appVersion,
            appBuild: appBuild,
            outputDeviceUIDs: outputDeviceUIDs,
            sampleRate: snapshot.sampleRate,
            callbackFrames: snapshot.lastFrameCount,
            backend: snapshot.backend,
            targetCallbackCount: snapshot.targetCallbackCount,
            completedCallbackCount: snapshot.completedCallbackCount,
            probeP99Microseconds: snapshot.probeP99Microseconds,
            fullCallbackP99Microseconds: snapshot.fullCallbackP99Microseconds,
            fullCallbackP99DeadlineUtilizationPercent:
                snapshot.fullCallbackP99DeadlineUtilizationPercent,
            deadlineMissCount: snapshot.deadlineMissCount,
            nonFiniteSampleCount: snapshot.nonFiniteSampleCount,
            offlineResidualRMS: offlineAB?.residualRMS,
            offlineMaximumResidual: offlineAB?.maximumResidual,
            qualifiedLaneCount: offlineBankCost?.laneCount ?? 0,
            qualifiedTapCount: offlineBankCost?.tapCount ?? 0,
            qualifiedPartitionSize: offlineBankCost?.partitionSize ?? 0,
            bankP99DeadlineUtilizationPercent:
                bankPeak?.p99DeadlineUtilizationPercent ?? 0,
            bankSimulatedDeadlineMissCount:
                bankPeak?.simulatedDeadlineMissCount ?? 0,
            admitted: snapshot.passed && failures.isEmpty,
            integritySHA256: "",
            requestedBufferFrames: requestedBufferFrames
        )
        let checksumPayload = try Self.encoder.encode(evidence)
        evidence.integritySHA256 = SHA256.hash(data: checksumPayload)
            .map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let filename = "admission-\(evidence.createdAt.timeIntervalSince1970)-\(evidence.id.uuidString).json"
        let url = directoryURL.appendingPathComponent(filename)
        try Self.encoder.encode(evidence).write(to: url, options: .atomic)
        return (evidence, url)
    }

    public func verify(_ evidence: FIRAdmissionEvidence) -> Bool {
        var payload = evidence
        let expected = payload.integritySHA256
        payload.integritySHA256 = ""
        guard let data = try? Self.encoder.encode(payload) else { return false }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return !expected.isEmpty && expected == actual
    }

    public func latestCompatible(
        sampleRate: Double,
        callbackFrames: Int,
        outputDeviceUIDs: [String],
        laneCount: Int,
        tapCount: Int,
        partitionSize: Int,
        observedCallbackFrames: Int? = nil
    ) -> (evidence: FIRAdmissionEvidence, fileURL: URL)? {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return urls.compactMap { url -> (FIRAdmissionEvidence, URL)? in
            guard url.pathExtension.lowercased() == "json",
                  let data = try? Data(contentsOf: url),
                  let evidence = try? Self.decoder.decode(FIRAdmissionEvidence.self, from: data),
                  verify(evidence),
                  evidence.schemaVersion == 11,
                  evidence.admitted,
                  evidence.backend == .scalar,
                  abs(evidence.sampleRate - sampleRate) < 0.5,
                  evidence.qualifiedRequestedBufferFrames == callbackFrames,
                  observedCallbackFrames.map({ evidence.callbackFrames == $0 }) ?? true,
                  evidence.outputDeviceUIDs == outputDeviceUIDs,
                  evidence.qualifiedLaneCount == laneCount,
                  evidence.qualifiedTapCount == tapCount,
                  evidence.qualifiedPartitionSize == partitionSize else { return nil }
            return (evidence, url)
        }
        .max(by: { $0.0.createdAt < $1.0.createdAt })
        .map { (evidence: $0.0, fileURL: $0.1) }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
