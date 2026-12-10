import Foundation

public enum CalibrationAssetKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case microphoneCalibration
    case rewMeasurementText
    case impulseResponse
    case rewFilterSettings
    case rewProject
    case firCoefficients
    case rawSweepExcitation
    case rawMicrophoneCapture
    case rawImpulseResponse

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .microphoneCalibration: return "Microphone Calibration"
        case .rewMeasurementText: return L("頻率響應 TXT / CSV", "Frequency Response TXT / CSV")
        case .impulseResponse: return "Impulse WAV / AIFF / TXT"
        case .rewFilterSettings: return "REW Filter Settings"
        case .rewProject: return "REW Project (.mdat)"
        case .firCoefficients: return "FIR Coefficients (.amfir)"
        case .rawSweepExcitation: return "Raw ESS Excitation"
        case .rawMicrophoneCapture: return "Raw Microphone Capture"
        case .rawImpulseResponse: return "Raw Impulse Response"
        }
    }
}

public enum CalibrationMicrophoneOrientation: String, Codable, CaseIterable, Identifiable, Sendable {
    case onAxis
    case ninetyDegrees

    public var id: String { rawValue }
    public var title: String { self == .onAxis ? L("0°／指向喇叭", "0° / Aimed at Speaker") : L("90°／指向天花板", "90° / Aimed at Ceiling") }
    public var shortTitle: String { self == .onAxis ? "Regular 0°" : "90-degree" }
}

public enum CalibrationChannelRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case unassigned
    case frontLeft
    case frontRight
    case center
    case frontWideLeft
    case frontWideRight
    case surroundLeft
    case surroundRight
    case rearLeft
    case rearRight
    case topFrontLeft
    case topFrontRight
    case topMiddleLeft
    case topMiddleRight
    case topRearLeft
    case topRearRight
    case lfe
    case subwoofer
    case fullRangeOther

    public var id: String { rawValue }
    public var shortLabel: String {
        switch self {
        case .unassigned: return L("未指定", "Unassigned")
        case .frontLeft: return "L"
        case .frontRight: return "R"
        case .center: return "C"
        case .frontWideLeft: return "Lw"
        case .frontWideRight: return "Rw"
        case .surroundLeft: return "Ls"
        case .surroundRight: return "Rs"
        case .rearLeft: return "Lrs"
        case .rearRight: return "Rrs"
        case .topFrontLeft: return "Ltf"
        case .topFrontRight: return "Rtf"
        case .topMiddleLeft: return "Ltm"
        case .topMiddleRight: return "Rtm"
        case .topRearLeft: return "Ltr"
        case .topRearRight: return "Rtr"
        case .lfe: return "LFE"
        case .subwoofer: return "SUB"
        case .fullRangeOther: return "Other"
        }
    }

    public var title: String {
        switch self {
        case .unassigned: return L("未指定", "Unassigned")
        case .frontLeft: return "Front Left (L)"
        case .frontRight: return "Front Right (R)"
        case .center: return "Center (C)"
        case .frontWideLeft: return "Front Wide Left (Lw)"
        case .frontWideRight: return "Front Wide Right (Rw)"
        case .surroundLeft: return "Surround Left (Ls)"
        case .surroundRight: return "Surround Right (Rs)"
        case .rearLeft: return "Rear Surround Left (Lrs)"
        case .rearRight: return "Rear Surround Right (Rrs)"
        case .topFrontLeft: return "Top Front Left (Ltf)"
        case .topFrontRight: return "Top Front Right (Rtf)"
        case .topMiddleLeft: return "Top Middle Left (Ltm)"
        case .topMiddleRight: return "Top Middle Right (Rtm)"
        case .topRearLeft: return "Top Rear Left (Ltr)"
        case .topRearRight: return "Top Rear Right (Rtr)"
        case .lfe: return "LFE content bus (.1)"
        case .subwoofer: return "Physical Subwoofer"
        case .fullRangeOther: return L("其他全頻聲道", "Other Full-Range Channel")
        }
    }

    public var isLowFrequency: Bool { self == .lfe || self == .subwoofer }

    public func measurementSweepBand(sampleRate: Double) -> CalibrationMeasurementSweepBand {
        let nyquistLimit = max(20, sampleRate * 0.40)
        switch self {
        case .lfe:
            // LFE is a content bus whose useful measurement band ends at 120 Hz.
            return .init(startFrequencyHz: 20, endFrequencyHz: min(120, nyquistLimit))
        case .subwoofer:
            // A physical subwoofer may be evaluated somewhat beyond its crossover region.
            return .init(startFrequencyHz: 15, endFrequencyHz: min(200, nyquistLimit))
        default:
            return .init(startFrequencyHz: 20, endFrequencyHz: min(20_000, nyquistLimit))
        }
    }
}

