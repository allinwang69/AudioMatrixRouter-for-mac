import Foundation

/// Deliberately separate from DRC Before sessions: these pilots come from a
/// fixed reference speaker, so old same-speaker pilot provenance cannot qualify.
public struct CommonTimingTake: Codable, Equatable, Sendable {
    public var channelID: String
    public var relativeArrivalMS: Double
    public var phaseResponse: [CalibrationFrequencyPoint]
    public var earlyImpulse: [Double]
    public var signalToNoiseDB: Double
    public var confidence: Double
    public var driftPPM: Double
    public var rawAssetIDs: [UUID]
    public var arrivalEvidence: CommonTimingArrivalEvidence? = nil
    public var analysisSweepStartFrame: Int? = nil
    public var analysisSweepFrameCount: Int? = nil
    public var preRollFrames: Int? = nil
    public var leadingPilotFrameCount: Int? = nil
    public var trailingPilotStartFrame: Int? = nil
    public init(channelID: String, relativeArrivalMS: Double,
                phaseResponse: [CalibrationFrequencyPoint], earlyImpulse: [Double],
                signalToNoiseDB: Double, confidence: Double, driftPPM: Double, rawAssetIDs: [UUID]) {
        self.channelID = channelID; self.relativeArrivalMS = relativeArrivalMS
        self.phaseResponse = phaseResponse; self.earlyImpulse = earlyImpulse
        self.signalToNoiseDB = signalToNoiseDB; self.confidence = confidence
        self.driftPPM = driftPPM; self.rawAssetIDs = rawAssetIDs
    }
}

public struct CommonTimingAdjustment: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var relativeArrivalMS: Double
    public var repeatabilityMS: Double
    public var delayMS: Double
    public var invertPolarity: Bool?
    public var polarityCorrelation: Double?
    public var phaseLagDegrees: Double?
    public var phaseReferenceHz: Double
    public var phaseBeforeErrorDegrees: Double?
    public var phaseAfterErrorDegrees: Double?
    public var notes: String
}

public struct CommonTimingPlan: Codable, Equatable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var profileID: UUID
    public var positionID: MeasurementPositionID
    public var microphoneUID: String
    public var microphoneAssetID: UUID
    public var orientation: CalibrationMicrophoneOrientation?
    public var sampleRate: Double
    public var bankSignature: String
    public var referenceChannelID: String
    public var originalChannels: [CalibrationChannel]
    public var takes: [CommonTimingTake]
    public var adjustments: [CommonTimingAdjustment]
    public var appliedAt: Date?
    public var appliedChannels: [CalibrationChannel]? = nil
    public var afterTakes: [CommonTimingTake]? = nil
    public var afterResults: [CommonTimingAfterResult]? = nil
    public var afterMeasuredAt: Date? = nil
    public var sweepTargets: [LevelCalibrationTarget]? = nil
    public init(id: UUID, createdAt: Date, profileID: UUID, positionID: MeasurementPositionID,
                microphoneUID: String, microphoneAssetID: UUID,
                orientation: CalibrationMicrophoneOrientation?, sampleRate: Double,
                bankSignature: String, referenceChannelID: String,
                originalChannels: [CalibrationChannel], takes: [CommonTimingTake],
                adjustments: [CommonTimingAdjustment], appliedAt: Date?) {
        self.id = id; self.createdAt = createdAt; self.profileID = profileID
        self.positionID = positionID; self.microphoneUID = microphoneUID
        self.microphoneAssetID = microphoneAssetID; self.orientation = orientation
        self.sampleRate = sampleRate; self.bankSignature = bankSignature
        self.referenceChannelID = referenceChannelID; self.originalChannels = originalChannels
        self.takes = takes; self.adjustments = adjustments; self.appliedAt = appliedAt
    }
}

public enum CommonTimingVerificationStatus: String, Codable, Sendable {
    case passed, failed, notEvaluated, notApplicable
    public var label: String {
        switch self {
        case .passed: return L("通過", "Pass")
        case .failed: return L("未通過", "Fail")
        case .notEvaluated: return L("無法判定／待驗證", "Inconclusive / Pending Verification")
        case .notApplicable: return L("不在本次驗收範圍", "Out of Verification Scope")
        }
    }
}

