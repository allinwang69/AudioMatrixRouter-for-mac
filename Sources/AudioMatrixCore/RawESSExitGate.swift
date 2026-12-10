import Foundation

public struct RawESSExitGateReport: Equatable, Sendable {
    public var groupID: ESSRepeatabilityGroupID
    public var sessionIDs: [MeasurementSessionID]
    public var completeRawSessionCount: Int
    public var reanalysisPassCount: Int
    public var timingEligibleSessionCount: Int
    public var repeatabilityPassed: Bool
    public var magnitudeRepeatabilityPassed: Bool
    public var timingRepeatabilityPassed: Bool
    public var magnitudePassed: Bool
    public var timingPassed: Bool
    public var requirementCount: Int
    public var satisfiedRequirementCount: Int
    public var passed: Bool
    public var failureReasons: [String]
}

public enum RawESSExitGateAnalyzer {
    public static func evaluate(
        groupID: ESSRepeatabilityGroupID,
        sessions: [MeasurementProvenance],
        reanalysisReports: [RawESSReanalysisReport],
        repeatabilityReport: ESSRepeatabilityReport?
    ) -> RawESSExitGateReport {
        let sessions = sessions.sorted { $0.id.rawValue < $1.id.rawValue }
        let sessionIDs = sessions.map(\.id)
        let expectedIDs = Set(sessionIDs)
        let reports = reanalysisReports.filter { expectedIDs.contains($0.sessionID) }
        var reportsByID: [MeasurementSessionID: RawESSReanalysisReport] = [:]
        var duplicateReport = false
        for report in reports {
            if reportsByID.updateValue(report, forKey: report.sessionID) != nil {
                duplicateReport = true
            }
        }
        let groupMatches = sessions.allSatisfy {
            ESSRepeatabilityAnalyzer.groupID(for: $0) == groupID
        }
        let distinctSessions = sessions.count >= 2 && expectedIDs.count == sessions.count
        let completeRawCount = sessions.filter {
            Set($0.rawAssetIDs).count == 3 && $0.rawAssetIDs.count == 3
        }.count
        let completeRaw = completeRawCount == sessions.count && !sessions.isEmpty
        let allRawAssetIDs = sessions.flatMap(\.rawAssetIDs)
        let independentRawAssets = allRawAssetIDs.count == sessions.count * 3
            && Set(allRawAssetIDs).count == allRawAssetIDs.count
        let reanalysisPassCount = sessions.filter {
            reportsByID[$0.id]?.passed == true
        }.count
        let allReanalyzed = !duplicateReport
            && reportsByID.count == sessions.count
            && reanalysisPassCount == sessions.count
        let timingEligibleCount = sessions.filter {
            guard RawESSAnalyzerVersion.supportsTimingPhase($0.analyzerVersion),
                  let report = reportsByID[$0.id] else { return false }
            return report.pilotClockDriftEstimate?.reliable == true
                && report.timingPhaseEligible
        }.count
        let timingEligible = timingEligibleCount == sessions.count && !sessions.isEmpty
        let repeatabilityIDs = Set(repeatabilityReport?.sessionIDs ?? [])
        let repeatabilityPassed = repeatabilityReport?.groupID == groupID
            && repeatabilityIDs == expectedIDs
            && repeatabilityReport?.passed == true
        let magnitudeRepeatabilityPassed = repeatabilityReport?.groupID == groupID
            && repeatabilityIDs == expectedIDs
            && repeatabilityReport?.magnitudePassed == true
        let timingRepeatabilityPassed = repeatabilityReport?.groupID == groupID
            && repeatabilityIDs == expectedIDs
            && repeatabilityReport?.timingPassed == true

        let commonPassed = groupMatches && distinctSessions && completeRaw
            && independentRawAssets && allReanalyzed
        let magnitudePassed = commonPassed && magnitudeRepeatabilityPassed
        let timingPassed = commonPassed && timingEligible && timingRepeatabilityPassed

        let requirements = [
            groupMatches,
            distinctSessions,
            completeRaw,
            independentRawAssets,
            allReanalyzed,
            timingEligible,
            repeatabilityPassed
        ]
        var reasons: [String] = []
        if !groupMatches {
            reasons.append(L(
                "session 條件不屬於同一 repeatability group",
                "Session conditions do not belong to the same repeatability group"
            ))
        }
        if !distinctSessions {
            reasons.append(L(
                "至少需要兩個不同的同條件 session",
                "At least two distinct sessions under matching conditions are required"
            ))
        }
        if !completeRaw {
            reasons.append(L(
                "每個 session 必須恰有 3 個 raw asset references",
                "Each session must have exactly 3 raw asset references"
            ))
        }
        if !independentRawAssets {
            reasons.append(L(
                "不同 session 不可重用同一組 raw assets",
                "Different sessions must not reuse the same raw assets"
            ))
        }
        if !allReanalyzed {
            reasons.append(duplicateReport
                ? L(
                    "同一 session 不可具有重複 reanalysis report",
                    "A session must not have duplicate reanalysis reports"
                )
                : L(
                    "所有 session 必須完成 deterministic reanalysis PASS",
                    "All sessions must pass deterministic reanalysis"
                ))
        }
        if !timingEligible {
            reasons.append(L(
                "所有 session 必須使用 pilot protocol 並通過 clock-drift timing gate",
                "All sessions must use the pilot protocol and pass the clock-drift timing gate"
            ))
        }
        if !repeatabilityPassed {
            reasons.append(L(
                "repeatability 必須涵蓋完全相同的 session 集合並通過門檻",
                "Repeatability must cover the exact same session set and pass thresholds"
            ))
        }
        return .init(
            groupID: groupID,
            sessionIDs: sessionIDs,
            completeRawSessionCount: completeRawCount,
            reanalysisPassCount: reanalysisPassCount,
            timingEligibleSessionCount: timingEligibleCount,
            repeatabilityPassed: repeatabilityPassed,
            magnitudeRepeatabilityPassed: magnitudeRepeatabilityPassed,
            timingRepeatabilityPassed: timingRepeatabilityPassed,
            magnitudePassed: magnitudePassed,
            timingPassed: timingPassed,
            requirementCount: requirements.count,
            satisfiedRequirementCount: requirements.filter { $0 }.count,
            passed: reasons.isEmpty,
            failureReasons: reasons
        )
    }
}