/// Fixed safety and repeatability settings for the dedicated LFE/SUB workflow.
/// Keeping these in Core makes the UI and executable fixtures share one policy.
public enum LowFrequencyCalibrationPolicy {
    public static let levelToneFrequencyHz = 63.0
    public static let wakeDurationSeconds = 2.0
    public static let postWakeQuietSeconds = 1.0
    public static let backgroundMeasurementSeconds = 1.0
    public static let signalSettleSeconds = 1.0
    public static let signalMeasurementSeconds = 2.5
    public static let sweepDurationSeconds = 4.0
    public static let sweepPreRollSeconds = 2.0
    public static let sweepTailSeconds = 2.0
    public static let pilotLevelDBFS = -24.0
    public static let retryCount = 1

    public static func shouldRetry(failedAttemptIndex: Int, permanentFailure: Bool) -> Bool {
        !permanentFailure && failedAttemptIndex >= 0 && failedAttemptIndex < retryCount
    }
}

public enum CalibrationMeasurementBufferSizing {
    public static let capacitySeconds = 10.0
    public static let maximumFrameCount = 4_194_304

    public static func capacityFrameCount(sampleRate: Double) -> Int {
        guard sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 384_000 else { return 0 }
        return min(maximumFrameCount, Int((sampleRate * capacitySeconds).rounded(.up)))
    }

    public static func requiredFrameCount(
        excitationFrameCount: Int,
        preRollFrameCount: Int,
        tailFrameCount: Int
    ) -> Int? {
        guard excitationFrameCount > 0,
              preRollFrameCount >= 0,
              tailFrameCount >= 0,
              excitationFrameCount <= Int.max - preRollFrameCount,
              excitationFrameCount + preRollFrameCount <= Int.max - tailFrameCount else {
            return nil
        }
        return excitationFrameCount + preRollFrameCount + tailFrameCount
    }
}

public enum CalibrationAutomaticMeasurementPath: Equatable, Sendable {
    case standardFullRange
    case dedicatedLowFrequency
}

public extension CalibrationChannelRole {
    var automaticMeasurementPath: CalibrationAutomaticMeasurementPath {
        isLowFrequency ? .dedicatedLowFrequency : .standardFullRange
    }
}

public struct CalibrationMeasurementSweepBand: Equatable, Sendable {
    public var startFrequencyHz: Double
    public var endFrequencyHz: Double

    public init(startFrequencyHz: Double, endFrequencyHz: Double) {
        let lower = max(10, startFrequencyHz.isFinite ? startFrequencyHz : 20)
        let upper = endFrequencyHz.isFinite ? endFrequencyHz : lower * 2
        self.startFrequencyHz = lower
        self.endFrequencyHz = max(lower * 1.01, upper)
    }

    public var displayLabel: String {
        "\(Int(startFrequencyHz.rounded()))–\(Int(endFrequencyHz.rounded())) Hz"
    }
}

public enum CalibrationFilterKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case peaking
    case lowShelf
    case highShelf
    case lowPass
    case highPass
    case allPass

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .peaking: return "PK"
        case .lowShelf: return "Low Shelf"
        case .highShelf: return "High Shelf"
        case .lowPass: return "Low Pass"
        case .highPass: return "High Pass"
        case .allPass: return "All Pass"
        }
    }
}

public struct CalibrationEndpointID: Codable, Hashable, Identifiable, Sendable {
    public var deviceUID: String
    public var channel: Int
    public var sampleRate: Double

    public var id: String {
        "\(deviceUID)#\(channel)@\(Int(sampleRate.rounded()))"
    }

    public init(deviceUID: String, channel: Int, sampleRate: Double) {
        self.deviceUID = deviceUID
        self.channel = max(1, channel)
        self.sampleRate = sampleRate
    }
}

public struct CalibrationFilter: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: CalibrationFilterKind
    public var isEnabled: Bool
    public var frequencyHz: Double
    public var gainDB: Double
    public var q: Double

    public init(
        id: UUID = UUID(),
        kind: CalibrationFilterKind = .peaking,
        isEnabled: Bool = true,
        frequencyHz: Double = 100,
        gainDB: Double = 0,
        q: Double = 1
    ) {
        self.id = id
        self.kind = kind
        self.isEnabled = isEnabled
        self.frequencyHz = frequencyHz
        self.gainDB = gainDB
        self.q = q
    }
}

