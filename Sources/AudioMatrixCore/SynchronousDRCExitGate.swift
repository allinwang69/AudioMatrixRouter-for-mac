import Foundation

public enum SynchronousDRCStandardLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case fiveOneFour
    case sevenOneFour

    public var id: String { rawValue }
    public var title: String { self == .fiveOneFour ? "5.1.4" : "7.1.4" }
    public var requiredLaneCount: Int { self == .fiveOneFour ? 10 : 12 }

    fileprivate var roleSlots: [SynchronousDRCRoleSlot] {
        var slots: [SynchronousDRCRoleSlot] = [
            .init(id: "front-left", title: "L", acceptedRoles: [.frontLeft]),
            .init(id: "front-right", title: "R", acceptedRoles: [.frontRight]),
            .init(id: "center", title: "C", acceptedRoles: [.center]),
            .init(id: "low-frequency", title: "LFE／SUB", acceptedRoles: [.lfe, .subwoofer])
        ]
        if self == .sevenOneFour {
            slots += [
                .init(id: "surround-left", title: "Ls", acceptedRoles: [.surroundLeft]),
                .init(id: "surround-right", title: "Rs", acceptedRoles: [.surroundRight]),
                .init(id: "rear-left", title: "Lrs", acceptedRoles: [.rearLeft]),
                .init(id: "rear-right", title: "Rrs", acceptedRoles: [.rearRight])
            ]
        } else {
            // Existing projects may name the one surround pair Ls/Rs or Lrs/Rrs.
            // The pair must be consistent; mixing one side from each convention is rejected below.
            slots += [
                .init(
                    id: "single-surround-left",
                    title: "Ls／Lrs",
                    acceptedRoles: [.surroundLeft, .rearLeft]
                ),
                .init(
                    id: "single-surround-right",
                    title: "Rs／Rrs",
                    acceptedRoles: [.surroundRight, .rearRight]
                )
            ]
        }
        slots += [
            .init(id: "top-front-left", title: "Ltf", acceptedRoles: [.topFrontLeft]),
            .init(id: "top-front-right", title: "Rtf", acceptedRoles: [.topFrontRight]),
            .init(id: "top-rear-left", title: "Ltr", acceptedRoles: [.topRearLeft]),
            .init(id: "top-rear-right", title: "Rtr", acceptedRoles: [.topRearRight])
        ]
        return slots
    }
}

private struct SynchronousDRCRoleSlot {
    var id: String
    var title: String
    var acceptedRoles: Set<CalibrationChannelRole>
}

public enum SynchronousDRCExitCheckCategory: String, Codable, CaseIterable, Sendable {
    case deterministic
    case performance
    case acoustic

    public var title: String {
        switch self {
        case .deterministic: return "Deterministic"
        case .performance: return "Performance"
        case .acoustic: return "Acoustic"
        }
    }
}

public struct SynchronousDRCExitCheck: Identifiable, Equatable, Sendable {
    public var id: String
    public var category: SynchronousDRCExitCheckCategory
    public var title: String
    public var detail: String
    public var passed: Bool
    public var requiresManualAction: Bool
}

/// A future hardware transition capture must bind to the exact staged deployment.
/// It intentionally cannot be synthesized from a steady-state soak receipt.
public struct SynchronousDRCTransitionEvidence: Codable, Equatable, Sendable {
    public var deploymentID: UUID
    public var sampleRate: Double
    public var bufferFrames: Int
    public var outputDeviceUIDs: [String]
    public var completedBankSwitchCount: Int
    public var completedBypassRoundTripCount: Int
    public var discontinuityCount: Int
    public var nonFiniteSampleCount: Int
    public var maximumResidual: Double
    public var residualTolerance: Double

