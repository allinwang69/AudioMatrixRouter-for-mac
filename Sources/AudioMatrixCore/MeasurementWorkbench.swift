import Foundation

public enum MeasurementPurpose: String, Codable, CaseIterable, Identifiable, Sendable {
    case before, timing, firAfter, timingAfter, bassAfter, level, lfeInBand, loudness
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .before: return "DRC Before"
        case .timing: return L("Timing／交越", "Timing / Crossover")
        case .firAfter: return "FIR After"
        case .timingAfter: return "Timing After"
        case .bassAfter: return L("Bass 合流", "Bass Summation")
        case .level: return L("SPL／Level", "SPL / Level")
        case .lfeInBand: return L("LFE 帶內校準", "LFE In-Band Calibration")
        case .loudness: return L("響度基準", "Loudness Reference")
        }
    }
}

public enum MeasurementAttemptOutcome: String, Codable, Sendable {
    case running, usable, failed, cancelled, interrupted
}

/// A result belongs to a position, purpose and physical output. A Master
/// point is a sub-condition, never a second recording of the same ESS.
public struct MeasurementWorkbenchAttempt: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var createdAt = Date()
    public var purpose: MeasurementPurpose
    public var positionID: MeasurementPositionID
    public var channelID: String
    public var channelName: String
    public var masterDB: Double?
    public var contextSignature: String
    public var outcome: MeasurementAttemptOutcome = .running
    public var detail = L("準備量測", "Ready to measure")
    public var sessionIDs: [MeasurementSessionID] = []
    public var rawAssetIDs: [UUID]?
    public var lfeInBandReport: LFEInBandCalibration.Report?
    public var lowFrequencyLevelPair: LowFrequencyLevelPair?
    public var levelStimulusDBFS: Double?
    public var levelDBFS: Double?
    public var loudnessPoint: LoudnessMasterMeasurementPoint?
    public var bassComponent: BassAcousticComponent?
    public var bassTakes: [BassAcousticTake]?
    public var bassPlaybackReceipt: String?

    public init(purpose: MeasurementPurpose, positionID: MeasurementPositionID,
                channelID: String, channelName: String, masterDB: Double? = nil,
                contextSignature: String) {
        self.purpose = purpose; self.positionID = positionID
        self.channelID = channelID; self.channelName = channelName
        self.masterDB = masterDB; self.contextSignature = contextSignature
    }
    public func matches(purpose: MeasurementPurpose, position: MeasurementPositionID,
                        channel: String, master: Double?) -> Bool {
        self.purpose == purpose && positionID == position && channelID == channel && masterDB == master
    }
}

public struct MeasurementWorkbenchGroup: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var createdAt = Date()
    public var name: String
    public var profileID: UUID
    public var attempts: [MeasurementWorkbenchAttempt] = []
    public var timingBatchID: UUID?
    public init(name: String, profileID: UUID) { self.name = name; self.profileID = profileID }

    public func latest(purpose: MeasurementPurpose, position: MeasurementPositionID,
                       channel: String, master: Double? = nil) -> MeasurementWorkbenchAttempt? {
        attempts.last { $0.matches(purpose: purpose, position: position, channel: channel, master: master) }
    }
    public mutating func recoverInterruptedRuns() {
        for i in attempts.indices where attempts[i].outcome == .running {
            attempts[i].outcome = .interrupted
            attempts[i].detail = L("上次工作中斷；已保存資料保留，需手動補量。", "Previous run was interrupted; saved data has been preserved and requires a manual retake.")
        }
    }
}

public enum MeasurementWorkbenchEvidence {
    /// Latest failure hides an earlier usable point; different conditions
    /// are retained as history but never combined in a regression.
    public static func loudnessPoints(group: MeasurementWorkbenchGroup, position: MeasurementPositionID,
                                     channel: String, context: String) -> [LoudnessMasterMeasurementPoint] {
        var latest: [Double: MeasurementWorkbenchAttempt] = [:]
        for attempt in group.attempts where attempt.purpose == .loudness
            && attempt.positionID == position && attempt.channelID == channel {
            if let master = attempt.masterDB { latest[master] = attempt }
        }
        return latest.values.filter { $0.outcome == .usable && $0.contextSignature == context }.compactMap(\.loudnessPoint)
            .sorted { $0.routerMasterDB < $1.routerMasterDB }
    }
}