public struct CalibrationFrequencyPoint: Codable, Equatable, Identifiable, Sendable {
    public var frequencyHz: Double
    public var magnitudeDB: Double
    public var phaseDegrees: Double

    public var id: Double { frequencyHz }

    public init(frequencyHz: Double, magnitudeDB: Double, phaseDegrees: Double) {
        self.frequencyHz = frequencyHz
        self.magnitudeDB = magnitudeDB
        self.phaseDegrees = phaseDegrees
    }
}

public struct CalibrationChannel: Codable, Equatable, Identifiable, Sendable {
    public var endpoint: CalibrationEndpointID
    public var physicalSpeakerID: PhysicalSpeakerID?
    public var deviceName: String
    public var channelName: String
    public var role: CalibrationChannelRole?
    public var isIncluded: Bool
    public var inclusionIsManual: Bool?
    public var measuredLevelDBSPL: Double?
    public var automaticRelativeLevelDBFS: Double?
    public var automaticMeasurementAt: Date?
    public var levelTrimDB: Double
    public var lowFrequencyLevelAlignment: LowFrequencyLevelAlignment?
    public var lfeInBandAlignment: LFEInBandCalibration.Report?
    public var effectiveLowFrequencyAlignmentDB: Double? {
        lfeInBandAlignment?.recommendedTrimDB ?? lowFrequencyLevelAlignment?.attenuationDB
    }
    public var delayMilliseconds: Double
    public var invertPolarity: Bool
    public var phaseAlignmentEnabled: Bool?
    public var phaseReferenceFrequencyHz: Double?
    public var phaseLagDegrees: Double?
    public var automaticArrivalMilliseconds: Double?
    public var automaticImpulsePositive: Bool?
    public var automaticTimingConfidence: Double?
    public var automaticTimingAt: Date?
    /// A neutral reset is not an acoustically verified timing calibration.
    public var timingCorrectionResetAt: Date?
    /// Persist the selected ESS source and distinguish imported evidence from
    /// legacy summaries that have no session provenance. Optional for migration.
    public var essMeasurementSourceSessionID: MeasurementSessionID?
    public var essMeasurementSourceIsManual: Bool?
    public var automaticESSMeasurementSessionID: MeasurementSessionID?
    public var frequencyResponse: [CalibrationFrequencyPoint]?
    public var filters: [CalibrationFilter]
    public var notes: String

    public var id: String { endpoint.id }

    public init(
        endpoint: CalibrationEndpointID,
        physicalSpeakerID: PhysicalSpeakerID? = nil,
        deviceName: String,
        channelName: String,
        role: CalibrationChannelRole? = nil,
        isIncluded: Bool = true,
        inclusionIsManual: Bool? = nil,
        measuredLevelDBSPL: Double? = nil,
        automaticRelativeLevelDBFS: Double? = nil,
        automaticMeasurementAt: Date? = nil,
        levelTrimDB: Double = 0,
        delayMilliseconds: Double = 0,
        invertPolarity: Bool = false,
        phaseAlignmentEnabled: Bool? = nil,
        phaseReferenceFrequencyHz: Double? = nil,
        phaseLagDegrees: Double? = nil,
        automaticArrivalMilliseconds: Double? = nil,
        automaticImpulsePositive: Bool? = nil,
        automaticTimingConfidence: Double? = nil,
        automaticTimingAt: Date? = nil,
        timingCorrectionResetAt: Date? = nil,
        essMeasurementSourceSessionID: MeasurementSessionID? = nil,
        essMeasurementSourceIsManual: Bool? = nil,
        automaticESSMeasurementSessionID: MeasurementSessionID? = nil,
        frequencyResponse: [CalibrationFrequencyPoint]? = nil,
        filters: [CalibrationFilter] = [],
        notes: String = ""
    ) {
        self.endpoint = endpoint
        self.physicalSpeakerID = physicalSpeakerID
        self.deviceName = deviceName
        self.channelName = channelName
        self.role = role
        self.isIncluded = isIncluded
        self.inclusionIsManual = inclusionIsManual
        self.measuredLevelDBSPL = measuredLevelDBSPL
        self.automaticRelativeLevelDBFS = automaticRelativeLevelDBFS
        self.automaticMeasurementAt = automaticMeasurementAt
        self.levelTrimDB = levelTrimDB
        self.delayMilliseconds = delayMilliseconds
        self.invertPolarity = invertPolarity
        self.phaseAlignmentEnabled = phaseAlignmentEnabled
        self.phaseReferenceFrequencyHz = phaseReferenceFrequencyHz
        self.phaseLagDegrees = phaseLagDegrees
        self.automaticArrivalMilliseconds = automaticArrivalMilliseconds
        self.automaticImpulsePositive = automaticImpulsePositive
        self.automaticTimingConfidence = automaticTimingConfidence
        self.automaticTimingAt = automaticTimingAt
        self.timingCorrectionResetAt = timingCorrectionResetAt
        self.essMeasurementSourceSessionID = essMeasurementSourceSessionID
        self.essMeasurementSourceIsManual = essMeasurementSourceIsManual
        self.automaticESSMeasurementSessionID = automaticESSMeasurementSessionID
        self.frequencyResponse = frequencyResponse
        self.filters = filters
        self.notes = notes
    }