    public init(
        deploymentID: UUID,
        sampleRate: Double,
        bufferFrames: Int,
        outputDeviceUIDs: [String],
        completedBankSwitchCount: Int,
        completedBypassRoundTripCount: Int,
        discontinuityCount: Int,
        nonFiniteSampleCount: Int,
        maximumResidual: Double,
        residualTolerance: Double = 1.0e-5
    ) {
        self.deploymentID = deploymentID
        self.sampleRate = sampleRate
        self.bufferFrames = bufferFrames
        self.outputDeviceUIDs = outputDeviceUIDs
        self.completedBankSwitchCount = completedBankSwitchCount
        self.completedBypassRoundTripCount = completedBypassRoundTripCount
        self.discontinuityCount = discontinuityCount
        self.nonFiniteSampleCount = nonFiniteSampleCount
        self.maximumResidual = maximumResidual
        self.residualTolerance = residualTolerance
    }

    public var passed: Bool {
        completedBankSwitchCount > 0
            && completedBypassRoundTripCount > 0
            && discontinuityCount == 0
            && nonFiniteSampleCount == 0
            && maximumResidual.isFinite
            && residualTolerance.isFinite
            && residualTolerance >= 0
            && maximumResidual <= residualTolerance
    }
}

/// Common-timing evidence is separate from each lane's 0.11 magnitude receipt.
/// It must be measured after the whole synchronous bank is engaged.
public struct SynchronousDRCCommonTimingEvidence: Codable, Equatable, Sendable {
    public var deploymentID: UUID
    public var sampleRate: Double
    public var speakerIDs: [PhysicalSpeakerID]
    public var maximumRelativeTimingDriftMilliseconds: Double
    public var allowedRelativeTimingDriftMilliseconds: Double
    public var unresolvedPolarityCount: Int

    public init(
        deploymentID: UUID,
        sampleRate: Double,
        speakerIDs: [PhysicalSpeakerID],
        maximumRelativeTimingDriftMilliseconds: Double,
        allowedRelativeTimingDriftMilliseconds: Double = 0.10,
        unresolvedPolarityCount: Int = 0
    ) {
        self.deploymentID = deploymentID
        self.sampleRate = sampleRate
        self.speakerIDs = speakerIDs
        self.maximumRelativeTimingDriftMilliseconds = maximumRelativeTimingDriftMilliseconds
        self.allowedRelativeTimingDriftMilliseconds = allowedRelativeTimingDriftMilliseconds
        self.unresolvedPolarityCount = unresolvedPolarityCount
    }

    public var passed: Bool {
        maximumRelativeTimingDriftMilliseconds.isFinite
            && allowedRelativeTimingDriftMilliseconds.isFinite
            && allowedRelativeTimingDriftMilliseconds >= 0
            && maximumRelativeTimingDriftMilliseconds
                <= allowedRelativeTimingDriftMilliseconds
            && unresolvedPolarityCount == 0
    }
}

public struct SynchronousDRCExitGateInput: Sendable {
    public var layout: SynchronousDRCStandardLayout
    public var admissionPlan: SynchronousDRCBankAdmissionPlan
    public var playbackPlan: FIRBankPlan?
    public var playbackDeployment: FIRPlaybackDeployment?
    public var outputDeviceUIDs: [String]
    public var validatedFilterIDs: Set<FIRFilterID>
    public var admissionEvidence: FIRAdmissionEvidence?
    public var admissionEvidenceIntegrityPassed: Bool
    public var soakEvidence: FIRPlaybackSoakEvidence?
    public var soakEvidenceIntegrityPassed: Bool
    public var minimumSoakDurationSeconds: Double
    public var summedHeadroomReport: FIRSummedHeadroomReport?
    public var deterministicTransitionLaboratoryPassed: Bool
    public var transitionEvidence: SynchronousDRCTransitionEvidence?
    public var commonTimingEvidence: SynchronousDRCCommonTimingEvidence?

