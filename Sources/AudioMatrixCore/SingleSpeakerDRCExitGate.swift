import Foundation

public struct SingleSpeakerDRCExitGateThresholds: Equatable, Sendable {
    public var requiredAfterSessionCount: Int
    public var maximumTargetErrorRMSRangeDB: Double
    public var maximumPredictionAgreementRMSRangeDB: Double
    public var maximumObservedLevelShiftRangeDB: Double

    public init(
        requiredAfterSessionCount: Int = 2,
        maximumTargetErrorRMSRangeDB: Double = 0.75,
        maximumPredictionAgreementRMSRangeDB: Double = 1.0,
        maximumObservedLevelShiftRangeDB: Double = 1.0
    ) {
        self.requiredAfterSessionCount = max(2, requiredAfterSessionCount)
        self.maximumTargetErrorRMSRangeDB = max(0, maximumTargetErrorRMSRangeDB)
        self.maximumPredictionAgreementRMSRangeDB = max(
            0,
            maximumPredictionAgreementRMSRangeDB
        )
        self.maximumObservedLevelShiftRangeDB = max(
            0,
            maximumObservedLevelShiftRangeDB
        )
    }
}

public struct SingleSpeakerDRCExitGateReport: Equatable, Sendable {
    public var filterID: FIRFilterID
    public var sourceSessionID: MeasurementSessionID
    public var selectedAfterSessionIDs: [MeasurementSessionID]
    public var requiredAfterSessionCount: Int
    public var individualReports: [BeforeAfterDRCVerificationReport]
    public var repeatabilityReport: ESSRepeatabilityReport?
    public var targetErrorRMSRangeDB: Double?
    public var predictionAgreementRMSRangeDB: Double?
    public var observedLevelShiftRangeDB: Double?
    public var passed: Bool
    public var failureReasons: [String]
}