public struct CommonTimingAfterResult: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var passed: Bool
    public var detail: String
    // Optional for backward-compatible decoding of saved reports.
    public var status: CommonTimingVerificationStatus? = nil
    public var delayStatus: CommonTimingVerificationStatus? = nil
    public var polarityStatus: CommonTimingVerificationStatus? = nil
    public var allPassStatus: CommonTimingVerificationStatus? = nil
    public var outcome: CommonTimingVerificationStatus { status ?? (passed ? .passed : .failed) }
}

public enum CommonTimingAlignment {
    public static func verifyAfter(plan: CommonTimingPlan, targets: [LevelCalibrationTarget],
                                   takes: [CommonTimingTake]) throws -> [CommonTimingAfterResult] {
        let rawIDs = takes.flatMap(\.rawAssetIDs)
        let targetIDs = Set(targets.map(\.channelID))
        guard plan.appliedAt != nil, targets.count >= 2, targetIDs.count == targets.count,
              targetIDs == Set(plan.adjustments.map(\.id)),
              targetIDs.contains(plan.referenceChannelID),
              targets.first(where: { $0.channelID == plan.referenceChannelID })?.role.isLowFrequency == false,
              Set(takes.map(\.channelID)).isSubset(of: targetIDs),
              rawIDs.count == Set(rawIDs).count,
              Set(rawIDs).isDisjoint(with: plan.takes.flatMap(\.rawAssetIDs)) else {
            throw error(L("After 必須量測已套用方案的相同聲道與全新 Raw，不能沿用 Before。", "After verification must measure the same channels from the applied plan with new raw captures; Before captures cannot be reused."))
        }
        // A verification report is not an application plan: retain valid
        // per-channel evidence even when another channel has no qualified pair.
        let groups = Dictionary(grouping: takes, by: \.channelID)
        let reference = groups[plan.referenceChannelID] ?? []
        let referenceTarget = targets.first { $0.channelID == plan.referenceChannelID }!
        let referenceProblem = pairProblem(target: referenceTarget, pair: reference)
        return targets.map { target in
            let pair = groups[target.channelID] ?? []
            if let problem = pairProblem(target: target, pair: pair) {
                return unavailableAfter(target: target, detail: L("量測品質／配對未完成：", "Measurement quality / pairing incomplete: ") + problem)
            }
            if let referenceProblem {
                return unavailableAfter(target: target, detail: L("此聲道配對合格，但固定參考未完成：", "Channel pair qualified, but fixed reference is incomplete: ") + referenceProblem)
            }
            let referenceArrival = reference.map(\.relativeArrivalMS).reduce(0, +) / 2
            let arrival = pair.map(\.relativeArrivalMS).reduce(0, +) / 2
            if target.role.isLowFrequency {
                let frequency = plan.adjustments.first { $0.id == target.channelID }!.phaseReferenceHz
                guard let residual = crossoverResidual(target: pair, reference: reference, frequency: frequency) else {
                    return unavailableAfter(target: target, detail: L("After 交越相位不穩定／深谷／頻帶不足；不標示成功。", "After crossover phase is unstable, deeply nulled, or has insufficient band coverage; not marked as passed."))
                }
                let outcome: CommonTimingVerificationStatus = residual <= 30 ? .passed : .failed
                return .init(id: target.channelID, name: target.displayName, passed: residual <= 30,
                    detail: String(
                        format: L(
                            "After 交越相位 RMS %.1f°／30°（固定參考配對）；驗證實際 Delay＋Polarity＋All-pass 的合成結果，不單獨認證極性；低頻 IR peak 不當作寬頻飛行時間。",
                            "After crossover phase RMS %.1f° / 30° (fixed-reference pair); verifies combined Delay + Polarity + All-pass result without certifying polarity alone; low-frequency IR peak is not treated as broadband time-of-flight."
                        ),
                        residual
                    ),
                    status: outcome, delayStatus: .notApplicable, polarityStatus: .notApplicable, allPassStatus: outcome)
            }
            let errorMS = abs(arrival - referenceArrival)
            let hasPolaritySuggestion = plan.adjustments.first { $0.id == target.channelID }?.invertPolarity != nil
            let polarities = zip(pair, reference).map { correlation($0.earlyImpulse, $1.earlyImpulse) }
            let polarityPassed = !hasPolaritySuggestion || polarities.allSatisfy { $0 >= 0.85 }
            let delayStatus: CommonTimingVerificationStatus = errorMS <= 0.2 ? .passed : .failed
            let polarityStatus: CommonTimingVerificationStatus = hasPolaritySuggestion
                ? (polarityPassed ? .passed : .failed) : .notEvaluated
            let outcome: CommonTimingVerificationStatus = delayStatus == .failed || polarityStatus == .failed
                ? .failed : (polarityStatus == .notEvaluated ? .notEvaluated : .passed)
            return .init(id: target.channelID, name: target.displayName, passed: outcome == .passed,
                detail: String(
                    format: L(
                        "After 相對參考到達差 %.3f ms／0.200 ms；%@。全頻 All-pass 保留手動設定，不在自動驗收範圍。",
                        "After arrival offset vs. reference %.3f ms / 0.200 ms; %@. Full-range all-pass remains manual and is outside automatic verification."
                    ),
                    errorMS,
                    hasPolaritySuggestion
                        ? String(
                            format: L(
                                "相對極性%@（兩次波形相關 %.3f／%.3f，需各 ≥0.850）",
                                "relative polarity %@ (waveform correlations %.3f / %.3f, each requires ≥0.850)"
                            ),
                            polarityPassed ? L("驗證通過", "verified") : L("未通過", "failed"),
                            polarities[0], polarities[1]
                        )
                        : L("波形不相似，極性仍無法驗證（非全面 PASS）", "waveforms are dissimilar; polarity remains unverified (not a full PASS)")
                ),
                status: outcome, delayStatus: delayStatus, polarityStatus: polarityStatus, allPassStatus: .notApplicable)
        }
    }

