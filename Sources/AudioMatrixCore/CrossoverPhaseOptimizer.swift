import Foundation

/// Offline complex crossover phase, delay and polarity advisor for Bass Management.
/// Uses reference-synchronized main/SUB (or derived sum − main) frequency responses
/// to search SUB delay (0...100 ms) and polarity inversion minimizing crossover-band
/// phase cancellation. Purely advisory: never mutates live playback parameters.
public enum CrossoverPhaseOptimizer {
    public enum SubResponseSource: String, Codable, Equatable, Sendable {
        case measuredDirect
        case derivedFromSumMinusMain

        public var label: String {
            switch self {
            case .measuredDirect: return L("實測 Main＋SUB", "Measured Main + SUB")
            case .derivedFromSumMinusMain: return L("由 Sum − Main 複數推導", "Complex-derived from Sum − Main")
            }
        }
    }

    public struct ChannelPairInput: Sendable {
        public let channelID: String
        public let channelName: String
        public let crossoverHz: Double
        public let main: [CalibrationFrequencyPoint]
        public let sub: [CalibrationFrequencyPoint]
        public let subSource: SubResponseSource

        public init(
            channelID: String,
            channelName: String,
            crossoverHz: Double,
            main: [CalibrationFrequencyPoint],
            sub: [CalibrationFrequencyPoint],
            subSource: SubResponseSource
        ) {
            self.channelID = channelID
            self.channelName = channelName
            self.crossoverHz = crossoverHz
            self.main = main
            self.sub = sub
            self.subSource = subSource
        }
    }

    public struct Candidate: Codable, Equatable, Sendable {
        public let delayMS: Double
        public let deltaDelayMS: Double
        public let invertPolarity: Bool
        public let crossoverLossRMSDB: Double
        public let maxCancellationDB: Double
        public let meanCrossoverGainDB: Double
        public let gainImprovementDB: Double
        public let crossoverBandPhaseErrorRMSDegrees: Double
        public let predictedSum: [CalibrationFrequencyPoint]

        public init(
            delayMS: Double,
            deltaDelayMS: Double,
            invertPolarity: Bool,
            crossoverLossRMSDB: Double,
            maxCancellationDB: Double,
            meanCrossoverGainDB: Double,
            gainImprovementDB: Double,
            crossoverBandPhaseErrorRMSDegrees: Double,
            predictedSum: [CalibrationFrequencyPoint]
        ) {
            self.delayMS = delayMS
            self.deltaDelayMS = deltaDelayMS
            self.invertPolarity = invertPolarity
            self.crossoverLossRMSDB = crossoverLossRMSDB
            self.maxCancellationDB = maxCancellationDB
            self.meanCrossoverGainDB = meanCrossoverGainDB
            self.gainImprovementDB = gainImprovementDB
            self.crossoverBandPhaseErrorRMSDegrees = crossoverBandPhaseErrorRMSDegrees
            self.predictedSum = predictedSum
        }
    }

    public struct Result: Codable, Equatable, Sendable {
        public let crossoverHz: Double
        public let channelIDs: [String]
        public let channelNames: [String]
        public let subSource: SubResponseSource
        public let current: Candidate
        public let recommended: Candidate
        public let candidates: [Candidate]
        public let summary: String
        public let advisoryNote: String

        public init(
            crossoverHz: Double,
            channelIDs: [String],
            channelNames: [String],
            subSource: SubResponseSource,
            current: Candidate,
            recommended: Candidate,
            candidates: [Candidate],
            summary: String,
            advisoryNote: String
        ) {
            self.crossoverHz = crossoverHz
            self.channelIDs = channelIDs
            self.channelNames = channelNames
            self.subSource = subSource
            self.current = current
            self.recommended = recommended
            self.candidates = candidates
            self.summary = summary
            self.advisoryNote = advisoryNote
        }
    }

    public struct Failure: LocalizedError {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    public static let minimumDelayMS: Double = 0.0
    public static let maximumDelayMS: Double = 100.0
    public static let defaultSearchSpanMS: Double = 20.0

    public struct TargetChannelSpec: Sendable {
        public let channelID: String
        public let channelName: String
        public let crossoverHz: Double
        public let expectedContextSignature: String

