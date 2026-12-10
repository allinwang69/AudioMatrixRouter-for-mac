import Foundation

public struct ESSRepeatabilityGroupID: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    public var rawValue: String
    public var id: String { rawValue }

    public init(rawValue: String) { self.rawValue = rawValue }
}

public struct ESSRepeatabilityThresholds: Equatable, Sendable {
    public var maximumArrivalSpreadMilliseconds: Double
    public var maximumMagnitudeRMSSpreadDB: Double
    public var maximumMagnitudeP95SpreadDB: Double
    public var minimumSignalToNoiseDB: Double

    public init(
        maximumArrivalSpreadMilliseconds: Double = 0.10,
        maximumMagnitudeRMSSpreadDB: Double = 1.0,
        maximumMagnitudeP95SpreadDB: Double = 2.0,
        minimumSignalToNoiseDB: Double = 20
    ) {
        self.maximumArrivalSpreadMilliseconds = maximumArrivalSpreadMilliseconds
        self.maximumMagnitudeRMSSpreadDB = maximumMagnitudeRMSSpreadDB
        self.maximumMagnitudeP95SpreadDB = maximumMagnitudeP95SpreadDB
        self.minimumSignalToNoiseDB = minimumSignalToNoiseDB
    }
}

public struct ESSRepeatabilityReport: Equatable, Sendable {
    public var groupID: ESSRepeatabilityGroupID
    public var sessionIDs: [MeasurementSessionID]
    public var evaluatedAt: Date
    public var arrivalSpreadMilliseconds: Double
    public var polarityConsistent: Bool
    public var magnitudeRMSSpreadDB: Double
    public var magnitudeP95SpreadDB: Double
    public var magnitudeMaximumSpreadDB: Double
    public var minimumSignalToNoiseDB: Double
    public var frequencyPointCount: Int
    public var thresholds: ESSRepeatabilityThresholds
    public var magnitudePassed: Bool
    public var timingPassed: Bool
    public var magnitudeFailureReasons: [String]
    public var timingFailureReasons: [String]
    public var passed: Bool
    public var failureReasons: [String]
}

public enum ESSRepeatabilityAnalyzer {
    /// A failed historic take must not poison all future retries; a newer
    /// failure must not be hidden by cherry-picking older passes either.
    /// Caller supplies exactly one conditions group. Assets remain untouched.
    public static func latestPair(in sessions: [MeasurementProvenance]) -> [MeasurementProvenance] {
        Array(sessions.sorted {
            $0.createdAt == $1.createdAt ? $0.id.rawValue > $1.id.rawValue : $0.createdAt > $1.createdAt
        }.prefix(2))
    }

    public static func groupID(for session: MeasurementProvenance) -> ESSRepeatabilityGroupID? {
        guard let microphoneCalibrationAssetID = session.microphoneCalibrationAssetID,
              let duration = session.sweepDurationSeconds,
              let start = session.sweepStartFrequencyHz,
              let end = session.sweepEndFrequencyHz,
              let level = session.sweepLevelDBFS,
              let preRoll = session.preRollFrames,
              let tail = session.tailFrames else { return nil }
        var components = [
            session.physicalSpeakerID.rawValue,
            session.endpointBinding.deviceUID,
            String(session.endpointBinding.channel),
            session.measurementPositionID.rawValue,
            String(format: "%.6f", session.sampleRate),
            session.microphoneInputDeviceUID,
            microphoneCalibrationAssetID.uuidString.lowercased(),
            session.microphoneOrientation.rawValue,
            String(format: "%.6f", duration),
            String(format: "%.6f", start),
            String(format: "%.6f", end),
            String(format: "%.6f", level),
            String(preRoll),
            String(tail),
            session.analyzerVersion,
            String(session.analysisSweepStartFrame ?? -1),
            String(session.analysisSweepFrameCount ?? -1),
            String(session.clockSyncPilotFrameCount ?? -1),
            String(session.clockSyncLeadingPilotStartFrame ?? -1),
            String(session.clockSyncTrailingPilotStartFrame ?? -1),
            session.appliedFIRFilterID?.rawValue ?? "uncorrected",
            session.appliedFIRCoefficientChecksum ?? "uncorrected",
            String(format: "%.6f", session.appliedFIRWetMix ?? 0),
            String(format: "%.6f", session.appliedFIRInputTrimDB ?? 0),
            session.verificationSourceSessionID?.rawValue ?? "none"
        ]
        // Preserve legacy keys verbatim: saved FIR admission receipts can
        // still refer to these identities. Only the new protocol extends it.
        if session.acousticReferenceEndpoint != nil || session.acousticPilotLevelDBFS != nil
            || session.measurementConditionSignature != nil {
            components += [
            session.acousticReferenceEndpoint?.deviceUID ?? "self-pilot",
            String(session.acousticReferenceEndpoint?.channel ?? -1),
            String(session.acousticPilotLevelDBFS ?? -999),
            session.measurementConditionSignature ?? "legacy"
            ]
        }
        return .init(rawValue: components.joined(separator: "|"))
    }