    private static func unavailableAfter(target: LevelCalibrationTarget, detail: String) -> CommonTimingAfterResult {
        .init(id: target.channelID, name: target.displayName, passed: false, detail: detail,
            status: .notEvaluated, delayStatus: target.role.isLowFrequency ? .notApplicable : .notEvaluated,
            polarityStatus: target.role.isLowFrequency ? .notApplicable : .notEvaluated,
            allPassStatus: target.role.isLowFrequency ? .notEvaluated : .notApplicable)
    }

    /// Always produces a saved/displayable report, including interrupted or
    /// invalid-context batches. Invalid context can never retain a green PASS.
    public static func reportAfter(plan: CommonTimingPlan, batch: CommonTimingCaptureBatch,
                                   invalidationReason: String? = nil) -> [CommonTimingAfterResult] {
        let c = batch.context
        let contextMatches = c.verificationPlanID == plan.id && c.profileID == plan.profileID
            && c.positionID == plan.positionID && c.microphoneUID == plan.microphoneUID
            && c.microphoneAssetID == plan.microphoneAssetID && c.orientation == plan.orientation
            && c.sampleRate == plan.sampleRate && c.bankSignature == plan.bankSignature
            && c.referenceChannelID == plan.referenceChannelID && c.channels == plan.appliedChannels
            && c.targets == plan.sweepTargets
        let reason = invalidationReason ?? batch.blockingReason
            ?? (contextMatches ? nil : L("方案／播放／量測條件不符；不認證本次錄音。", "Plan, playback, or measurement conditions do not match; this capture cannot be certified."))
        if let reason {
            return c.targets.map { unavailableAfter(target: $0, detail: reason) }
        }
        do {
            return try verifyAfter(plan: plan, targets: c.targets, takes: batch.takes).map { result in
                var result = result
                if result.outcome == .notEvaluated,
                   let target = c.targets.first(where: { $0.channelID == result.id }),
                   pairProblem(target: target, pair: batch.pair(for: target)) != nil,
                   let last = batch.attempts.last(where: { $0.channelID == result.id && !$0.singleTakePassed }) {
                    result.detail += L(" 最近未採納：", " Latest rejected attempt: ") + last.detail
                }
                return result
            }
        } catch {
            return c.targets.map { unavailableAfter(target: $0, detail: error.localizedDescription) }
        }
    }