        public init(
            channelID: String,
            channelName: String,
            crossoverHz: Double,
            expectedContextSignature: String
        ) {
            self.channelID = channelID
            self.channelName = channelName
            self.crossoverHz = crossoverHz
            self.expectedContextSignature = expectedContextSignature
        }
    }

    /// Selects compatible `main` + `sub` (or `main` + `sum` deriving `sub`) pairs
    /// from a workbench group. Always requires `main` and `sub`/`sum` for each
    /// channel to share the exact same `contextSignature`. When `matchCurrentPlaybackReceipt`
    /// is true and `expectedContextSignature` has no usable `main`, falls back to the
    /// latest usable `main` matching `livePlaybackReceipt`, still strictly verifying
    /// identical `contextSignature` and `livePlaybackReceipt` on `sub`/`sum`.
    public static func selectMatchingInputs(
        group: MeasurementWorkbenchGroup,
        position: MeasurementPositionID,
        targets: [TargetChannelSpec],
        livePlaybackReceipt: String,
        matchCurrentPlaybackReceipt: Bool,
        mainsHumExclusion: MainsHumFrequencyExclusion = .none
    ) throws -> [ChannelPairInput] {
        func averagedResponse(_ takes: [BassAcousticTake]) -> [CalibrationFrequencyPoint] {
            let a = takes[0].response, b = takes[1].response
            return zip(a, b).map { x, y in
                let ax = pow(10, x.magnitudeDB / 20), px = x.phaseDegrees * .pi / 180
                let ay = pow(10, y.magnitudeDB / 20), py = y.phaseDegrees * .pi / 180
                let re = (ax * cos(px) + ay * cos(py)) * 0.5
                let im = (ax * sin(px) + ay * sin(py)) * 0.5
                return CalibrationFrequencyPoint(
                    frequencyHz: x.frequencyHz,
                    magnitudeDB: 20 * log10(max(1e-15, hypot(re, im))),
                    phaseDegrees: atan2(im, re) * 180 / .pi
                )
            }
        }

        var inputs: [ChannelPairInput] = []
        for target in targets {
            func usableTakes(
                for component: BassAcousticComponent,
                matchingContext context: String,
                requiredReceipt: String? = nil
            ) -> [BassAcousticTake]? {
                guard let attempt = group.attempts.last(where: {
                    $0.purpose == .bassAfter && $0.positionID == position
                        && $0.channelID == target.channelID && $0.bassComponent == component
                }),
                      attempt.outcome == .usable,
                      attempt.contextSignature == context,
                      (requiredReceipt == nil || attempt.bassPlaybackReceipt == requiredReceipt),
                      let takes = attempt.bassTakes,
                      BassAcousticMeasurement.componentRejection(
                          takes: takes, crossoverHz: target.crossoverHz, mainsHumExclusion: mainsHumExclusion
                      ) == nil else {
                    return nil
                }
                return takes
            }

            var resolvedContext = target.expectedContextSignature
            var requiredReceipt: String? = nil
            var mainTakes = usableTakes(for: .main, matchingContext: resolvedContext)
            if mainTakes == nil, matchCurrentPlaybackReceipt, !livePlaybackReceipt.isEmpty {
                if let fallbackMain = group.attempts.last(where: { attempt in
                    attempt.purpose == .bassAfter && attempt.positionID == position
                        && attempt.channelID == target.channelID && attempt.bassComponent == .main
                        && attempt.outcome == .usable
                        && attempt.bassPlaybackReceipt == liveReceiptOrEmpty(livePlaybackReceipt)
                        && (attempt.bassTakes.map {
                            BassAcousticMeasurement.componentRejection(
                                takes: $0, crossoverHz: target.crossoverHz, mainsHumExclusion: mainsHumExclusion
                            ) == nil
                        } ?? false)
                }) {
                    resolvedContext = fallbackMain.contextSignature
                    requiredReceipt = livePlaybackReceipt
                    mainTakes = fallbackMain.bassTakes
                }
            }

            guard let resolvedMain = mainTakes else { continue }
            let mainResp = averagedResponse(resolvedMain)
            if let subTakes = usableTakes(for: .sub, matchingContext: resolvedContext, requiredReceipt: requiredReceipt) {
                inputs.append(.init(
                    channelID: target.channelID,
                    channelName: target.channelName,
                    crossoverHz: target.crossoverHz,
                    main: mainResp,
                    sub: averagedResponse(subTakes),
                    subSource: .measuredDirect
                ))
            } else if let sumTakes = usableTakes(for: .sum, matchingContext: resolvedContext, requiredReceipt: requiredReceipt) {
                let sumResp = averagedResponse(sumTakes)
                let derivedSub = try deriveSubFromSumMinusMain(main: mainResp, sum: sumResp)
                inputs.append(.init(
                    channelID: target.channelID,
                    channelName: target.channelName,
                    crossoverHz: target.crossoverHz,
                    main: mainResp,
                    sub: derivedSub,
                    subSource: .derivedFromSumMinusMain
                ))
            }
        }
        return inputs
    }

