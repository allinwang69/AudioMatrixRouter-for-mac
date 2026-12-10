import Foundation

public enum SynchronousDRCCorrectionOwner: String, Codable, Sendable {
    /// 0.11 minimum-phase assets own magnitude only. Existing delay, polarity
    /// and phase controls remain an explicit additive live-trim layer.
    case firMagnitudeLegacyTimingTrim

    public var title: String {
        "FIR owns magnitude · legacy timing stays additive"
    }
}

public struct SynchronousDRCBankLaneAdmission: Identifiable, Equatable, Sendable {
    public var speakerID: PhysicalSpeakerID
    public var speakerName: String
    public var role: CalibrationChannelRole
    public var endpointBinding: PhysicalSpeakerEndpointBinding
    public var filterID: FIRFilterID
    public var tapCount: Int
    public var requiredInputTrimDB: Double
    public var bankInputTrimDB: Double
    public var requiredLaneCompensationDB: Double
    public var evidenceAfterSessionIDs: [MeasurementSessionID]

    public var id: PhysicalSpeakerID { speakerID }

    public init(
        speakerID: PhysicalSpeakerID,
        speakerName: String,
        role: CalibrationChannelRole,
        endpointBinding: PhysicalSpeakerEndpointBinding,
        filterID: FIRFilterID,
        tapCount: Int,
        requiredInputTrimDB: Double,
        bankInputTrimDB: Double,
        requiredLaneCompensationDB: Double,
        evidenceAfterSessionIDs: [MeasurementSessionID]
    ) {
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.role = role
        self.endpointBinding = endpointBinding
        self.filterID = filterID
        self.tapCount = tapCount
        self.requiredInputTrimDB = requiredInputTrimDB
        self.bankInputTrimDB = bankInputTrimDB
        self.requiredLaneCompensationDB = requiredLaneCompensationDB
        self.evidenceAfterSessionIDs = evidenceAfterSessionIDs
    }
}

public struct SynchronousDRCBankAdmissionPlan: Equatable, Sendable {
    public var sampleRate: Double
    public var bufferFrames: Int
    public var partitionSize: Int
    public var correctionOwner: SynchronousDRCCorrectionOwner
    public var assignedSpeakerCount: Int
    public var lanes: [SynchronousDRCBankLaneAdmission]
    public var bankInputTrimDB: Double
    public var maximumTapCount: Int
    public var issues: [FIRBankPlanIssue]

    public var commonLatencySamples: Int { partitionSize }
    public var commonLatencyMilliseconds: Double {
        sampleRate > 0 ? Double(partitionSize) / sampleRate * 1_000 : 0
    }
    public var compatibilityPassed: Bool {
        lanes.count >= 2
            && lanes.count == assignedSpeakerCount
            && !issues.contains(where: \.isBlocking)
    }
    public var usesPerLaneCompensation: Bool {
        lanes.contains { $0.requiredLaneCompensationDB > 0.001 }
    }

    public init(
        sampleRate: Double,
        bufferFrames: Int,
        partitionSize: Int,
        correctionOwner: SynchronousDRCCorrectionOwner,
        assignedSpeakerCount: Int,
        lanes: [SynchronousDRCBankLaneAdmission],
        bankInputTrimDB: Double,
        maximumTapCount: Int,
        issues: [FIRBankPlanIssue]
    ) {
        self.sampleRate = sampleRate
        self.bufferFrames = bufferFrames
        self.partitionSize = partitionSize
        self.correctionOwner = correctionOwner
        self.assignedSpeakerCount = assignedSpeakerCount
        self.lanes = lanes
        self.bankInputTrimDB = bankInputTrimDB
        self.maximumTapCount = maximumTapCount
        self.issues = issues
    }
}