/// Closes the 0.11.x single-speaker DRC checkpoint with repeatable hardware
/// evidence. The newest N matching after sessions are used deliberately: a
/// recent failed or incomplete run cannot be hidden by cherry-picking an older
/// successful capture.
public enum SingleSpeakerDRCExitGateAnalyzer {
    public static func evaluate(
        filter: FIRFilterProvenance,
        sourceSession: MeasurementProvenance,
        sourceReanalysis: RawESSReanalysisReport,
        sourceExitGate: RawESSExitGateReport,
        afterSessions: [MeasurementProvenance],
        afterReanalysisReports: [MeasurementSessionID: RawESSReanalysisReport],
        verificationThresholds: BeforeAfterDRCVerificationThresholds = .init(),
        thresholds: SingleSpeakerDRCExitGateThresholds = .init()
    ) -> SingleSpeakerDRCExitGateReport {
        let matching = afterSessions.filter {
            $0.appliedFIRFilterID == filter.id
                && $0.verificationSourceSessionID == sourceSession.id
        }
        .sorted {
            if $0.createdAt == $1.createdAt { return $0.id.rawValue > $1.id.rawValue }
            return $0.createdAt > $1.createdAt
        }
        let selected = Array(matching.prefix(thresholds.requiredAfterSessionCount))
        var reasons: [String] = []
        if selected.count < thresholds.requiredAfterSessionCount {
            reasons.append(L(
                "需要最新 \(thresholds.requiredAfterSessionCount) 次獨立 After sweep，目前只有 \(selected.count) 次",
                "Requires the latest \(thresholds.requiredAfterSessionCount) independent After sweeps; currently \(selected.count)"
            ))
        }

        var individualReports: [BeforeAfterDRCVerificationReport] = []
        for session in selected {
            guard let report = afterReanalysisReports[session.id] else {
                reasons.append(L(
                    "After \(session.id.rawValue.prefix(8)) 尚未完成 raw reanalysis",
                    "After \(session.id.rawValue.prefix(8)) has not completed raw reanalysis"
                ))
                continue
            }
            do {
                let result = try BeforeAfterDRCVerifier.evaluate(
                    filter: filter,
                    sourceSession: sourceSession,
                    sourceReanalysis: sourceReanalysis,
                    sourceExitGate: sourceExitGate,
                    afterSession: session,
                    afterReanalysis: report,
                    thresholds: verificationThresholds
                )
                individualReports.append(result)
                if !result.passed {
                    reasons.append(L(
                        "After \(session.id.rawValue.prefix(8)) 未通過："
                            + result.failureReasons.joined(separator: "；"),
                        "After \(session.id.rawValue.prefix(8)) failed: "
                            + result.failureReasons.joined(separator: "; ")
                    ))
                }
            } catch {
                reasons.append(L(
                    "After \(session.id.rawValue.prefix(8)) 無效：\(error.localizedDescription)",
                    "After \(session.id.rawValue.prefix(8)) is invalid: \(error.localizedDescription)"
                ))
            }
        }

        let assetIDs = selected.flatMap(\.rawAssetIDs)
        if selected.contains(where: { Set($0.rawAssetIDs).count != 3 }) {
            reasons.append(L(
                "每次 After sweep 必須各有三個不同 raw capture assets",
                "Each After sweep must have three distinct raw capture assets"
            ))
        }
        if Set(assetIDs).count != assetIDs.count {
            reasons.append(L(
                "兩次 After sweep 重用了 raw capture asset，不能算獨立證據",
                "After sweeps reused a raw capture asset and cannot count as independent evidence"
            ))
        }

        var repeatability: ESSRepeatabilityReport?
        if selected.count == thresholds.requiredAfterSessionCount,
           individualReports.count == selected.count,
           let groupID = selected.first.flatMap({ ESSRepeatabilityAnalyzer.groupID(for: $0) }),
           selected.allSatisfy({ ESSRepeatabilityAnalyzer.groupID(for: $0) == groupID }) {
            let reports = selected.compactMap { afterReanalysisReports[$0.id] }
            if reports.count == selected.count {
                do {
                    let result = try ESSRepeatabilityAnalyzer.evaluate(
                        groupID: groupID,
                        reports: reports
                    )
                    repeatability = result
                    if !result.magnitudePassed {
                        reasons.append(L(
                            "After magnitude repeatability 未通過："
                                + result.magnitudeFailureReasons.joined(separator: "；"),
                            "After magnitude repeatability failed: "
                                + result.magnitudeFailureReasons.joined(separator: "; ")
                        ))
                    }
                } catch {
                    reasons.append(L(
                        "After repeatability 無法評估：\(error.localizedDescription)",
                        "After repeatability could not be evaluated: \(error.localizedDescription)"
                    ))
                }
            }
        } else if selected.count == thresholds.requiredAfterSessionCount {
            reasons.append(L(
                "最新 After sessions 的 FIR／裝置／聲學條件不一致",
                "Latest After sessions have mismatched FIR, device, or acoustic conditions"
            ))
        }

        let targetRange = range(individualReports.map(\.afterTargetErrorRMSDB))
        let predictionRange = range(individualReports.map(\.predictionAgreementRMSDB))
        let levelRange = range(individualReports.map(\.observedBroadbandLevelShiftDB))
        if let targetRange,
           targetRange > thresholds.maximumTargetErrorRMSRangeDB {
            reasons.append(String(
                format: L(
                    "兩次 target RMS 相差 %.2f dB，超過 %.2f dB",
                    "Target RMS difference of %.2f dB between runs exceeds %.2f dB"
                ),
                targetRange,
                thresholds.maximumTargetErrorRMSRangeDB
            ))
        }
        if let predictionRange,
           predictionRange > thresholds.maximumPredictionAgreementRMSRangeDB {
            reasons.append(String(
                format: L(
                    "兩次 prediction RMS 相差 %.2f dB，超過 %.2f dB",
                    "Prediction RMS difference of %.2f dB between runs exceeds %.2f dB"
                ),
                predictionRange,
                thresholds.maximumPredictionAgreementRMSRangeDB
            ))
        }
        if let levelRange,
           levelRange > thresholds.maximumObservedLevelShiftRangeDB {
            reasons.append(String(
                format: L(
                    "兩次 observed level shift 相差 %.2f dB，超過 %.2f dB",
                    "Observed level shift difference of %.2f dB between runs exceeds %.2f dB"
                ),
                levelRange,
                thresholds.maximumObservedLevelShiftRangeDB
            ))
        }

        return .init(
            filterID: filter.id,
            sourceSessionID: sourceSession.id,
            selectedAfterSessionIDs: selected.map(\.id),
            requiredAfterSessionCount: thresholds.requiredAfterSessionCount,
            individualReports: individualReports,
            repeatabilityReport: repeatability,
            targetErrorRMSRangeDB: targetRange,
            predictionAgreementRMSRangeDB: predictionRange,
            observedLevelShiftRangeDB: levelRange,
            passed: reasons.isEmpty
                && selected.count == thresholds.requiredAfterSessionCount
                && individualReports.count == selected.count
                && repeatability?.magnitudePassed == true,
            failureReasons: reasons
        )
    }

    private static func range(_ values: [Double]) -> Double? {
        guard values.count >= 2, let minimum = values.min(), let maximum = values.max() else {
            return nil
        }
        return maximum - minimum
    }
}