    public static func evaluate(
        groupID: ESSRepeatabilityGroupID,
        reports: [RawESSReanalysisReport],
        thresholds: ESSRepeatabilityThresholds = .init()
    ) throws -> ESSRepeatabilityReport {
        let reports = reports.sorted { $0.sessionID.rawValue < $1.sessionID.rawValue }
        guard reports.count >= 2,
              Set(reports.map(\.sessionID)).count == reports.count else {
            throw error(L("Repeatability 至少需要兩個不同的 session。", "Repeatability requires at least two distinct sessions."))
        }
        guard reports.allSatisfy(\.passed) else {
            throw error(L("所有 session 必須先通過 raw offline reanalysis。", "All sessions must pass raw offline reanalysis first."))
        }
        guard let first = reports.first, !first.repeatabilityFrequencyResponse.isEmpty else {
            throw error(L("Session 沒有可比較的 frequency response。", "Sessions have no comparable frequency response."))
        }
        for report in reports.dropFirst() {
            guard report.repeatabilityFrequencyResponse.count
                    == first.repeatabilityFrequencyResponse.count,
                  zip(report.repeatabilityFrequencyResponse,
                      first.repeatabilityFrequencyResponse).allSatisfy({
                      abs($0.frequencyHz - $1.frequencyHz) <= max(0.001, $1.frequencyHz * 1.0e-6)
                  }) else {
                throw error(L("Session frequency grid 不一致。", "Session frequency grids do not match."))
            }
        }
        let arrivals = reports.map(\.repeatabilityArrivalMilliseconds)
        let usesTransportNormalizedArrival = reports.allSatisfy {
            $0.transportNormalizedArrivalMilliseconds?.isFinite == true
        }
        let arrivalSpread = (arrivals.max() ?? 0) - (arrivals.min() ?? 0)
        let polarityConsistent = Set(reports.map(\.repeatabilityImpulsePositive)).count == 1
        var magnitudeSpreads: [Double] = []
        magnitudeSpreads.reserveCapacity(first.repeatabilityFrequencyResponse.count)
        for index in first.repeatabilityFrequencyResponse.indices {
            let values = reports.map { $0.repeatabilityFrequencyResponse[index].magnitudeDB }
            magnitudeSpreads.append((values.max() ?? 0) - (values.min() ?? 0))
        }
        let rmsSpread = sqrt(
            magnitudeSpreads.reduce(0) { $0 + $1 * $1 }
                / Double(max(1, magnitudeSpreads.count))
        )
        let sortedSpreads = magnitudeSpreads.sorted()
        let p95Index = min(
            sortedSpreads.count - 1,
            max(0, Int(ceil(Double(sortedSpreads.count) * 0.95)) - 1)
        )
        let p95Spread = sortedSpreads[p95Index]
        let maximumSpread = sortedSpreads.last ?? 0
        let minimumSNR = reports.map(\.quality.signalToNoiseDB).min() ?? 0
        var timingReasons: [String] = []
        var magnitudeReasons: [String] = []
        if reports.contains(where: {
            $0.pilotClockDriftEstimate != nil && !$0.timingPhaseEligible
        }) {
            timingReasons.append(L("至少一個 pilot session 未通過 clock-drift correction；timing repeatability 無效", "At least one pilot session failed clock-drift correction; timing repeatability is invalid"))
        }
        if arrivalSpread > thresholds.maximumArrivalSpreadMilliseconds {
            timingReasons.append(String(
                format: usesTransportNormalizedArrival
                    ? L("pilot-normalized arrival spread %.3f ms 超過 %.3f ms", "pilot-normalized arrival spread %.3f ms exceeds %.3f ms")
                    : L("arrival spread %.3f ms 超過 %.3f ms", "arrival spread %.3f ms exceeds %.3f ms"),
                arrivalSpread,
                thresholds.maximumArrivalSpreadMilliseconds
            ))
        }
        if !polarityConsistent { timingReasons.append(L("impulse polarity 不一致", "impulse polarity is inconsistent")) }
        if rmsSpread > thresholds.maximumMagnitudeRMSSpreadDB {
            magnitudeReasons.append(String(format: L("magnitude RMS spread %.2f dB 超過 %.2f dB", "magnitude RMS spread %.2f dB exceeds %.2f dB"), rmsSpread, thresholds.maximumMagnitudeRMSSpreadDB))
        }
        if p95Spread > thresholds.maximumMagnitudeP95SpreadDB {
            magnitudeReasons.append(String(format: L("magnitude P95 spread %.2f dB 超過 %.2f dB", "magnitude P95 spread %.2f dB exceeds %.2f dB"), p95Spread, thresholds.maximumMagnitudeP95SpreadDB))
        }
        if minimumSNR < thresholds.minimumSignalToNoiseDB {
            magnitudeReasons.append(String(format: L("最低 SNR %.1f dB 低於 %.1f dB", "minimum SNR %.1f dB is below %.1f dB"), minimumSNR, thresholds.minimumSignalToNoiseDB))
        }
        let reasons = timingReasons + magnitudeReasons
        return .init(
            groupID: groupID,
            sessionIDs: reports.map(\.sessionID),
            evaluatedAt: Date(),
            arrivalSpreadMilliseconds: arrivalSpread,
            polarityConsistent: polarityConsistent,
            magnitudeRMSSpreadDB: rmsSpread,
            magnitudeP95SpreadDB: p95Spread,
            magnitudeMaximumSpreadDB: maximumSpread,
            minimumSignalToNoiseDB: minimumSNR,
            frequencyPointCount: magnitudeSpreads.count,
            thresholds: thresholds,
            magnitudePassed: magnitudeReasons.isEmpty,
            timingPassed: timingReasons.isEmpty,
            magnitudeFailureReasons: magnitudeReasons,
            timingFailureReasons: timingReasons,
            passed: reasons.isEmpty,
            failureReasons: reasons
        )
    }

    private static func error(_ message: String) -> NSError {
        NSError(
            domain: "AudioMatrixRouter.ESSRepeatability",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