/// Produces a fail-closed 0.12 compatibility preview. It never creates or
/// stages a realtime deployment.
public enum SynchronousDRCBankAdmissionPlanner {
    public static func makePlan(
        speakers: [PhysicalSpeaker],
        filters: [FIRFilterProvenance],
        exitEvidenceByFilterID: [FIRFilterID: SingleSpeakerDRCExitGateReport],
        availableCoefficientAssetIDs: Set<UUID>,
        allowedOutputDeviceUIDs: Set<String>? = nil,
        sampleRate: Double,
        bufferFrames: Int,
        partitionSize: Int = 256,
        maximumChannelCount: Int = 16,
        maximumTapCount: Int = FIRDesignTapLimits.maximumTapCount,
        maximumUnimplementedLaneCompensationDB: Double = 0.10,
        perLaneCompensationSupported: Bool = false
    ) -> SynchronousDRCBankAdmissionPlan {
        let assigned = speakers.filter { speaker in
            guard let endpoint = speaker.endpointBinding,
                  (speaker.role ?? .unassigned) != .unassigned else { return false }
            guard let allowedOutputDeviceUIDs else { return true }
            return allowedOutputDeviceUIDs.contains(endpoint.deviceUID)
        }
        var issues: [FIRBankPlanIssue] = []
        if assigned.count < 2 {
            issues.append(.init(
                id: "minimum-participants",
                message: L(
                    "同步多輸出至少需要兩顆已指派實體喇叭。",
                    "Synchronous multi-output requires at least two assigned physical speakers."
                ),
                isBlocking: true
            ))
        }
        if assigned.count > maximumChannelCount {
            issues.append(.init(
                id: "channel-limit",
                message: L(
                    "\(assigned.count) 顆輸出超過同步 bank 上限 \(maximumChannelCount)。",
                    "\(assigned.count) outputs exceed the synchronous bank limit of \(maximumChannelCount)."
                ),
                isBlocking: true
            ))
        }
        if !sampleRate.isFinite || sampleRate < 8_000 || sampleRate > 384_000 {
            issues.append(.init(
                id: "sample-rate",
                message: L("Engine sample rate 無效。", "Invalid engine sample rate."),
                isBlocking: true
            ))
        }
        if !(32...4_096).contains(bufferFrames) {
            issues.append(.init(
                id: "buffer-frames",
                message: L("Engine buffer 必須是 32…4096 frames。", "Engine buffer must be 32–4096 frames."),
                isBlocking: true
            ))
        }
        let partitionValid = (16...4_096).contains(partitionSize)
            && (partitionSize & (partitionSize - 1)) == 0
        if !partitionValid {
            issues.append(.init(
                id: "partition-size",
                message: L(
                    "共同 partition 必須是 16…4096 的 2 次方。",
                    "Common partition size must be a power of 2 between 16 and 4096."
                ),
                isBlocking: true
            ))
        }

        var seenEndpoints = Set<PhysicalSpeakerEndpointBinding>()
        var accepted: [(PhysicalSpeaker, FIRFilterProvenance, SingleSpeakerDRCExitGateReport)] = []
        for speaker in assigned.prefix(maximumChannelCount) {
            guard let endpoint = speaker.endpointBinding else { continue }
            if !seenEndpoints.insert(endpoint).inserted {
                issues.append(.init(
                    id: "duplicate-endpoint-\(endpoint.deviceUID)-\(endpoint.channel)",
                    message: L(
                        "多顆喇叭重複使用 endpoint \(endpoint.deviceUID)#\(endpoint.channel)。",
                        "Multiple speakers reuse endpoint \(endpoint.deviceUID)#\(endpoint.channel)."
                    ),
                    isBlocking: true
                ))
            }
            let newest = filters.filter {
                $0.trialRunID == nil && $0.physicalSpeakerID == speaker.id
                    && $0.endpointBinding == endpoint
                    && abs($0.sampleRate - sampleRate) < 0.5
                    && $0.outputChannelCount == 1
                    && !$0.isValidationFixture
                    && $0.sourceCampaignID == nil
                    && $0.minimumPhaseDesign != nil
            }
            .max(by: { $0.createdAt < $1.createdAt })
            guard let newest else {
                issues.append(.init(
                    id: "missing-filter-\(speaker.id.rawValue)",
                    message: L(
                        "\(speaker.name) 沒有符合目前 sample rate 的 0.11 FIR。",
                        "\(speaker.name) has no 0.11 FIR matching the current sample rate."
                    ),
                    isBlocking: true
                ))
                continue
            }
            guard availableCoefficientAssetIDs.contains(newest.coefficientAssetID) else {
                issues.append(.init(
                    id: "missing-asset-\(speaker.id.rawValue)",
                    message: L(
                        "\(speaker.name) 最新 FIR 的 coefficient asset 未通過驗證。",
                        "\(speaker.name)'s latest FIR coefficient asset failed validation."
                    ),
                    isBlocking: true
                ))
                continue
            }
            guard newest.tapCount > 0, newest.tapCount <= maximumTapCount else {
                issues.append(.init(
                    id: "tap-limit-\(speaker.id.rawValue)",
                    message: L(
                        "\(speaker.name) 的 \(newest.tapCount) taps 超過上限 \(maximumTapCount)。",
                        "\(speaker.name) has \(newest.tapCount) taps, exceeding the limit of \(maximumTapCount)."
                    ),
                    isBlocking: true
                ))
                continue
            }
            guard let evidence = exitEvidenceByFilterID[newest.id],
                  evidence.passed,
                  evidence.filterID == newest.id,
                  evidence.sourceSessionID == newest.measurementSessionID,
                  evidence.selectedAfterSessionIDs.count
                    >= evidence.requiredAfterSessionCount else {
                issues.append(.init(
                    id: "missing-exit-evidence-\(speaker.id.rawValue)",
                    message: L(
                        "\(speaker.name) 最新 FIR 尚未通過 0.11 雙次實機 exit evidence。",
                        "\(speaker.name)'s latest FIR has not passed 0.11 dual-run hardware exit evidence."
                    ),
                    isBlocking: true
                ))
                continue
            }
            accepted.append((speaker, newest, evidence))
        }

        let trims = accepted.compactMap { $0.1.minimumPhaseDesign?.requiredInputTrimDB }
        let bankTrim = trims.min() ?? 0
        var lanes: [SynchronousDRCBankLaneAdmission] = []
        for (speaker, filter, evidence) in accepted {
            guard let endpoint = speaker.endpointBinding,
                  let design = filter.minimumPhaseDesign else { continue }
            let compensation = design.requiredInputTrimDB - bankTrim
            if !perLaneCompensationSupported
                && compensation > maximumUnimplementedLaneCompensationDB + 1.0e-9 {
                issues.append(.init(
                    id: "lane-trim-\(speaker.id.rawValue)",
                    message: String(
                        format: L(
                            "%@ 需要 +%.2f dB per-lane compensation；目前 realtime bank 尚未實作可驗證的 lane trim。",
                            "%@ requires +%.2f dB per-lane compensation; verifiable lane trim is not yet implemented in the realtime bank."
                        ),
                        speaker.name,
                        compensation
                    ),
                    isBlocking: true
                ))
            }
            lanes.append(.init(
                speakerID: speaker.id,
                speakerName: speaker.name,
                role: speaker.role ?? .fullRangeOther,
                endpointBinding: endpoint,
                filterID: filter.id,
                tapCount: filter.tapCount,
                requiredInputTrimDB: design.requiredInputTrimDB,
                bankInputTrimDB: bankTrim,
                requiredLaneCompensationDB: compensation,
                evidenceAfterSessionIDs: evidence.selectedAfterSessionIDs
            ))
        }
        return .init(
            sampleRate: sampleRate,
            bufferFrames: bufferFrames,
            partitionSize: partitionSize,
            correctionOwner: .firMagnitudeLegacyTimingTrim,
            assignedSpeakerCount: assigned.count,
            lanes: lanes,
            bankInputTrimDB: bankTrim,
            maximumTapCount: lanes.map(\.tapCount).max() ?? 0,
            issues: issues
        )
    }
}