    private static func crossoverResidual(target: [CommonTimingTake], reference: [CommonTimingTake],
                                          frequency: Double) -> Double? {
        let frequencies = target[0].phaseResponse.map(\.frequencyHz).filter {
            (frequency / sqrt(2)...frequency * sqrt(2)).contains($0)
        }
        guard frequencies.count >= 6 else { return nil }
        var errors: [Double] = []
        for f in frequencies {
            let phases = (target + reference).compactMap { take -> Double? in
                guard let point = take.phaseResponse.min(by: { abs(log($0.frequencyHz / f)) < abs(log($1.frequencyHz / f)) }),
                      abs(log(point.frequencyHz / f)) < 0.04, point.magnitudeDB > -20,
                      point.phaseDegrees.isFinite else { return nil }
                return point.phaseDegrees
            }
            guard phases.count == 4, abs(OutputTimingVisualization.wrap(phases[0] - phases[1])) <= 10,
                  abs(OutputTimingVisualization.wrap(phases[2] - phases[3])) <= 10 else { return nil }
            errors += [OutputTimingVisualization.wrap(phases[0] - phases[2]),
                       OutputTimingVisualization.wrap(phases[1] - phases[3])]
        }
        return sqrt(errors.reduce(0) { $0 + $1 * $1 } / Double(errors.count))
    }

    /// All targets must have exactly two NEW fixed-reference takes. Nothing is
    /// clamped into a falsely successful plan if a delay exceeds DSP capacity.
    public static func pairProblem(target: LevelCalibrationTarget, pair: [CommonTimingTake]) -> String? {
        guard pair.count == 2 else { return L("需兩次單次合格錄音，目前 \(pair.count) / 2。", "Requires two qualified takes; currently \(pair.count) / 2.") }
        guard pair.allSatisfy({ hasCurrentArrivalEvidence($0, lowFrequency: target.role.isLowFrequency) }) else {
            return L("舊版／無效的到達點定位證據；請用新版重新量測 Timing，不混用新舊定位值。", "Legacy or invalid arrival-location evidence; re-measure timing with the current locator instead of mixing old and new values.")
        }
        guard pair.allSatisfy({ $0.channelID == target.channelID
            && $0.relativeArrivalMS.isFinite && abs($0.relativeArrivalMS) <= 100
            && $0.signalToNoiseDB.isFinite && $0.signalToNoiseDB >= 20
            && $0.confidence.isFinite && (0.3...1).contains($0.confidence)
            && $0.driftPPM.isFinite && abs($0.driftPPM) <= 20
            && !$0.phaseResponse.isEmpty && !$0.earlyImpulse.isEmpty
            && $0.earlyImpulse.allSatisfy(\.isFinite)
            && $0.rawAssetIDs.count == 3 && Set($0.rawAssetIDs).count == 3 }),
              Set(pair[0].rawAssetIDs).isDisjoint(with: pair[1].rawAssetIDs) else {
            return L("共同參考／SNR／信心／Raw 身分未通過，不採用此配對。", "Common reference, SNR, confidence, or raw provenance check failed; pair rejected.")
        }
        let spread = abs(pair[0].relativeArrivalMS - pair[1].relativeArrivalMS)
        let limit = target.role.isLowFrequency ? 0.5 : 0.1
        return spread <= limit ? nil : String(
            format: L("兩次到達差 %.3f ms 超過 %.3f ms；需重新取得一致配對。", "Arrival spread between takes is %.3f ms (exceeds %.3f ms); retake to obtain a consistent pair."),
            spread, limit
        )
    }

    public static func hasCurrentArrivalEvidence(_ take: CommonTimingTake, lowFrequency: Bool) -> Bool {
        guard let e = take.arrivalEvidence else { return false }
        return e.version == CommonTimingArrivalLocator.version
            && e.method == (lowFrequency ? "band-limited-envelope" : "band-limited-noise-aware-onset")
            && e.bandStartHz.isFinite && e.bandEndHz.isFinite && e.bandStartHz >= 20 && e.bandEndHz > e.bandStartHz
            && e.peakToNoiseDB.isFinite && e.peakToNoiseDB >= 15
            && e.thresholdToNoiseRatio.isFinite && e.thresholdToNoiseRatio >= 6
    }

