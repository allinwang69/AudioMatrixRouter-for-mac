import Foundation

public enum MultiPositionCapturePreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case one
    case five
    case nine
    case custom

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .one: return L("1 點", "1 Point")
        case .five: return L("5 點", "5 Points")
        case .nine: return L("9 點", "9 Points")
        case .custom: return L("自訂", "Custom")
        }
    }
    public var fixedPositionCount: Int? {
        switch self {
        case .one: return 1
        case .five: return 5
        case .nine: return 9
        case .custom: return nil
        }
    }
}

/// Persistent intent for one multi-position capture campaign. Audio samples
/// remain in the existing raw asset store and are referenced by immutable
/// MeasurementProvenance records; the campaign never duplicates sample data.
public struct MultiPositionCaptureCampaign: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var profileID: UUID
    public var name: String
    public var preset: MultiPositionCapturePreset
    public var physicalSpeakerIDs: [PhysicalSpeakerID]
    public var measurementPositionIDs: [MeasurementPositionID]
    public var mainListeningPositionID: MeasurementPositionID?
    public var sampleRate: Double
    public var microphoneInputDeviceUID: String
    public var microphoneCalibrationAssetID: UUID?
    public var microphoneOrientation: CalibrationMicrophoneOrientation
    public var createdAt: Date
    public var modifiedAt: Date
    public var positionWeights: [String: Double]? = nil

    public init(
        id: UUID = UUID(),
        profileID: UUID,
        name: String = "Multi-position Capture",
        preset: MultiPositionCapturePreset = .five,
        physicalSpeakerIDs: [PhysicalSpeakerID],
        measurementPositionIDs: [MeasurementPositionID],
        mainListeningPositionID: MeasurementPositionID?,
        sampleRate: Double,
        microphoneInputDeviceUID: String,
        microphoneCalibrationAssetID: UUID?,
        microphoneOrientation: CalibrationMicrophoneOrientation,
        createdAt: Date = Date(),
        modifiedAt: Date = Date()
    ) {
        self.id = id
        self.profileID = profileID
        self.name = name
        self.preset = preset
        self.physicalSpeakerIDs = physicalSpeakerIDs
        self.measurementPositionIDs = measurementPositionIDs
        self.mainListeningPositionID = mainListeningPositionID
        self.sampleRate = sampleRate
        self.microphoneInputDeviceUID = microphoneInputDeviceUID
        self.microphoneCalibrationAssetID = microphoneCalibrationAssetID
        self.microphoneOrientation = microphoneOrientation
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        normalize()
    }

    public mutating func normalize() {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = "Multi-position Capture"
        }
        physicalSpeakerIDs = Self.uniqued(physicalSpeakerIDs)
        measurementPositionIDs = Self.uniqued(measurementPositionIDs)
        sampleRate = sampleRate.isFinite ? min(384_000, max(8_000, sampleRate)) : 48_000
        microphoneInputDeviceUID = microphoneInputDeviceUID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        positionWeights = positionWeights?.filter { entry in
            measurementPositionIDs.contains { $0.rawValue == entry.key }
                && entry.value.isFinite && (0.25...4).contains(entry.value)
        }
    }

    private static func uniqued<T: Hashable>(_ values: [T]) -> [T] {
        var seen = Set<T>()
        return values.filter { seen.insert($0).inserted }
    }
}

public enum MultiPositionCaptureCellStatus: String, Equatable, Sendable {
    case missingCapture
    case incompatibleLatestCapture
    case rawAssetsIncomplete
    case capturedNeedsReanalysis
    case reanalysisFailed
    case complete

    public var title: String {
        switch self {
        case .missingCapture: return L("待量測", "Pending Capture")
        case .incompatibleLatestCapture: return L("條件不符，需重測", "Mismatch, Retake Required")
        case .rawAssetsIncomplete: return L("Raw assets 不完整", "Incomplete Raw Assets")
        case .capturedNeedsReanalysis: return L("已擷取，待重分析", "Captured, Pending Reanalysis")
        case .reanalysisFailed: return L("重分析未通過", "Reanalysis Failed")
        case .complete: return L("完成", "Complete")
        }
    }
    public var rawCaptureComplete: Bool {
        self == .capturedNeedsReanalysis || self == .reanalysisFailed || self == .complete
    }
    public var analysisPassed: Bool { self == .complete }
}