    public mutating func normalize() {
        levelTrimDB = min(0, max(-48, levelTrimDB.isFinite ? levelTrimDB : 0))
        if let match = lowFrequencyLevelAlignment,
           role?.isLowFrequency != true || !match.canApply || match.pair.lowChannelID != id {
            lowFrequencyLevelAlignment = nil
        }
        if let match = lfeInBandAlignment, role != .lfe || !match.canApply || match.lowChannelID != id {
            lfeInBandAlignment = nil
        }
        delayMilliseconds = min(100, max(0, delayMilliseconds.isFinite ? delayMilliseconds : 0))
        if let phaseReferenceFrequencyHz {
            self.phaseReferenceFrequencyHz = min(
                20_000,
                max(10, phaseReferenceFrequencyHz.isFinite ? phaseReferenceFrequencyHz : 80)
            )
        }
        if let phaseLagDegrees {
            self.phaseLagDegrees = min(179, max(0, phaseLagDegrees.isFinite ? phaseLagDegrees : 0))
        }
        if let automaticArrivalMilliseconds, !automaticArrivalMilliseconds.isFinite {
            self.automaticArrivalMilliseconds = nil
        }
        if let automaticTimingConfidence {
            self.automaticTimingConfidence = min(
                1,
                max(0, automaticTimingConfidence.isFinite ? automaticTimingConfidence : 0)
            )
        }
        if var frequencyResponse {
            frequencyResponse = Array(frequencyResponse.filter {
                $0.frequencyHz.isFinite && $0.frequencyHz > 0
                    && $0.magnitudeDB.isFinite && $0.phaseDegrees.isFinite
            }.prefix(512))
            self.frequencyResponse = frequencyResponse.isEmpty ? nil : frequencyResponse
        }
        if let measuredLevelDBSPL, !measuredLevelDBSPL.isFinite {
            self.measuredLevelDBSPL = nil
        }
        if let automaticRelativeLevelDBFS, !automaticRelativeLevelDBFS.isFinite {
            self.automaticRelativeLevelDBFS = nil
        }
        for index in filters.indices {
            filters[index].frequencyHz = min(40_000, max(1, filters[index].frequencyHz))
            filters[index].gainDB = min(12, max(-24, filters[index].gainDB))
            filters[index].q = min(50, max(0.05, filters[index].q))
        }
    }
}

public struct CalibrationAsset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: CalibrationAssetKind
    public var displayName: String
    public var storedFilename: String
    public var endpointID: String?
    public var importedAt: Date
    public var notes: String

    public init(
        id: UUID = UUID(),
        kind: CalibrationAssetKind,
        displayName: String,
        storedFilename: String,
        endpointID: String? = nil,
        importedAt: Date = Date(),
        notes: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.storedFilename = storedFilename
        self.endpointID = endpointID
        self.importedAt = importedAt
        self.notes = notes
    }
}