    public static func adjustments(
        targets: [LevelCalibrationTarget], takes: [CommonTimingTake],
        referenceChannelID: String, crossoverHz: Double, sampleRate: Double,
        referenceAllPass: CalibrationChannel? = nil
    ) throws -> [CommonTimingAdjustment] {
        guard targets.count >= 2, takes.count == targets.count * 2,
              Set(targets.map(\.channelID)).count == targets.count,
              Set(takes.map(\.channelID)) == Set(targets.map(\.channelID)),
              Set(takes.flatMap(\.rawAssetIDs)).count == takes.count * 3,
              let reference = targets.first(where: { $0.channelID == referenceChannelID }),
              !reference.role.isLowFrequency,
              crossoverHz.isFinite, (30...200).contains(crossoverHz),
              sampleRate.isFinite, (8_000...384_000).contains(sampleRate) else {
            throw error(L("請指定唯一全頻參考與 30–200 Hz 交越頻率。", "Specify a unique full-range reference channel and a 30–200 Hz crossover frequency."))
        }
        let groups = Dictionary(grouping: takes, by: \.channelID)
        var arrivals: [String: Double] = [:]
        for target in targets {
            let pair = groups[target.channelID] ?? []
            if let reason = pairProblem(target: target, pair: pair) {
                throw error(L("\(target.displayName)：\(reason) 不產生部分自動套用。", "\(target.displayName): \(reason) Partial auto-apply will not be generated."))
            }
            arrivals[target.channelID] = (pair[0].relativeArrivalMS + pair[1].relativeArrivalMS) / 2
        }
        let latest = arrivals.values.max() ?? 0
        guard let earliest = arrivals.values.min(), latest - earliest <= 100 else {
            throw error(L("所需延遲超過 100 ms；請檢查裝置／參考，不截斷成假成功。", "Required delay exceeds 100 ms; check devices and reference instead of clamping into a false pass."))
        }
        let referenceTakes = groups[referenceChannelID]!
        let referenceDelay = latest - arrivals[referenceChannelID]!
        return targets.map { target in
            let pair = groups[target.channelID]!
            let delay = latest - arrivals[target.channelID]!
            var adjustment = CommonTimingAdjustment(
                id: target.channelID, name: target.displayName,
                relativeArrivalMS: arrivals[target.channelID]!,
                repeatabilityMS: abs(pair[0].relativeArrivalMS - pair[1].relativeArrivalMS),
                delayMS: delay, invertPolarity: nil, polarityCorrelation: nil,
                phaseLagDegrees: nil, phaseReferenceHz: crossoverHz,
                phaseBeforeErrorDegrees: nil, phaseAfterErrorDegrees: nil,
                notes: L("Delay 為共同參考計算；Polarity 無可信相似波形時保留手動值。", "Delay calculated from common reference; polarity kept manual when waveforms are not reliably similar."))
            if target.channelID == referenceChannelID {
                adjustment.invertPolarity = false
                adjustment.notes = L("相對極性錨點；不是絕對接線極性驗證。All-pass 保留手動值。", "Relative polarity anchor (not an absolute wiring polarity test). All-pass kept manual.")
            } else if !target.role.isLowFrequency {
                let correlations = zip(pair, referenceTakes).map { correlation($0.earlyImpulse, $1.earlyImpulse) }
                if correlations.allSatisfy({ abs($0) >= 0.85 }),
                   correlations[0] * correlations[1] > 0 {
                    adjustment.invertPolarity = correlations[0] < 0
                    adjustment.polarityCorrelation = correlations.reduce(0, +) / 2
                    adjustment.notes = L("兩次 direct/early 波形高相似且極性一致的相對極性建議；All-pass 保留手動值。", "Relative polarity recommendation from two highly correlated, polarity-consistent direct/early waveforms; all-pass kept manual.")
                }
            } else if let phase = crossoverFit(
                target: pair, reference: referenceTakes, targetDelay: delay,
                referenceDelay: referenceDelay, frequency: crossoverHz,
                sampleRate: sampleRate, referenceAllPass: referenceAllPass
            ) {
                adjustment.invertPolarity = phase.inverted
                adjustment.phaseLagDegrees = phase.lag
                adjustment.phaseBeforeErrorDegrees = phase.before
                adjustment.phaseAfterErrorDegrees = phase.after
                adjustment.notes = L("僅最佳化此低頻輸出與固定全頻參考在交越 ±½ octave 的相位；預測建議，仍需 After 合成實測。", "Optimizes phase only between this low-frequency output and the fixed full-range reference within ±½ octave of crossover; advisory prediction—verify with an After summation measurement.")
            } else {
                adjustment.notes = L("低頻交越相位資料不足／不穩定或未改善；只建議 Delay，保留手動 Polarity／All-pass。", "Insufficient, unstable, or unimproved low-frequency crossover phase data; recommending Delay only and keeping manual Polarity / All-pass.")
            }
            return adjustment
        }
    }