public struct MultiPositionCaptureCell: Identifiable, Equatable, Sendable {
    public var speakerID: PhysicalSpeakerID
    public var speakerName: String
    public var role: CalibrationChannelRole
    public var positionID: MeasurementPositionID
    public var positionName: String
    public var isMainListeningPosition: Bool
    public var latestSessionID: MeasurementSessionID?
    public var status: MultiPositionCaptureCellStatus
    public var timingPhaseEligible: Bool?
    public var detail: String

    public var id: String { "\(speakerID.rawValue)|\(positionID.rawValue)" }
}

public struct MultiPositionCaptureIssue: Identifiable, Equatable, Sendable {
    public var id: String
    public var message: String
    public var isBlocking: Bool

    public init(id: String, message: String, isBlocking: Bool) {
        self.id = id
        self.message = message
        self.isBlocking = isBlocking
    }
}

public struct MultiPositionCapturePlan: Equatable, Sendable {
    public var campaignID: UUID
    public var preset: MultiPositionCapturePreset
    public var speakerCount: Int
    public var positionCount: Int
    public var mainListeningPositionID: MeasurementPositionID?
    public var cells: [MultiPositionCaptureCell]
    public var issues: [MultiPositionCaptureIssue]

    public var expectedCaptureCount: Int { speakerCount * positionCount }
    public var rawCaptureCompleteCount: Int { cells.filter { $0.status.rawCaptureComplete }.count }
    public var analysisCompleteCount: Int { cells.filter { $0.status.analysisPassed }.count }
    public var rawCaptureProgress: Double {
        expectedCaptureCount > 0
            ? Double(rawCaptureCompleteCount) / Double(expectedCaptureCount) : 0
    }
    public var analysisProgress: Double {
        expectedCaptureCount > 0
            ? Double(analysisCompleteCount) / Double(expectedCaptureCount) : 0
    }
    public var configurationPassed: Bool {
        speakerCount > 0 && positionCount > 0 && !issues.contains(where: \.isBlocking)
    }
    public var captureComplete: Bool {
        configurationPassed
            && expectedCaptureCount > 0
            && rawCaptureCompleteCount == expectedCaptureCount
    }
    public var analysisReady: Bool {
        captureComplete && analysisCompleteCount == expectedCaptureCount
    }
    /// Timing is an MLP-only evidence lane. It is intentionally independent
    /// from multi-position magnitude readiness; secondary-position phase is
    /// never averaged into the 0.13 solver.
    public var mlpTimingReady: Bool {
        let mlpCells = cells.filter(\.isMainListeningPosition)
        return configurationPassed
            && !mlpCells.isEmpty
            && mlpCells.allSatisfy {
                $0.status == .complete && $0.timingPhaseEligible == true
            }
    }
    public var nextCaptureCell: MultiPositionCaptureCell? {
        cells.first { !$0.status.rawCaptureComplete || $0.status == .reanalysisFailed }
    }
    public var nextReanalysisSessionID: MeasurementSessionID? {
        cells.first { $0.status == .capturedNeedsReanalysis }?.latestSessionID
    }
}

public enum MultiPositionCapturePlanner {
    public static func suggestedPositionIDs(
        preset: MultiPositionCapturePreset,
        positions: [MeasurementPosition]
    ) -> [MeasurementPositionID] {
        let main = positions.filter { $0.kind == .mainListeningPosition }
            .sorted(by: positionSort)
        guard let mlp = main.first else { return [] }
        guard let count = preset.fixedPositionCount else { return [mlp.id] }
        let secondary = positions.filter { $0.kind == .secondary }
            .sorted(by: positionSort)
        return [mlp.id] + secondary.prefix(max(0, count - 1)).map(\.id)
    }