    public init(
        layout: SynchronousDRCStandardLayout,
        admissionPlan: SynchronousDRCBankAdmissionPlan,
        playbackPlan: FIRBankPlan?,
        playbackDeployment: FIRPlaybackDeployment?,
        outputDeviceUIDs: [String],
        validatedFilterIDs: Set<FIRFilterID>,
        admissionEvidence: FIRAdmissionEvidence?,
        admissionEvidenceIntegrityPassed: Bool,
        soakEvidence: FIRPlaybackSoakEvidence?,
        soakEvidenceIntegrityPassed: Bool,
        minimumSoakDurationSeconds: Double = 1_800,
        summedHeadroomReport: FIRSummedHeadroomReport?,
        deterministicTransitionLaboratoryPassed: Bool,
        transitionEvidence: SynchronousDRCTransitionEvidence? = nil,
        commonTimingEvidence: SynchronousDRCCommonTimingEvidence? = nil
    ) {
        self.layout = layout
        self.admissionPlan = admissionPlan
        self.playbackPlan = playbackPlan
        self.playbackDeployment = playbackDeployment
        self.outputDeviceUIDs = outputDeviceUIDs
        self.validatedFilterIDs = validatedFilterIDs
        self.admissionEvidence = admissionEvidence
        self.admissionEvidenceIntegrityPassed = admissionEvidenceIntegrityPassed
        self.soakEvidence = soakEvidence
        self.soakEvidenceIntegrityPassed = soakEvidenceIntegrityPassed
        self.minimumSoakDurationSeconds = max(1_800, minimumSoakDurationSeconds)
        self.summedHeadroomReport = summedHeadroomReport
        self.deterministicTransitionLaboratoryPassed = deterministicTransitionLaboratoryPassed
        self.transitionEvidence = transitionEvidence
        self.commonTimingEvidence = commonTimingEvidence
    }
}

public struct SynchronousDRCExitGateReport: Equatable, Sendable {
    public var layout: SynchronousDRCStandardLayout
    public var checks: [SynchronousDRCExitCheck]

    public var deterministicPassed: Bool {
        checks.filter { $0.category == .deterministic }.allSatisfy(\.passed)
    }
    public var performancePassed: Bool {
        checks.filter { $0.category == .performance }.allSatisfy(\.passed)
    }
    public var acousticPassed: Bool {
        checks.filter { $0.category == .acoustic }.allSatisfy(\.passed)
    }
    public var readyForManualEvidence: Bool { deterministicPassed }
    public var passed: Bool {
        deterministicPassed && performancePassed && acousticPassed
            && !checks.isEmpty
    }
    public var pendingManualChecks: [SynchronousDRCExitCheck] {
        checks.filter { $0.requiresManualAction && !$0.passed }
    }
}