public struct CalibrationProfile: Codable, Equatable, Identifiable, Sendable {
    public var automaticTrialUndo: AutomaticCalibrationUndo? = nil
    public var commonTimingPlan: CommonTimingPlan?
    public var commonTimingCaptureBatch: CommonTimingCaptureBatch?
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var modifiedAt: Date
    public var measurementMicrophone: String
    public var microphoneCalibrationFilename: String
    public var measurementInputDeviceUID: String?
    public var microphoneOrientation: CalibrationMicrophoneOrientation?
    public var regularCalibrationAssetID: UUID?
    public var ninetyDegreeCalibrationAssetID: UUID?
    public var listeningPosition: String
    public var measurementPositionID: MeasurementPositionID?
    public var targetLevelDBSPL: Double
    public var lowFrequencyLevelProbeAttenuationDB: Double?
    public var effectiveLowFrequencyLevelProbeAttenuationDB: Double {
        guard let value = lowFrequencyLevelProbeAttenuationDB,
              LowFrequencyLevelAlignment.baseRange.contains(value) else {
            return LowFrequencyLevelAlignment.defaultProbeAttenuationDB
        }
        return value
    }
    public var rewAPIBaseURL: String
    public var playbackDSPEnabled: Bool?
    public var channels: [CalibrationChannel]
    public var assets: [CalibrationAsset]
    public var notes: String

    public init(
        id: UUID = UUID(),
        name: String = L("主要聆聽位置", "Main Listening Position"),
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        measurementMicrophone: String = "",
        microphoneCalibrationFilename: String = "",
        measurementInputDeviceUID: String? = nil,
        microphoneOrientation: CalibrationMicrophoneOrientation? = nil,
        regularCalibrationAssetID: UUID? = nil,
        ninetyDegreeCalibrationAssetID: UUID? = nil,
        listeningPosition: String = "Main",
        measurementPositionID: MeasurementPositionID? = nil,
        targetLevelDBSPL: Double = 75,
        rewAPIBaseURL: String = "http://localhost:4735",
        playbackDSPEnabled: Bool? = nil,
        channels: [CalibrationChannel] = [],
        assets: [CalibrationAsset] = [],
        notes: String = ""
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.measurementMicrophone = measurementMicrophone
        self.microphoneCalibrationFilename = microphoneCalibrationFilename
        self.measurementInputDeviceUID = measurementInputDeviceUID
        self.microphoneOrientation = microphoneOrientation
        self.regularCalibrationAssetID = regularCalibrationAssetID
        self.ninetyDegreeCalibrationAssetID = ninetyDegreeCalibrationAssetID
        self.listeningPosition = listeningPosition
        self.measurementPositionID = measurementPositionID
        self.targetLevelDBSPL = targetLevelDBSPL
        self.rewAPIBaseURL = rewAPIBaseURL
        self.playbackDSPEnabled = playbackDSPEnabled
        self.channels = channels
        self.assets = assets
        self.notes = notes
    }

    public mutating func normalize() {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = L("未命名校準", "Untitled Calibration") }
        targetLevelDBSPL = min(100, max(50, targetLevelDBSPL.isFinite ? targetLevelDBSPL : 75))
        var seen = Set<String>()
        channels = channels.filter { seen.insert($0.id).inserted }
        for index in channels.indices { channels[index].normalize() }
    }
}