    public static func makePlan(
        campaign: MultiPositionCaptureCampaign,
        activeProfileID: UUID,
        speakers: [PhysicalSpeaker],
        positions: [MeasurementPosition],
        sessions: [MeasurementProvenance],
        calibrationAssets: [CalibrationAsset],
        availableRawAssetIDs: Set<UUID>,
        reanalysisReports: [MeasurementSessionID: RawESSReanalysisReport]
    ) -> MultiPositionCapturePlan {
        let speakersByID = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0) })
        let positionsByID = Dictionary(uniqueKeysWithValues: positions.map { ($0.id, $0) })
        let assetsByID = Dictionary(uniqueKeysWithValues: calibrationAssets.map { ($0.id, $0) })
        var issues: [MultiPositionCaptureIssue] = []

        if campaign.profileID != activeProfileID {
            issues.append(.init(
                id: "profile-mismatch",
                message: L(
                    "Campaign 屬於另一個 Calibration Profile。",
                    "Campaign belongs to another Calibration Profile."
                ),
                isBlocking: true
            ))
        }
        let rateSupported = abs(campaign.sampleRate - 48_000) < 0.5
            || abs(campaign.sampleRate - 96_000) < 0.5
        if !rateSupported {
            issues.append(.init(
                id: "sample-rate",
                message: L(
                    "0.13 capture 只接受 48／96 kHz。",
                    "0.13 capture only accepts 48 or 96 kHz."
                ),
                isBlocking: true
            ))
        }
        if campaign.microphoneInputDeviceUID.isEmpty {
            issues.append(.init(
                id: "microphone",
                message: L(
                    "尚未綁定量測麥克風 Core Audio UID。",
                    "Measurement microphone Core Audio UID is not bound."
                ),
                isBlocking: true
            ))
        }
        if let calibrationID = campaign.microphoneCalibrationAssetID {
            if assetsByID[calibrationID]?.kind != .microphoneCalibration {
                issues.append(.init(
                    id: "microphone-calibration",
                    message: L(
                        "Campaign 的麥克風 calibration asset 缺少或種類不符。",
                        "Campaign microphone calibration asset is missing or has the wrong kind."
                    ),
                    isBlocking: true
                ))
            }
        } else {
            issues.append(.init(
                id: "microphone-calibration",
                message: L(
                    "尚未綁定目前方向的 UMIK calibration file。",
                    "No UMIK calibration file is bound for the current orientation."
                ),
                isBlocking: true
            ))
        }

        let allMLPs = positions.filter { $0.kind == .mainListeningPosition }
        if allMLPs.count != 1 {
            issues.append(.init(
                id: "mlp-count",
                message: L(
                    "Workspace 必須剛好有一個 MLP，現在有 \(allMLPs.count) 個。",
                    "Workspace must have exactly one MLP; currently \(allMLPs.count)."
                ),
                isBlocking: true
            ))
        }
        guard let mainID = campaign.mainListeningPositionID,
              let mainPosition = positionsByID[mainID],
              mainPosition.kind == .mainListeningPosition,
              campaign.measurementPositionIDs.contains(mainID) else {
            issues.append(.init(
                id: "mlp-selection",
                message: L(
                    "Campaign 必須納入並標記唯一的 MLP。",
                    "Campaign must include and designate a unique MLP."
                ),
                isBlocking: true
            ))
            return .init(
                campaignID: campaign.id,
                preset: campaign.preset,
                speakerCount: campaign.physicalSpeakerIDs.count,
                positionCount: campaign.measurementPositionIDs.count,
                mainListeningPositionID: campaign.mainListeningPositionID,
                cells: [],
                issues: issues
            )
        }

        let selectedPositions = campaign.measurementPositionIDs.compactMap { positionsByID[$0] }
        if selectedPositions.count != campaign.measurementPositionIDs.count {
            issues.append(.init(
                id: "missing-position",
                message: L(
                    "Campaign 引用了已刪除的量測位置。",
                    "Campaign references a deleted measurement position."
                ),
                isBlocking: true
            ))
        }
        if let required = campaign.preset.fixedPositionCount,
           campaign.measurementPositionIDs.count != required {
            issues.append(.init(
                id: "preset-count",
                message: L(
                    "\(campaign.preset.title) preset 需要 \(required) 個位置，目前為 \(campaign.measurementPositionIDs.count)。",
                    "\(campaign.preset.title) preset requires \(required) \(required == 1 ? "position" : "positions"); currently \(campaign.measurementPositionIDs.count)."
                ),
                isBlocking: true
            ))
        }
        if campaign.preset == .custom,
           !(1...25).contains(campaign.measurementPositionIDs.count) {
            issues.append(.init(
                id: "custom-count",
                message: L(
                    "自訂 campaign 需要 1…25 個位置。",
                    "Custom campaign requires 1–25 positions."
                ),
                isBlocking: true
            ))
        }

        let selectedSpeakers = campaign.physicalSpeakerIDs.compactMap { speakersByID[$0] }
        if selectedSpeakers.count != campaign.physicalSpeakerIDs.count {
            issues.append(.init(
                id: "missing-speaker",
                message: L(
                    "Campaign 引用了已刪除的實體喇叭。",
                    "Campaign references a deleted physical speaker."
                ),
                isBlocking: true
            ))
        }
        if selectedSpeakers.isEmpty {
            issues.append(.init(
                id: "no-speaker",
                message: L(
                    "至少選擇一個已指派的實體輸出。",
                    "Select at least one assigned physical output."
                ),
                isBlocking: true
            ))
        }
        for speaker in selectedSpeakers where speaker.endpointBinding == nil
            || (speaker.role ?? .unassigned) == .unassigned {
            issues.append(.init(
                id: "speaker-binding-\(speaker.id.rawValue)",
                message: L(
                    "\(speaker.name) 缺少 role 或 physical endpoint。",
                    "\(speaker.name) is missing a role or physical endpoint."
                ),
                isBlocking: true
            ))
        }

        var cells: [MultiPositionCaptureCell] = []
        // Position-major order is deliberate: finish every selected output at
        // one microphone position before asking the user to move the mic.
        for position in selectedPositions {
            for speaker in selectedSpeakers {
                guard let endpoint = speaker.endpointBinding else { continue }
                let candidates = sessions.filter {
                    $0.physicalSpeakerID == speaker.id
                        && $0.measurementPositionID == position.id
                        && $0.appliedFIRFilterID == nil
                }.sorted {
                    if $0.createdAt == $1.createdAt { return $0.id.rawValue > $1.id.rawValue }
                    return $0.createdAt > $1.createdAt
                }
                guard let session = candidates.first else {
                    cells.append(makeCell(
                        speaker: speaker,
                        position: position,
                        mainID: mainID,
                        sessionID: nil,
                        status: .missingCapture,
                        detail: L("尚無 uncorrected raw ESS", "No uncorrected raw ESS yet")
                    ))
                    continue
                }

                let metadataMatches = session.endpointBinding == endpoint
                    && abs(session.sampleRate - campaign.sampleRate) < 0.5
                    && session.microphoneInputDeviceUID == campaign.microphoneInputDeviceUID
                    && session.microphoneCalibrationAssetID
                        == campaign.microphoneCalibrationAssetID
                    && session.microphoneOrientation == campaign.microphoneOrientation
                    && RawESSAnalyzerVersion.supportsTimingPhase(session.analyzerVersion)
                guard metadataMatches else {
                    cells.append(makeCell(
                        speaker: speaker,
                        position: position,
                        mainID: mainID,
                        sessionID: session.id,
                        status: .incompatibleLatestCapture,
                        detail: L(
                            "最新 capture 的 endpoint／rate／UMIK／方向／analyzer 不符",
                            "Latest capture endpoint, rate, UMIK, orientation, or analyzer does not match"
                        )
                    ))
                    continue
                }

                let rawAssets = session.rawAssetIDs.compactMap { assetsByID[$0] }
                let requiredKinds: Set<CalibrationAssetKind> = [
                    .rawSweepExcitation, .rawMicrophoneCapture, .rawImpulseResponse
                ]
                let assetKinds = Set(rawAssets.map(\.kind))
                let expectedEndpointID = CalibrationEndpointID(
                    deviceUID: endpoint.deviceUID,
                    channel: endpoint.channel,
                    sampleRate: campaign.sampleRate
                ).id
                let assetsComplete = session.rawAssetIDs.count == 3
                    && Set(session.rawAssetIDs).count == 3
                    && rawAssets.count == 3
                    && assetKinds == requiredKinds
                    && Set(session.rawAssetIDs).isSubset(of: availableRawAssetIDs)
                    && rawAssets.allSatisfy { $0.endpointID == expectedEndpointID }
                guard assetsComplete else {
                    cells.append(makeCell(
                        speaker: speaker,
                        position: position,
                        mainID: mainID,
                        sessionID: session.id,
                        status: .rawAssetsIncomplete,
                        detail: L(
                            "需要 excitation／microphone capture／impulse 三個可讀 raw assets",
                            "Requires three readable raw assets: excitation, microphone capture, and impulse"
                        )
                    ))
                    continue
                }

                guard let reanalysis = reanalysisReports[session.id] else {
                    cells.append(makeCell(
                        speaker: speaker,
                        position: position,
                        mainID: mainID,
                        sessionID: session.id,
                        status: .capturedNeedsReanalysis,
                        detail: L(
                            "Raw 完整；等待 deterministic reanalysis",
                            "Raw complete; awaiting deterministic reanalysis"
                        )
                    ))
                    continue
                }
                let reanalysisPassed = reanalysis.sessionID == session.id
                    && reanalysis.passed
                    && reanalysis.quality.passed
                    && reanalysis.checksumValidatedAssetCount == 3
                    && !reanalysis.repeatabilityFrequencyResponse.isEmpty
                cells.append(makeCell(
                    speaker: speaker,
                    position: position,
                    mainID: mainID,
                    sessionID: session.id,
                    status: reanalysisPassed ? .complete : .reanalysisFailed,
                    timingPhaseEligible: reanalysis.timingPhaseEligible,
                    detail: reanalysisPassed
                        ? String(
                            format: "Magnitude PASS · SNR %.1f dB · peak %.1f dBFS · timing %@",
                            reanalysis.quality.signalToNoiseDB,
                            reanalysis.quality.capturePeakDBFS,
                            reanalysis.timingPhaseEligible ? "PASS" : "not eligible"
                        )
                        : L(
                            "Raw 完整，但 deterministic magnitude reanalysis 未通過",
                            "Raw complete, but deterministic magnitude reanalysis failed"
                        )
                ))
            }
        }

        return .init(
            campaignID: campaign.id,
            preset: campaign.preset,
            speakerCount: selectedSpeakers.count,
            positionCount: selectedPositions.count,
            mainListeningPositionID: mainPosition.id,
            cells: cells,
            issues: issues
        )
    }

    private static func makeCell(
        speaker: PhysicalSpeaker,
        position: MeasurementPosition,
        mainID: MeasurementPositionID,
        sessionID: MeasurementSessionID?,
        status: MultiPositionCaptureCellStatus,
        timingPhaseEligible: Bool? = nil,
        detail: String
    ) -> MultiPositionCaptureCell {
        .init(
            speakerID: speaker.id,
            speakerName: speaker.name,
            role: speaker.role ?? .unassigned,
            positionID: position.id,
            positionName: position.name,
            isMainListeningPosition: position.id == mainID,
            latestSessionID: sessionID,
            status: status,
            timingPhaseEligible: timingPhaseEligible,
            detail: detail
        )
    }

    private static func positionSort(_ lhs: MeasurementPosition, _ rhs: MeasurementPosition) -> Bool {
        let left = lhs.name.localizedStandardCompare(rhs.name)
        if left == .orderedSame { return lhs.id.rawValue < rhs.id.rawValue }
        return left == .orderedAscending
    }
}