public enum SynchronousDRCExitGateAnalyzer {
    public static func evaluate(_ input: SynchronousDRCExitGateInput)
        -> SynchronousDRCExitGateReport {
        let admission = input.admissionPlan
        let playback = input.playbackPlan
        let deployment = input.playbackDeployment
        var checks: [SynchronousDRCExitCheck] = []

        let supportedRate = abs(admission.sampleRate - 48_000) < 0.5
            || abs(admission.sampleRate - 96_000) < 0.5
        append(
            &checks, id: "sample-rate", category: .deterministic,
            title: "48／96 kHz engine clock",
            detail: supportedRate
                ? String(format: "%.0f Hz", admission.sampleRate)
                : String(
                    format: L("%.1f Hz 不在 0.12 exit 範圍", "%.1f Hz is outside the 0.12 exit range"),
                    admission.sampleRate
                ),
            passed: supportedRate
        )

        let layoutIssues = validateLayout(input.layout, lanes: admission.lanes)
        append(
            &checks, id: "layout", category: .deterministic,
            title: "\(input.layout.title) role／endpoint topology",
            detail: layoutIssues.isEmpty
                ? L(
                    "\(admission.lanes.count) lanes；角色與 endpoint 唯一",
                    "\(admission.lanes.count) lanes; unique roles and endpoints"
                )
                : layoutIssues.joined(separator: L("；", "; ")),
            passed: layoutIssues.isEmpty
        )

        let plansMatch = admission.compatibilityPassed
            && playback != nil
            && abs((playback?.sampleRate ?? 0) - admission.sampleRate) < 0.5
            && playback?.partitionSize == admission.partitionSize
            && playback?.maximumTapCount == admission.maximumTapCount
            && playback?.lanes.count == admission.lanes.count
            && Set(playback?.lanes.map(\.speakerID) ?? []) == Set(admission.lanes.map(\.speakerID))
            && Set(playback?.lanes.compactMap(\.filterID) ?? []) == Set(admission.lanes.map(\.filterID))
            && playback?.correctionLaneCount == admission.lanes.count
            && deployment != nil
            && abs((deployment?.sampleRate ?? 0) - admission.sampleRate) < 0.5
            && deployment?.bufferFrames == admission.bufferFrames
            && deployment?.outputDeviceUIDs == input.outputDeviceUIDs
            && deployment?.maximumTapCount == playback?.maximumTapCount
            && deployment?.partitionSize == playback?.partitionSize
            && deployment?.lanes.count == playback?.lanes.count
            && Set(deployment?.lanes.map(\.lane.speakerID) ?? [])
                == Set(admission.lanes.map(\.speakerID))
            && Set(deployment?.lanes.compactMap(\.lane.filterID) ?? [])
                == Set(admission.lanes.map(\.filterID))
        append(
            &checks, id: "plan-binding", category: .deterministic,
            title: "Admission ↔ playback bank",
            detail: plansMatch
                ? L(
                    "lane／filter／rate／partition 完全一致",
                    "Lane, filter, rate, and partition match exactly"
                )
                : L(
                    "缺少可載入 plan，或 lane／filter／rate／partition 不一致",
                    "Missing loadable plan, or lane, filter, rate, or partition mismatch"
                ),
            passed: plansMatch
        )

        let requiredFilters = Set(admission.lanes.map(\.filterID))
        let assetsPassed = !requiredFilters.isEmpty
            && requiredFilters == input.validatedFilterIDs.intersection(requiredFilters)
        append(
            &checks, id: "assets", category: .deterministic,
            title: "Coefficient assets",
            detail: assetsPassed
                ? L(
                    "全部 \(requiredFilters.count) 個 filter assets 已驗證",
                    "All \(requiredFilters.count) filter assets verified"
                )
                : L(
                    "有 filter asset 缺少或未通過 checksum／format／rate／taps",
                    "One or more filter assets are missing or failed checksum, format, rate, or tap validation"
                ),
            passed: assetsPassed
        )

        let admissionReceiptPassed: Bool
        if let evidence = input.admissionEvidence, let playback {
            admissionReceiptPassed = input.admissionEvidenceIntegrityPassed
                && evidence.schemaVersion == 11
                && evidence.admitted
                && abs(evidence.sampleRate - admission.sampleRate) < 0.5
                && evidence.qualifiedRequestedBufferFrames == admission.bufferFrames
                && deployment?.qualifiedCallbackFrames == evidence.callbackFrames
                && evidence.outputDeviceUIDs == input.outputDeviceUIDs
                && evidence.qualifiedLaneCount == playback.lanes.count
                && evidence.qualifiedTapCount == playback.maximumTapCount
                && evidence.qualifiedPartitionSize == playback.partitionSize
                && deployment?.evidenceID == evidence.id
                && deployment?.evidenceChecksum == evidence.integritySHA256
        } else {
            admissionReceiptPassed = false
        }
        append(
            &checks, id: "shadow-admission", category: .performance,
            title: "Matching Shadow Probe",
            detail: admissionReceiptPassed
                ? L(
                    "schema 11、checksum 與 workload binding 通過",
                    "Schema 11, checksum, and workload binding passed"
                )
                : L(
                    "需以目前 rate／buffer／devices／lane／tap／partition 重跑 Shadow Probe",
                    "Re-run Shadow Probe with current rate, buffer, devices, lanes, taps, and partition"
                ),
            passed: admissionReceiptPassed,
            manual: true
        )

        let headroomOutputs = Set(input.summedHeadroomReport?.lanes.map(\.logicalOutputIndex) ?? [])
        let deploymentOutputs = Set(deployment?.lanes.map(\.logicalOutputIndex) ?? [])
        let headroomPassed = input.summedHeadroomReport?.isSafe == true
            && input.summedHeadroomReport?.lanes.count == admission.lanes.count
            && !deploymentOutputs.isEmpty
            && headroomOutputs == deploymentOutputs
        append(
            &checks, id: "summed-headroom", category: .deterministic,
            title: "Calculated summed headroom",
            detail: headroomPassed
                ? L(
                    "Matrix＋FIR＋crossfade 最壞 bound 通過",
                    "Worst-case Matrix + FIR + crossfade bound passed"
                )
                : L(
                    "需對目前同步 plan 與 Matrix 執行 Summed Headroom",
                    "Run Summed Headroom for the current synchronous plan and Matrix"
                ),
            passed: headroomPassed
        )

        append(
            &checks, id: "transition-oracle", category: .deterministic,
            title: "Switch／rollback deterministic oracle",
            detail: input.deterministicTransitionLaboratoryPassed
                ? L(
                    "crossfade／cancel／rollback／non-finite fixtures 通過",
                    "Crossfade, cancel, rollback, and non-finite fixtures passed"
                )
                : L(
                    "需先通過 Dual-bank Crossfade Laboratory",
                    "Pass Dual-bank Crossfade Laboratory first"
                ),
            passed: input.deterministicTransitionLaboratoryPassed
        )

        let soakPassed: Bool
        if let evidence = input.soakEvidence,
           let deployment,
           let admissionEvidence = input.admissionEvidence,
           let playback {
            soakPassed = input.soakEvidenceIntegrityPassed
                && evidence.schemaVersion == 11
                && evidence.admitted
                && evidence.deploymentID == deployment.id
                && evidence.admissionEvidenceChecksum == admissionEvidence.integritySHA256
                && abs(evidence.sampleRate - admission.sampleRate) < 0.5
                && evidence.bufferFrames == admission.bufferFrames
                && evidence.outputDeviceUIDs == input.outputDeviceUIDs
                && evidence.laneCount == playback.lanes.count
                && evidence.correctionLaneCount == playback.correctionLaneCount
                && evidence.requestedDurationSeconds >= input.minimumSoakDurationSeconds
                && evidence.observedDurationSeconds >= input.minimumSoakDurationSeconds
        } else {
            soakPassed = false
        }
        append(
            &checks, id: "clean-soak", category: .performance,
            title: "Clean real-playback soak",
            detail: soakPassed
                ? String(
                    format: L("同一 deployment 已通過 %.0f 分鐘", "Passed %.0f min on the same deployment"),
                    input.minimumSoakDurationSeconds / 60
                )
                : String(
                    format: L(
                        "需同一 deployment 完成至少 %.0f 分鐘 schema 11 clean soak",
                        "Requires at least %.0f min of schema 11 clean soak on the same deployment"
                    ),
                    input.minimumSoakDurationSeconds / 60
                ),
            passed: soakPassed,
            manual: true
        )

        let transitionPassed: Bool
        if let evidence = input.transitionEvidence,
           let deployment {
            transitionPassed = evidence.passed
                && evidence.deploymentID == deployment.id
                && abs(evidence.sampleRate - admission.sampleRate) < 0.5
                && evidence.bufferFrames == admission.bufferFrames
                && evidence.outputDeviceUIDs == input.outputDeviceUIDs
        } else {
            transitionPassed = false
        }
        append(
            &checks, id: "hardware-transition", category: .performance,
            title: "Hardware bank switch／bypass round-trip",
            detail: transitionPassed
                ? L(
                    "同一 deployment 無 non-finite／數位不連續",
                    "No non-finite samples or digital discontinuities on the same deployment"
                )
                : L(
                    "需擷取至少一次 bank switch 與一次 bypass round-trip；steady-state soak 不能代替",
                    "Must capture at least one bank switch and one bypass round-trip; steady-state soak cannot substitute"
                ),
            passed: transitionPassed,
            manual: true
        )

        let individualAcousticPassed = admission.lanes.count == input.layout.requiredLaneCount
            && admission.lanes.allSatisfy {
                $0.evidenceAfterSessionIDs.count >= 2
            }
        append(
            &checks, id: "individual-before-after", category: .acoustic,
            title: "Every active output before／after",
            detail: individualAcousticPassed
                ? L(
                    "每條 lane 均綁定至少兩次 0.11 實機 After evidence",
                    "Every lane is bound to at least two 0.11 hardware After evidence runs"
                )
                : L(
                    "所有 active outputs 必須各自完成兩次同條件 before／after",
                    "All active outputs must each complete two matched-condition before/after runs"
                ),
            passed: individualAcousticPassed,
            manual: true
        )

        let timingPassed: Bool
        if let evidence = input.commonTimingEvidence,
           let deployment {
            timingPassed = evidence.passed
                && evidence.deploymentID == deployment.id
                && abs(evidence.sampleRate - admission.sampleRate) < 0.5
                && Set(evidence.speakerIDs) == Set(admission.lanes.map(\.speakerID))
                && evidence.speakerIDs.count == admission.lanes.count
        } else {
            timingPassed = false
        }
        append(
            &checks, id: "common-timing", category: .acoustic,
            title: "Common timing／polarity after full-bank engage",
            detail: timingPassed
                ? L(
                    "全部 lanes 的相對 timing 與 polarity 通過",
                    "Relative timing and polarity passed for all lanes"
                )
                : L(
                    "需以整個 bank 100% wet 重測所有 lanes；不可由單喇叭 magnitude evidence 推定",
                    "Re-measure all lanes with the entire bank 100% wet; cannot be inferred from single-speaker magnitude evidence"
                ),
            passed: timingPassed,
            manual: true
        )

        return .init(layout: input.layout, checks: checks)
    }