    public static func analyze(
        target: LevelCalibrationTarget, program: ESSClockSynchronizedProgram,
        capture: [Float], configuration: SweepMeasurementConfiguration,
        microphoneCalibration: [CalibrationFrequencyPoint]
    ) throws -> (take: CommonTimingTake, impulse: [Float], impulseSampleRate: Double) {
        guard !capture.isEmpty, capture.allSatisfy(\.isFinite) else {
            throw CommonTimingAnalysisFailure(L("錄音為空／包含非有限值；停止重試，不採納 Timing。", "Capture is empty or contains non-finite values; retries stopped and timing rejected."), retryable: false)
        }
        let capturePeak = capture.map { abs($0) }.max() ?? 1
        let clipped = capture.filter { abs($0) >= 0.98 }.count
        guard clipped == 0 else {
            throw CommonTimingAnalysisFailure(String(
                format: L(
                    "麥克風 clipping：%d samples，peak %.2f dBFS；停止重試，請降低量測電平。",
                    "Microphone clipping: %d samples, peak %.2f dBFS; retries stopped—lower the measurement level."
                ),
                clipped, 20 * log10(Double(capturePeak))
            ),
                retryable: false, metrics: ["clippedSamples": Double(clipped), "peakDBFS": 20 * log10(Double(capturePeak))])
        }
        let start = configuration.preRollFrames + program.sweepRange.lowerBound
        func analyzeCapture(_ samples: [Float]) throws -> SweepAnalysisResult {
            try SweepMeasurementAnalyzer.analyze(
                excitation: Array(program.samples[program.sweepRange]), capture: samples,
                preRollFrames: start, sampleRate: configuration.sampleRate,
                lowFrequencyRole: target.role.isLowFrequency,
                analysisFrequencyRange: configuration.startFrequencyHz...configuration.endFrequencyHz,
                microphoneCalibration: microphoneCalibration,
                qualityPreRollFrames: configuration.preRollFrames, qualitySignalStartFrames: start)
        }
        let raw = try analyzeCapture(capture)
        let pilot: ESSPilotClockDriftEstimate
        do {
            pilot = try ESSClockSyncPilot.estimateFixedReference(program: program, capture: capture,
                preRollFrames: configuration.preRollFrames)
        } catch {
            throw CommonTimingAnalysisFailure(error.localizedDescription,
                metrics: ["snrDB": raw.quality.signalToNoiseDB])
        }
        guard pilot.reliable, pilot.leadingAbsoluteCorrelation >= 0.2,
              pilot.trailingAbsoluteCorrelation >= 0.2 else {
            throw CommonTimingAnalysisFailure(String(
                format: L(
                    "固定參考 pilot 不可靠：leading %.3f / trailing %.3f（需 ≥0.200），drift %+.2f ppm；檢查參考 routing／噪音。",
                    "Fixed-reference pilot unreliable: leading %.3f / trailing %.3f (requires ≥0.200), drift %+.2f ppm; check reference routing and ambient noise."
                ),
                pilot.leadingAbsoluteCorrelation, pilot.trailingAbsoluteCorrelation, pilot.estimatedPartsPerMillion
            ),
                metrics: ["snrDB": raw.quality.signalToNoiseDB, "pilotLeadingCorrelation": pilot.leadingAbsoluteCorrelation,
                          "pilotTrailingCorrelation": pilot.trailingAbsoluteCorrelation, "originalDriftPPM": pilot.estimatedPartsPerMillion])
        }
        let derived = try ESSClockDriftCorrector.correctedCapture(capture,
            anchorFrame: pilot.leadingPilotPositionFrames,
            partsPerMillion: pilot.estimatedPartsPerMillion, reliable: true)
        let result = try analyzeCapture(derived)
        let residual = try ESSClockSyncPilot.estimate(program: program, capture: derived,
            preRollFrames: configuration.preRollFrames,
            approximateArrivalMilliseconds: (pilot.leadingPilotPositionFrames
                - Double(configuration.preRollFrames + program.leadingPilotRange.lowerBound))
                * 1_000 / configuration.sampleRate, searchMilliseconds: 100)
        guard result.quality.passed, residual.reliable,
              abs(residual.estimatedPartsPerMillion) <= 20 else {
            let q = result.quality
            var reasons: [String] = []
            if q.signalToNoiseDB < 20 {
                reasons.append(String(
                    format: L(
                        "SNR %.2f < 20.00 dB（背景 %.2f／掃頻 %.2f dBFS）",
                        "SNR %.2f < 20.00 dB (background %.2f / sweep %.2f dBFS)"
                    ),
                    q.signalToNoiseDB, q.backgroundNoiseDBFS, q.sweepRegionRMSDBFS
                ))
            }
            if q.clippedSampleCount > 0 || q.capturePeakDBFS > -0.1 {
                reasons.append(String(
                    format: L(
                        "錄音 peak %.2f dBFS／clipping %d",
                        "capture peak %.2f dBFS / clipping %d"
                    ),
                    q.capturePeakDBFS, q.clippedSampleCount
                ))
            }
            if !residual.reliable || abs(residual.estimatedPartsPerMillion) > 20 {
                reasons.append(String(
                    format: L(
                        "重取樣殘差 %+.2f ppm／±20.00，reliable %@，pilot %.3f／%.3f",
                        "resampling residual %+.2f ppm / ±20.00, reliable %@, pilot %.3f / %.3f"
                    ),
                    residual.estimatedPartsPerMillion,
                    String(residual.reliable), residual.leadingAbsoluteCorrelation, residual.trailingAbsoluteCorrelation
                ))
            }
            throw CommonTimingAnalysisFailure(
                L("\(reasons.joined(separator: "；"))；未採納此錄音。", "\(reasons.joined(separator: "; ")); capture rejected."),
                retryable: q.clippedSampleCount == 0 && q.capturePeakDBFS <= -0.1,
                metrics: ["snrDB": q.signalToNoiseDB, "backgroundDBFS": q.backgroundNoiseDBFS,
                          "sweepDBFS": q.sweepRegionRMSDBFS, "peakDBFS": q.capturePeakDBFS,
                          "residualDriftPPM": residual.estimatedPartsPerMillion,
                          "pilotLeadingCorrelation": residual.leadingAbsoluteCorrelation,
                          "pilotTrailingCorrelation": residual.trailingAbsoluteCorrelation])
        }
        let referenceLatencyMS = (residual.leadingPilotPositionFrames
            - Double(configuration.preRollFrames + program.leadingPilotRange.lowerBound))
            * 1_000 / configuration.sampleRate
        let location: CommonTimingArrivalLocation
        do {
            location = try CommonTimingArrivalLocator.locate(impulse: result.rawImpulseResponse,
                sampleRate: result.rawImpulseSampleRate,
                measuredBand: configuration.startFrequencyHz...configuration.endFrequencyHz,
                lowFrequency: target.role.isLowFrequency, referenceLatencyMilliseconds: referenceLatencyMS)
        } catch var failure as CommonTimingAnalysisFailure {
            failure.metrics["snrDB"] = result.quality.signalToNoiseDB
            failure.metrics["residualDriftPPM"] = residual.estimatedPartsPerMillion
            throw failure
        }
        let relativeArrival = location.arrivalMilliseconds - referenceLatencyMS
        guard location.confidence.isFinite, (0.3...1).contains(location.confidence),
              relativeArrival.isFinite, abs(relativeArrival) <= 100 else {
            throw CommonTimingAnalysisFailure(String(
                format: L(
                    "到達信心 %.1f%%／至少30%%，共同參考到達 %+.3f ms／±100；未採納此錄音。",
                    "Arrival confidence %.1f%% / min 30%%, common-reference arrival %+.3f ms / ±100; capture rejected."
                ),
                location.confidence * 100, relativeArrival
            ),
                metrics: ["snrDB": result.quality.signalToNoiseDB, "confidence": location.confidence, "relativeArrivalMS": relativeArrival])
        }
        let peak = Int((location.arrivalMilliseconds * result.rawImpulseSampleRate / 1_000).rounded())
        let step = max(1, Int(result.rawImpulseSampleRate / 8_000))
        let early = (-4..<32).map { index -> Double in
            let frame = peak + index * step
            return location.timingImpulse.indices.contains(frame) ? Double(location.timingImpulse[frame]) : 0
        }
        var take = CommonTimingTake(channelID: target.channelID,
            relativeArrivalMS: relativeArrival,
            phaseResponse: result.frequencyResponse.map { point in
                .init(frequencyHz: point.frequencyHz, magnitudeDB: point.magnitudeDB,
                    phaseDegrees: OutputTimingVisualization.wrap(point.phaseDegrees
                        + 360 * point.frequencyHz * referenceLatencyMS / 1_000))
            }, earlyImpulse: early, signalToNoiseDB: result.quality.signalToNoiseDB,
            confidence: location.confidence, driftPPM: residual.estimatedPartsPerMillion,
            rawAssetIDs: [])
        take.arrivalEvidence = location.evidence
        return (take, result.rawImpulseResponse, result.rawImpulseSampleRate)
    }