public enum SynchronousDRCBankDeploymentPlanError: LocalizedError, Equatable {
    case admissionNotPassed
    case invalidLaneHeadroom(String)

    public var errorDescription: String? {
        switch self {
        case .admissionNotPassed:
            return L("Synchronous DRC admission 尚未通過。", "Synchronous DRC admission has not passed.")
        case .invalidLaneHeadroom(let name):
            return L("\(name) 的 per-lane headroom gain 無效。", "Invalid per-lane headroom gain for \(name).")
        }
    }
}

public enum SynchronousDRCBankDeploymentPlanBuilder {
    /// Converts proven 0.12 admission into the existing stopped-only FIR plan.
    /// The bank trim is common, while each correction lane receives the exact
    /// effective trim used by its own 0.11 before/after evidence.
    public static func makeFIRBankPlan(
        from admission: SynchronousDRCBankAdmissionPlan
    ) throws -> FIRBankPlan {
        guard admission.compatibilityPassed else {
            throw SynchronousDRCBankDeploymentPlanError.admissionNotPassed
        }
        var lanes: [FIRBankLane] = []
        lanes.reserveCapacity(admission.lanes.count)
        for item in admission.lanes {
            let gain = pow(10, item.requiredInputTrimDB / 20)
            guard item.requiredInputTrimDB.isFinite,
                  item.requiredInputTrimDB >= -24,
                  item.requiredInputTrimDB <= 0,
                  gain.isFinite,
                  gain > 0,
                  gain <= 1 else {
                throw SynchronousDRCBankDeploymentPlanError.invalidLaneHeadroom(
                    item.speakerName
                )
            }
            lanes.append(.init(
                speakerID: item.speakerID,
                speakerName: item.speakerName,
                role: item.role,
                endpointBinding: item.endpointBinding,
                mode: .correction,
                filterID: item.filterID,
                headroomTrimDB: item.requiredInputTrimDB,
                isValidationFixture: false
            ))
        }
        let maximumCoveredBoost = max(0, -admission.bankInputTrimDB)
        return .init(
            sampleRate: admission.sampleRate,
            maximumChannelCount: max(1, admission.assignedSpeakerCount),
            maximumTapCount: max(1, admission.maximumTapCount),
            partitionSize: admission.partitionSize,
            headroomPolicy: .init(
                inputTrimDB: admission.bankInputTrimDB,
                maximumDesignedBoostDB: maximumCoveredBoost
            ),
            lanes: lanes,
            issues: admission.usesPerLaneCompensation ? [
                .init(
                    id: "per-lane-headroom-active",
                    message: L(
                        "使用逐 lane correction gain 保留各 FIR 已驗證的有效 trim。",
                        "Using per-lane correction gain to preserve each FIR's verified effective trim."
                    ),
                    isBlocking: false
                )
            ] : []
        )
    }
}