    private static func liveReceiptOrEmpty(_ value: String) -> String { value }

    /// Derives `Z_sub(f) = Z_sum(f) - Z_main(f)` when both `main` and `sum` were
    /// captured under the same fixed acoustic reference and identical frequency grid.
    public static func deriveSubFromSumMinusMain(
        main: [CalibrationFrequencyPoint],
        sum: [CalibrationFrequencyPoint]
    ) throws -> [CalibrationFrequencyPoint] {
        guard !main.isEmpty, main.count == sum.count,
              zip(main, sum).allSatisfy({ abs($0.frequencyHz - $1.frequencyHz) <= 1e-6 && isValid($0) && isValid($1) }) else {
            throw Failure(L("主聲道與合流頻率網格不相容，無法推導 SUB 複數響應。", "Main and sum frequency grids are incompatible; cannot derive complex SUB response."))
        }
        return zip(main, sum).map { m, s in
            let zm = toComplex(m)
            let zs = toComplex(s)
            return fromComplex(m.frequencyHz, (zs.0 - zm.0, zs.1 - zm.1))
        }
    }

    /// Searches valid SUB `(delayMS, invertPolarity)` settings minimizing weighted
    /// crossover-band phase cancellation across one or more managed main channels.
    public static func optimize(
        inputs: [ChannelPairInput],
        currentSubDelayMS: Double,
        currentSubInvertPolarity: Bool,
        searchSpanMS: Double = defaultSearchSpanMS,
        mainsHumExclusion: MainsHumFrequencyExclusion = .none
    ) throws -> Result {
        guard !inputs.isEmpty else {
            throw Failure(L("至少需要一組主聲道與 SUB 響應才能執行交越最佳化。", "At least one Main + SUB response pair is required for crossover optimization."))
        }
        guard currentSubDelayMS.isFinite, (minimumDelayMS...maximumDelayMS).contains(currentSubDelayMS),
              searchSpanMS.isFinite, searchSpanMS >= 1, searchSpanMS <= 100 else {
            throw Failure(L("目前 SUB Delay 或搜尋範圍無效。", "Current SUB delay or search span is invalid."))
        }

        struct PreparedChannel {
            let crossoverHz: Double
            let frequencies: [Double]
            let mainComplex: [(Double, Double)]
            let subComplex: [(Double, Double)]
            let mainMagDB: [Double]
            let subMagDB: [Double]
            let bandIndices: [Int]
            let weights: [Double]
        }

        var prepared: [PreparedChannel] = []
        for input in inputs {
            guard input.crossoverHz.isFinite, (30...200).contains(input.crossoverHz),
                  input.main.count == input.sub.count, input.main.count >= 6,
                  zip(input.main, input.sub).allSatisfy({ abs($0.frequencyHz - $1.frequencyHz) <= 1e-6 && isValid($0) && isValid($1) }) else {
                throw Failure(L("\(input.channelName) 的分頻點或響應資料無效。", "Invalid crossover frequency or response data for \(input.channelName)."))
            }
            let lower = input.crossoverHz / sqrt(2.0)
            let upper = input.crossoverHz * sqrt(2.0)
            let bandIndices = input.main.indices.filter {
                let f = input.main[$0].frequencyHz
                return f >= lower && f <= upper && !mainsHumExclusion.excludes(f)
            }
            guard bandIndices.count >= 4 else {
                throw Failure(L("\(input.channelName) 在交越頻帶內有效頻點不足。", "Insufficient valid frequency points in the crossover band for \(input.channelName)."))
            }
            let mainC = input.main.map(toComplex)
            let subC = input.sub.map(toComplex)
            let weights = bandIndices.map { idx -> Double in
                let am = hypot(mainC[idx].0, mainC[idx].1)
                let asub = hypot(subC[idx].0, subC[idx].1)
                let hi = max(1e-15, max(am, asub))
                let lo = min(am, asub)
                // Weight frequencies where Main and SUB actually overlap in level.
                return max(0.05, lo / hi)
            }
            prepared.append(PreparedChannel(
                crossoverHz: input.crossoverHz,
                frequencies: input.main.map(\.frequencyHz),
                mainComplex: mainC,
                subComplex: subC,
                mainMagDB: input.main.map(\.magnitudeDB),
                subMagDB: input.sub.map(\.magnitudeDB),
                bandIndices: bandIndices,
                weights: weights
            ))
        }

        func evaluate(
            delayMS: Double,
            invertPolarity: Bool,
            baselineMeanGainDB: Double? = nil,
            includeCurve: Bool = false
        ) -> (score: Double, candidate: Candidate) {
            let deltaSec = (delayMS - currentSubDelayMS) / 1_000.0
            let sign: Double = (invertPolarity == currentSubInvertPolarity) ? 1.0 : -1.0

            var weightedLossSqSum = 0.0
            var weightedPhaseSqSum = 0.0
            var weightTotal = 0.0
            var worstCancelDB = -Double.infinity
            var gainSum = 0.0
            var gainCount = 0

            for ch in prepared {
                for (wIdx, idx) in ch.bandIndices.enumerated() {
                    let f = ch.frequencies[idx]
                    // Increasing SUB delay by +deltaSec adds phase rotation exp(-j * 2*pi*f*deltaSec).
                    let theta = -2.0 * Double.pi * f * deltaSec
                    let cosT = cos(theta), sinT = sin(theta)
                    let zs = ch.subComplex[idx]
                    let shiftedSub = (sign * (zs.0 * cosT - zs.1 * sinT), sign * (zs.0 * sinT + zs.1 * cosT))
                    let zm = ch.mainComplex[idx]
                    let sumC = (zm.0 + shiftedSub.0, zm.1 + shiftedSub.1)

                    let am = hypot(zm.0, zm.1)
                    let asub = hypot(shiftedSub.0, shiftedSub.1)
                    let asum = max(1e-15, hypot(sumC.0, sumC.1))
                    let idealMag = max(1e-15, am + asub)
                    let lossDB = max(0.0, 20.0 * log10(idealMag / asum))
                    let sumDB = 20.0 * log10(asum)
                    let cancelDB = max(ch.mainMagDB[idx], ch.subMagDB[idx]) - sumDB

                    let mainPhase = atan2(zm.1, zm.0) * 180.0 / Double.pi
                    let subPhase = atan2(shiftedSub.1, shiftedSub.0) * 180.0 / Double.pi
                    let phaseErr = SweepMeasurementAnalyzer.wrappedDegrees(subPhase - mainPhase)

                    let w = ch.weights[wIdx]
                    weightedLossSqSum += w * lossDB * lossDB
                    weightedPhaseSqSum += w * phaseErr * phaseErr
                    weightTotal += w
                    worstCancelDB = max(worstCancelDB, cancelDB)
                    gainSum += sumDB
                    gainCount += 1
                }
            }

            let lossRMS = sqrt(weightedLossSqSum / max(1e-15, weightTotal))
            let phaseRMS = sqrt(weightedPhaseSqSum / max(1e-15, weightTotal))
            let meanGain = gainSum / Double(max(1, gainCount))
            let deltaDelayMS = delayMS - currentSubDelayMS
            // Tiny delay-span tie-breaker prefers the physical group-delay minimum over +/-1 cycle aliases.
            let score = lossRMS + 0.005 * abs(deltaDelayMS)

            let curve: [CalibrationFrequencyPoint]
            if includeCurve, let first = prepared.first {
                curve = first.frequencies.indices.map { idx in
                    let f = first.frequencies[idx]
                    let theta = -2.0 * Double.pi * f * deltaSec
                    let cosT = cos(theta), sinT = sin(theta)
                    let zs = first.subComplex[idx]
                    let shiftedSub = (sign * (zs.0 * cosT - zs.1 * sinT), sign * (zs.0 * sinT + zs.1 * cosT))
                    let zm = first.mainComplex[idx]
                    return fromComplex(f, (zm.0 + shiftedSub.0, zm.1 + shiftedSub.1))
                }
            } else {
                curve = []
            }

            let candidate = Candidate(
                delayMS: delayMS,
                deltaDelayMS: deltaDelayMS,
                invertPolarity: invertPolarity,
                crossoverLossRMSDB: lossRMS,
                maxCancellationDB: worstCancelDB.isFinite ? worstCancelDB : 0,
                meanCrossoverGainDB: meanGain,
                gainImprovementDB: baselineMeanGainDB.map { meanGain - $0 } ?? 0,
                crossoverBandPhaseErrorRMSDegrees: phaseRMS,
                predictedSum: curve
            )
            return (score, candidate)
        }

        let currentEval = evaluate(delayMS: currentSubDelayMS, invertPolarity: currentSubInvertPolarity, includeCurve: true)
        let baselineGain = currentEval.candidate.meanCrossoverGainDB

        let searchLower = max(minimumDelayMS, currentSubDelayMS - searchSpanMS)
        let searchUpper = min(maximumDelayMS, currentSubDelayMS + searchSpanMS)
        let coarseStep = 0.20

        var localOptima: [(score: Double, delayMS: Double, invertPolarity: Bool)] = []
        for polarity in [false, true] {
            var grid: [(delay: Double, score: Double)] = []
            var d = searchLower
            while d <= searchUpper + 1e-9 {
                let clamped = min(searchUpper, d)
                let score = evaluate(delayMS: clamped, invertPolarity: polarity).score
                grid.append((clamped, score))
                d += coarseStep
            }
            guard !grid.isEmpty else { continue }

            // Collect all local minima (including boundaries) for this polarity.
            var minimaIndices: [Int] = []
            for idx in grid.indices {
                let leftBetter = idx > 0 && grid[idx - 1].score < grid[idx].score
                let rightBetter = idx + 1 < grid.count && grid[idx + 1].score < grid[idx].score
                if !leftBetter && !rightBetter {
                    minimaIndices.append(idx)
                }
            }
            if minimaIndices.isEmpty, let bestIdx = grid.indices.min(by: { grid[$0].score < grid[$1].score }) {
                minimaIndices = [bestIdx]
            }

            // Refine top 3 local minima for each polarity down to 0.01 ms resolution.
            let topSeeds = minimaIndices.sorted { grid[$0].score < grid[$1].score }.prefix(3)
            for seedIdx in topSeeds {
                let center = grid[seedIdx].delay
                let fineLow = max(minimumDelayMS, center - 0.35)
                let fineHigh = min(maximumDelayMS, center + 0.35)
                var bestDelay = center
                var bestScore = grid[seedIdx].score
                var fd = fineLow
                while fd <= fineHigh + 1e-9 {
                    let clamped = min(fineHigh, fd)
                    let score = evaluate(delayMS: clamped, invertPolarity: polarity).score
                    if score < bestScore {
                        bestScore = score
                        bestDelay = clamped
                    }
                    fd += 0.02
                }
                let roundedDelay = min(maximumDelayMS, max(minimumDelayMS, (bestDelay * 100.0).rounded() / 100.0))
                let exactScore = evaluate(delayMS: roundedDelay, invertPolarity: polarity).score
                localOptima.append((exactScore, roundedDelay, polarity))
            }
        }

        // Deduplicate optima within 0.25 ms of the same polarity and keep the top 4.
        var distinct: [(score: Double, delayMS: Double, invertPolarity: Bool)] = []
        for item in localOptima.sorted(by: { $0.score < $1.score }) {
            if !distinct.contains(where: { $0.invertPolarity == item.invertPolarity && abs($0.delayMS - item.delayMS) < 0.25 }) {
                distinct.append(item)
            }
            if distinct.count >= 4 { break }
        }

        let rankedCandidates: [Candidate] = distinct.enumerated().map { idx, item in
            evaluate(
                delayMS: item.delayMS,
                invertPolarity: item.invertPolarity,
                baselineMeanGainDB: baselineGain,
                includeCurve: idx == 0
            ).candidate
        }

        // Avoid recommending noise-level micro-adjustments if current setting is already optimal within 0.05 dB.
        let recommended: Candidate
        if let top = rankedCandidates.first,
           (currentEval.candidate.crossoverLossRMSDB - top.crossoverLossRMSDB) >= 0.05 {
            recommended = top
        } else {
            recommended = currentEval.candidate
        }

        let subSource: SubResponseSource = inputs.allSatisfy { $0.subSource == .measuredDirect }
            ? .measuredDirect : .derivedFromSumMinusMain
        let primaryCrossover = inputs.map(\.crossoverHz).reduce(0, +) / Double(inputs.count)
        let alreadyOptimal = recommended.delayMS == currentEval.candidate.delayMS
            && recommended.invertPolarity == currentEval.candidate.invertPolarity
        let summary: String
        if alreadyOptimal {
            summary = String(
                format: L(
                    "目前 SUB（%.2f ms · 極性%@）已接近交越最佳相位（相位損失 %.2f dB RMS，最大抵消 %.2f dB），無需調整。",
                    "Current SUB (%.2f ms · Polarity: %@) is already near optimal crossover phase (phase loss %.2f dB RMS, max cancellation %.2f dB); no adjustment needed."
                ),
                currentEval.candidate.delayMS,
                currentEval.candidate.invertPolarity ? L("反相", "Inverted") : L("正相", "Normal"),
                currentEval.candidate.crossoverLossRMSDB,
                currentEval.candidate.maxCancellationDB
            )
        } else {
            summary = String(
                format: L(
                    "建議 SUB：%.2f ms（%+.2f ms）· 極性%@；預估交越區平均增益 %+.2f dB、最大抵消 %.2f → %.2f dB（相位誤差 %.1f° → %.1f°）。",
                    "Recommended SUB: %.2f ms (%+.2f ms) · Polarity: %@; estimated crossover mean gain %+.2f dB, max cancellation %.2f → %.2f dB (phase error %.1f° → %.1f°)."
                ),
                recommended.delayMS,
                recommended.deltaDelayMS,
                recommended.invertPolarity ? L("反相", "Inverted") : L("正相", "Normal"),
                recommended.gainImprovementDB,
                currentEval.candidate.maxCancellationDB,
                recommended.maxCancellationDB,
                currentEval.candidate.crossoverBandPhaseErrorRMSDegrees,
                recommended.crossoverBandPhaseErrorRMSDegrees
            )
        }

        let exclusionNote = mainsHumExclusion.shortNote.map { L("；\($0)", "; \($0)") } ?? ""
        return Result(
            crossoverHz: primaryCrossover,
            channelIDs: inputs.map(\.channelID),
            channelNames: inputs.map(\.channelName),
            subSource: subSource,
            current: currentEval.candidate,
            recommended: recommended,
            candidates: rankedCandidates,
            summary: summary,
            advisoryNote: L(
                "此為離線複數相位推算（資料來源：\(subSource.label)\(exclusionNote)），未自動改寫輸出校正；套用後仍須重新量測 Bass After 確認實際聲學 PASS。",
                "Offline complex phase estimation (source: \(subSource.label)\(exclusionNote)). Live output correction was not modified; re-measure Bass After once applied to verify actual acoustic PASS."
            )
        )
    }

    private static func isValid(_ p: CalibrationFrequencyPoint) -> Bool {
        p.frequencyHz.isFinite && p.frequencyHz > 0 && p.magnitudeDB.isFinite && abs(p.magnitudeDB) <= 300 && p.phaseDegrees.isFinite
    }

    private static func toComplex(_ p: CalibrationFrequencyPoint) -> (Double, Double) {
        let mag = pow(10.0, p.magnitudeDB / 20.0)
        let rad = p.phaseDegrees * Double.pi / 180.0
        return (mag * cos(rad), mag * sin(rad))
    }

    private static func fromComplex(_ frequencyHz: Double, _ c: (Double, Double)) -> CalibrationFrequencyPoint {
        let mag = max(1e-15, hypot(c.0, c.1))
        return CalibrationFrequencyPoint(
            frequencyHz: frequencyHz,
            magnitudeDB: 20.0 * log10(mag),
            phaseDegrees: atan2(c.1, c.0) * 180.0 / Double.pi
        )
    }
}