    private static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        let dot = zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
        let norm = sqrt(a.reduce(0) { $0 + $1 * $1 } * b.reduce(0) { $0 + $1 * $1 })
        return norm > 1e-20 ? dot / norm : 0
    }

    private static func crossoverFit(
        target: [CommonTimingTake], reference: [CommonTimingTake],
        targetDelay: Double, referenceDelay: Double, frequency: Double,
        sampleRate: Double, referenceAllPass: CalibrationChannel?
    ) -> (inverted: Bool, lag: Double, before: Double, after: Double)? {
        let frequencies = target[0].phaseResponse.map(\.frequencyHz).filter {
            (frequency / sqrt(2)...frequency * sqrt(2)).contains($0)
        }
        guard frequencies.count >= 6 else { return nil }
        var errors: [(frequency: Double, phase: Double)] = []
        for f in frequencies {
            func phase(_ take: CommonTimingTake) -> Double? {
                guard let point = take.phaseResponse.min(by: { abs(log($0.frequencyHz / f)) < abs(log($1.frequencyHz / f)) }),
                      abs(log(point.frequencyHz / f)) < 0.04, point.magnitudeDB > -20,
                      point.phaseDegrees.isFinite else { return nil }
                return point.phaseDegrees
            }
            guard let t0 = phase(target[0]), let t1 = phase(target[1]),
                  let r0 = phase(reference[0]), let r1 = phase(reference[1]),
                  abs(OutputTimingVisualization.wrap(t0 - t1)) <= 10,
                  abs(OutputTimingVisualization.wrap(r0 - r1)) <= 10 else { return nil }
            for (t, r) in [(t0, r0), (t1, r1)] {
                let referencePhase = referenceAllPass.flatMap {
                    OutputTimingVisualization.point(channel: $0, frequencyHz: f, sampleRate: sampleRate)?.allPassPhaseDegrees
                } ?? 0
                errors.append((f, OutputTimingVisualization.wrap(t - r - referencePhase
                    - 360 * f * (targetDelay - referenceDelay) / 1_000)))
            }
        }
        func score(inverted: Bool, lag: Double) -> Double {
            let ratio = tan(.pi * lag / 360) / tan(.pi * frequency / sampleRate)
            let a = min(0.9999, max(-0.9999, (1 - ratio) / (1 + ratio)))
            let sum = errors.reduce(0.0) { sum, item in
                let w = 2 * Double.pi * item.frequency / sampleRate
                let allPass = lag == 0 ? 0 : (atan2(-sin(w), a + cos(w))
                    - atan2(-a * sin(w), 1 + a * cos(w))) * 180 / .pi
                let residual = OutputTimingVisualization.wrap(item.phase + allPass + (inverted ? 180 : 0))
                return sum + residual * residual
            }
            return sqrt(sum / Double(errors.count))
        }
        let before = score(inverted: false, lag: 0)
        var best = (inverted: false, lag: 0.0, before: before, after: before)
        for inverted in [false, true] {
            for lag in stride(from: 0.0, through: 170.0, by: 2) {
                let value = score(inverted: inverted, lag: lag)
                if value < best.after { best = (inverted, lag, before, value) }
            }
        }
        return best.after <= 30 && before - best.after >= 5 ? best : nil
    }

    private static func error(_ text: String) -> NSError {
        NSError(domain: "AudioMatrixRouter.CommonTiming", code: 1,
                userInfo: [NSLocalizedDescriptionKey: text])
    }
}
