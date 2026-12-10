import Foundation

/// Retry budgets may change, but evidence never crosses a bank/microphone/timing change.
public struct CommonTimingCaptureContext: Codable, Equatable, Sendable {
    public var profileID: UUID
    public var positionID: MeasurementPositionID
    public var microphoneUID: String
    public var microphoneAssetID: UUID
    public var orientation: CalibrationMicrophoneOrientation?
    public var sampleRate: Double
    public var bankSignature: String
    public var referenceChannelID: String
    public var channels: [CalibrationChannel]
    public var targets: [LevelCalibrationTarget]
    public var crossoverHz: Double
    public var levelDBFS: Double
    public var verificationPlanID: UUID?

    public init(profileID: UUID, positionID: MeasurementPositionID, microphoneUID: String,
                microphoneAssetID: UUID, orientation: CalibrationMicrophoneOrientation?,
                sampleRate: Double, bankSignature: String, referenceChannelID: String,
                channels: [CalibrationChannel], targets: [LevelCalibrationTarget],
                crossoverHz: Double, levelDBFS: Double, verificationPlanID: UUID?) {
        self.profileID = profileID; self.positionID = positionID
        self.microphoneUID = microphoneUID; self.microphoneAssetID = microphoneAssetID
        self.orientation = orientation; self.sampleRate = sampleRate
        self.bankSignature = bankSignature; self.referenceChannelID = referenceChannelID
        self.channels = channels; self.targets = targets; self.crossoverHz = crossoverHz
        self.levelDBFS = levelDBFS; self.verificationPlanID = verificationPlanID
    }
}

public struct CommonTimingCaptureAttempt: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var channelID: String
    public var createdAt: Date
    public var number: Int
    public var singleTakePassed: Bool
    public var detail: String
    public var metrics: [String: Double]
    public var rawAssetIDs: [UUID]
    public var preRollFrames: Int
    public var sweepStartFrame: Int
    public var sweepFrameCount: Int
    public var pilotFrameCount: Int
    public var trailingPilotStartFrame: Int

    public init(channelID: String, number: Int, preRollFrames: Int,
                program: ESSClockSynchronizedProgram, rawAssetIDs: [UUID]) {
        self.id = UUID(); self.channelID = channelID; self.createdAt = Date()
        self.number = number; self.singleTakePassed = false
        self.detail = L("Raw 已保存；等待分析。", "Raw capture saved; pending analysis."); self.metrics = [:]
        self.rawAssetIDs = rawAssetIDs; self.preRollFrames = preRollFrames
        self.sweepStartFrame = program.sweepRange.lowerBound
        self.sweepFrameCount = program.sweepRange.count
        self.pilotFrameCount = program.pilot.count
        self.trailingPilotStartFrame = program.trailingPilotRange.lowerBound
    }
}

public struct CommonTimingCaptureBatch: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var context: CommonTimingCaptureContext
    public var takes: [CommonTimingTake]
    public var attempts: [CommonTimingCaptureAttempt]
    public var attemptCounts: [String: Int]
    public var blockingReason: String?
    /// A transient reference-only failure is pending work, not a poisoned
    /// clock baseline. It never counts as an accepted acoustic take.
    public var preflightProblems: [String: String]?

    public init(context: CommonTimingCaptureContext) {
        self.id = UUID(); self.createdAt = Date(); self.context = context
        self.takes = []; self.attempts = []; self.attemptCounts = [:]
    }

    public func pair(for target: LevelCalibrationTarget) -> [CommonTimingTake] {
        takes.filter { $0.channelID == target.channelID }
    }
    public var pendingTargets: [LevelCalibrationTarget] {
        context.targets.filter { CommonTimingAlignment.pairProblem(target: $0, pair: pair(for: $0)) != nil }
    }
    public mutating func record(_ attempt: CommonTimingCaptureAttempt) {
        if let index = attempts.firstIndex(where: { $0.id == attempt.id }) {
            attempts[index] = attempt
        } else {
            attempts.append(attempt)
            attemptCounts[attempt.channelID] = attempt.number
        }
        attempts = Array(attempts.suffix(200)) // Raw assets remain in the profile.
    }
    public mutating func accept(_ take: CommonTimingTake) {
        let previous = takes.filter { $0.channelID == take.channelID }
        takes.removeAll { $0.channelID == take.channelID }
        takes.append(contentsOf: previous.suffix(1))
        takes.append(take)
    }
    public mutating func clearPair(channelID: String) {
        takes.removeAll { $0.channelID == channelID }
        preflightProblems?[channelID] = nil
    }
    public mutating func rejectPreflight(channelID: String, reason: String) {
        takes.removeAll { $0.channelID == channelID }
        if preflightProblems == nil { preflightProblems = [:] }
        preflightProblems?[channelID] = reason
    }
    public static func normalizedAttemptLimit(_ value: Int) -> Int { min(12, max(2, value)) }
}

public struct CommonTimingAnalysisFailure: Error, LocalizedError, Sendable {
    public var message: String
    public var retryable: Bool
    public var metrics: [String: Double]
    public var errorDescription: String? { message }
    public init(_ message: String, retryable: Bool = true, metrics: [String: Double] = [:]) {
        self.message = message; self.retryable = retryable
        self.metrics = metrics.filter { $0.value.isFinite }
    }
}