    private static func validateLayout(
        _ layout: SynchronousDRCStandardLayout,
        lanes: [SynchronousDRCBankLaneAdmission]
    ) -> [String] {
        var issues: [String] = []
        if lanes.count != layout.requiredLaneCount {
            issues.append(L(
                "預期 \(layout.requiredLaneCount) lanes，實際 \(lanes.count)",
                "Expected \(layout.requiredLaneCount) lanes, got \(lanes.count)"
            ))
        }
        if Set(lanes.map(\.speakerID)).count != lanes.count {
            issues.append(L("speaker ID 重複", "Duplicate speaker ID"))
        }
        if Set(lanes.map(\.endpointBinding)).count != lanes.count {
            issues.append(L("physical endpoint 重複", "Duplicate physical endpoint"))
        }
        for slot in layout.roleSlots {
            let count = lanes.filter { slot.acceptedRoles.contains($0.role) }.count
            if count != 1 {
                issues.append(L(
                    "\(slot.title) 需要 1 條，實際 \(count)",
                    "\(slot.title) requires 1 lane, got \(count)"
                ))
            }
        }
        let allowedRoles = layout.roleSlots.reduce(into: Set<CalibrationChannelRole>()) {
            $0.formUnion($1.acceptedRoles)
        }
        let extras = lanes.filter { !allowedRoles.contains($0.role) }.map { $0.role.shortLabel }
        if !extras.isEmpty {
            issues.append(L(
                "未納入 layout 的角色：\(extras.joined(separator: ", "))",
                "Roles not included in layout: \(extras.joined(separator: ", "))"
            ))
        }
        if layout == .fiveOneFour {
            let leftUsesSurround = lanes.contains { $0.role == .surroundLeft }
            let rightUsesSurround = lanes.contains { $0.role == .surroundRight }
            if leftUsesSurround != rightUsesSurround {
                issues.append(L(
                    "5.1.4 surround pair 必須同時使用 Ls/Rs 或 Lrs/Rrs 命名",
                    "5.1.4 surround pair must consistently use either Ls/Rs or Lrs/Rrs naming"
                ))
            }
        }
        return issues
    }

    private static func append(
        _ checks: inout [SynchronousDRCExitCheck],
        id: String,
        category: SynchronousDRCExitCheckCategory,
        title: String,
        detail: String,
        passed: Bool,
        manual: Bool = false
    ) {
        checks.append(.init(
            id: id,
            category: category,
            title: title,
            detail: detail,
            passed: passed,
            requiresManualAction: manual
        ))
    }
}