public struct CalibrationWorkspace: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var activeProfileID: UUID
    public var profiles: [CalibrationProfile]
    public var physicalSpeakers: [PhysicalSpeaker]
    public var measurementPositions: [MeasurementPosition]
    public var measurementSessions: [MeasurementProvenance]
    public var firFilters: [FIRFilterProvenance]
    public var multiPositionCaptureCampaigns: [MultiPositionCaptureCampaign]
    public var measurementWorkbenchGroups: [MeasurementWorkbenchGroup]

    public init(
        schemaVersion: Int = 8,
        activeProfileID: UUID? = nil,
        profiles: [CalibrationProfile] = [],
        physicalSpeakers: [PhysicalSpeaker] = [],
        measurementPositions: [MeasurementPosition] = [],
        measurementSessions: [MeasurementProvenance] = [],
        firFilters: [FIRFilterProvenance] = [],
        multiPositionCaptureCampaigns: [MultiPositionCaptureCampaign] = [],
        measurementWorkbenchGroups: [MeasurementWorkbenchGroup] = []
    ) {
        var values = profiles
        if values.isEmpty { values = [CalibrationProfile()] }
        self.schemaVersion = schemaVersion
        self.activeProfileID = activeProfileID ?? values[0].id
        self.profiles = values
        self.physicalSpeakers = physicalSpeakers
        self.measurementPositions = measurementPositions
        self.measurementSessions = measurementSessions
        self.firFilters = firFilters
        self.multiPositionCaptureCampaigns = multiPositionCaptureCampaigns
        self.measurementWorkbenchGroups = measurementWorkbenchGroups
        normalize()
    }

    public mutating func normalize() {
        if profiles.isEmpty { profiles = [CalibrationProfile()] }
        var seen = Set<UUID>()
        profiles = profiles.filter { seen.insert($0.id).inserted }
        for index in profiles.indices { profiles[index].normalize() }
        var seenSpeakers = Set<PhysicalSpeakerID>()
        physicalSpeakers = physicalSpeakers.filter { seenSpeakers.insert($0.id).inserted }
        for index in physicalSpeakers.indices { physicalSpeakers[index].normalize() }
        var seenPositions = Set<MeasurementPositionID>()
        measurementPositions = measurementPositions.filter { seenPositions.insert($0.id).inserted }
        for index in measurementPositions.indices { measurementPositions[index].normalize() }
        var seenSessions = Set<MeasurementSessionID>()
        measurementSessions = measurementSessions.filter { seenSessions.insert($0.id).inserted }
        for index in measurementSessions.indices { measurementSessions[index].normalize() }
        var seenFilters = Set<FIRFilterID>()
        firFilters = firFilters.filter { seenFilters.insert($0.id).inserted }
        for index in firFilters.indices { firFilters[index].normalize() }
        var seenCampaigns = Set<UUID>()
        multiPositionCaptureCampaigns = multiPositionCaptureCampaigns.filter {
            seenCampaigns.insert($0.id).inserted
        }
        for index in multiPositionCaptureCampaigns.indices {
            multiPositionCaptureCampaigns[index].normalize()
        }

        ensureStableIdentityRecords()
        schemaVersion = 8
        if !profiles.contains(where: { $0.id == activeProfileID }) {
            activeProfileID = profiles[0].id
        }
    }

    /// Schema 1–3 identified outputs only by endpoint + sample rate. This
    /// idempotent migration creates stable speaker and position records while
    /// leaving the legacy per-rate channel measurements intact.
    private mutating func ensureStableIdentityRecords() {
        for profileIndex in profiles.indices {
            if profiles[profileIndex].measurementPositionID == nil {
                let positionID = MeasurementPositionID.legacy(profileID: profiles[profileIndex].id)
                profiles[profileIndex].measurementPositionID = positionID
                if !measurementPositions.contains(where: { $0.id == positionID }) {
                    measurementPositions.append(.init(
                        id: positionID,
                        name: profiles[profileIndex].listeningPosition,
                        kind: .mainListeningPosition
                    ))
                }
            }
            for channelIndex in profiles[profileIndex].channels.indices {
                let channel = profiles[profileIndex].channels[channelIndex]
                let speakerID = channel.physicalSpeakerID
                    ?? .legacy(deviceUID: channel.endpoint.deviceUID, channel: channel.endpoint.channel)
                profiles[profileIndex].channels[channelIndex].physicalSpeakerID = speakerID
                if !physicalSpeakers.contains(where: { $0.id == speakerID }) {
                    physicalSpeakers.append(.init(
                        id: speakerID,
                        name: "\(channel.deviceName) · \(channel.channelName)",
                        endpointBinding: .init(
                            deviceUID: channel.endpoint.deviceUID,
                            channel: channel.endpoint.channel
                        ),
                        role: channel.role
                    ))
                }
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case activeProfileID
        case profiles
        case physicalSpeakers
        case measurementPositions
        case measurementSessions
        case firFilters
        case multiPositionCaptureCampaigns
        case measurementWorkbenchGroups
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        profiles = try values.decodeIfPresent([CalibrationProfile].self, forKey: .profiles) ?? []
        if profiles.isEmpty { profiles = [CalibrationProfile()] }
        activeProfileID = try values.decodeIfPresent(UUID.self, forKey: .activeProfileID) ?? profiles[0].id
        physicalSpeakers = try values.decodeIfPresent([PhysicalSpeaker].self, forKey: .physicalSpeakers) ?? []
        measurementPositions = try values.decodeIfPresent(
            [MeasurementPosition].self,
            forKey: .measurementPositions
        ) ?? []
        measurementSessions = try values.decodeIfPresent(
            [MeasurementProvenance].self,
            forKey: .measurementSessions
        ) ?? []
        firFilters = try values.decodeIfPresent([FIRFilterProvenance].self, forKey: .firFilters) ?? []
        multiPositionCaptureCampaigns = try values.decodeIfPresent(
            [MultiPositionCaptureCampaign].self,
            forKey: .multiPositionCaptureCampaigns
        ) ?? []
        measurementWorkbenchGroups = try values.decodeIfPresent(
            [MeasurementWorkbenchGroup].self, forKey: .measurementWorkbenchGroups
        ) ?? []
        normalize()
    }
}
