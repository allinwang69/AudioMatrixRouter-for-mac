import AudioMatrixDSP
import Foundation

public struct ProgramRecordingPlan: Codable, Equatable, Sendable {
    public let id: UUID
    public let requestedSeconds: Double
    public let outputSampleRate: Double
    public let microphoneSampleRate: Double
    public let outputs: [Int]
    public let microphoneUID: String
    public let microphoneChannel: Int
    public let startedAt: Date
    public let startedHostTime: UInt64
    public init(id: UUID = UUID(), requestedSeconds: Double, outputSampleRate: Double,
                microphoneSampleRate: Double, outputs: [Int], microphoneUID: String,
                microphoneChannel: Int, startedAt: Date = Date(), startedHostTime: UInt64) {
        self.id = id; self.requestedSeconds = requestedSeconds; self.outputSampleRate = outputSampleRate
        self.microphoneSampleRate = microphoneSampleRate; self.outputs = outputs
        self.microphoneUID = microphoneUID; self.microphoneChannel = microphoneChannel
        self.startedAt = startedAt; self.startedHostTime = startedHostTime
    }
}

public struct ProgramRecordingDiagnostics: Codable, Equatable, Sendable {
    public let outputFrames: Int
    public let microphoneFrames: Int
    public let outputCapacity: Int
    public let microphoneCapacity: Int
    public let hardwareOutputMask: UInt32
    public let missingBuffers: UInt64
    public let renderErrors: UInt64
    public let oversizeCallbacks: UInt64
    public let timeMarkOverflows: UInt64
    public let outputNonFinite: UInt64
    public let microphoneNonFinite: UInt64
    public let stopRequested: Bool
    public let detached: Bool
    public let microphoneStopped: Bool
    public var isReady: Bool { detached && microphoneStopped }
    public var isFull: Bool { outputFrames == outputCapacity && microphoneFrames == microphoneCapacity }
    public init(_ raw: AMRProgramRecordingDiagnostics) {
        outputFrames = Int(raw.outputFrames); microphoneFrames = Int(raw.microphoneFrames)
        outputCapacity = Int(raw.outputCapacityFrames); microphoneCapacity = Int(raw.microphoneCapacityFrames)
        hardwareOutputMask = raw.hardwareOutputMask; missingBuffers = raw.missingBufferCount
        renderErrors = raw.renderErrorCount; oversizeCallbacks = raw.oversizeCallbackCount
        timeMarkOverflows = raw.timeMarkOverflowCount; outputNonFinite = raw.outputNonFiniteCount
        microphoneNonFinite = raw.microphoneNonFiniteCount; stopRequested = raw.stopRequested
        detached = raw.detached; microphoneStopped = raw.microphoneStopped
    }
}
public struct ProgramRecordingTimeMark: Codable, Equatable, Sendable {
    public let frameIndex: UInt64
    public let hostTime: UInt64
    public let sampleTime: Double
    public let frameCount: UInt32
    public let timestampFlags: UInt32
    public var hasDeviceHostTime: Bool { timestampFlags & 2 != 0 }
    public init(frameIndex: UInt64, hostTime: UInt64, sampleTime: Double, frameCount: UInt32, timestampFlags: UInt32) {
        self.frameIndex = frameIndex; self.hostTime = hostTime; self.sampleTime = sampleTime
        self.frameCount = frameCount; self.timestampFlags = timestampFlags
    }
    init(_ raw: AMRProgramTimeMark) {
        self.init(frameIndex: raw.frameIndex, hostTime: raw.hostTime, sampleTime: raw.sampleTime,
                  frameCount: raw.frameCount, timestampFlags: raw.timestampFlags)
    }
}
public struct ProgramRecordingSnapshot: Sendable {
    public let plan: ProgramRecordingPlan
    public let diagnostics: ProgramRecordingDiagnostics
    public let outputSamples: [[Float]]
    public let microphoneSamples: [Float]
    public let outputTimeMarks: [ProgramRecordingTimeMark]
    public let microphoneTimeMarks: [ProgramRecordingTimeMark]
    public init(plan: ProgramRecordingPlan, diagnostics: ProgramRecordingDiagnostics,
                outputSamples: [[Float]], microphoneSamples: [Float],
                outputTimeMarks: [ProgramRecordingTimeMark], microphoneTimeMarks: [ProgramRecordingTimeMark]) {
        self.plan = plan; self.diagnostics = diagnostics; self.outputSamples = outputSamples
        self.microphoneSamples = microphoneSamples; self.outputTimeMarks = outputTimeMarks
        self.microphoneTimeMarks = microphoneTimeMarks
    }
}

/// Owns a retained C buffer only after both realtime writers have stopped.
/// Array copying and analysis can therefore run off the UI/audio threads.
public final class ProgramRecordingBuffer: @unchecked Sendable {
    private let handle: OpaquePointer
    public let plan: ProgramRecordingPlan
    init(handle: OpaquePointer, plan: ProgramRecordingPlan) {
        self.handle = handle; self.plan = plan; AMRProgramRecorderRetain(handle)
    }
    deinit { AMRProgramRecorderRelease(handle) }
    public func snapshot() throws -> ProgramRecordingSnapshot {
        var raw = AMRProgramRecordingDiagnostics(); AMRProgramRecorderGetDiagnostics(handle, &raw)
        let diagnostics = ProgramRecordingDiagnostics(raw)
        guard diagnostics.isReady else {
            throw ProgramRecordingError(L("錄音尚未停止，無法讀取緩衝。", "Recording has not stopped yet; buffer cannot be read."))
        }
        var outputs: [[Float]] = []
        for channel in 0..<Int(raw.outputChannelCount) {
            var samples = Array(repeating: Float.zero, count: diagnostics.outputFrames)
            if !samples.isEmpty {
                let copied = samples.withUnsafeMutableBufferPointer {
                    AMRProgramRecorderCopyOutput(handle, UInt32(channel), $0.baseAddress!, UInt32($0.count))
                }
                guard copied == samples.count else {
                    throw ProgramRecordingError(L("數位輸出錄音複製不完整。", "Digital output recording copy incomplete."))
                }
            }
            outputs.append(samples)
        }
        var microphone = Array(repeating: Float.zero, count: diagnostics.microphoneFrames)
        if !microphone.isEmpty {
            let copied = microphone.withUnsafeMutableBufferPointer {
                AMRProgramRecorderCopyMicrophone(handle, $0.baseAddress!, UInt32($0.count))
            }
            guard copied == microphone.count else {
                throw ProgramRecordingError(L("麥克風錄音複製不完整。", "Microphone recording copy incomplete."))
            }
        }
        func marks(microphone: Bool, count: Int) -> [ProgramRecordingTimeMark] {
            guard count > 0 else { return [] }
            var rawMarks = Array(repeating: AMRProgramTimeMark(), count: count)
            let copied = rawMarks.withUnsafeMutableBufferPointer {
                AMRProgramRecorderCopyTimeMarks(handle, microphone, $0.baseAddress!, UInt32($0.count))
            }
            return rawMarks.prefix(Int(copied)).map(ProgramRecordingTimeMark.init)
        }
        return .init(plan: plan, diagnostics: diagnostics, outputSamples: outputs, microphoneSamples: microphone,
            outputTimeMarks: marks(microphone: false, count: Int(raw.outputTimeMarkCount)),
            microphoneTimeMarks: marks(microphone: true, count: Int(raw.microphoneTimeMarkCount)))
    }
}

public struct ProgramRecordingError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
