import Foundation

/// A conservative classification of a low-magnitude region in one measured
/// response.  It is intentionally a design-time decision, never a realtime
/// limiter or a promise that a room null can be repaired.
public enum DRCNullClassificationKind: String, Codable, CaseIterable, Sendable {
    case normal
    case recoverable
    case deepNull
    case spatiallyUnstable

    public var title: String {
        switch self {
        case .normal: return L("正常／非 null", "Normal / No Null")
        case .recoverable: return L("淺 null · 可評估", "Shallow Null · Evaluable")
        case .deepNull: return L("深 null · 不補", "Deep Null · No Boost")
        case .spatiallyUnstable: return L("空間不穩定 · 少補", "Spatially Unstable · Limited Boost")
        }
    }

    public var suppressesBoost: Bool {
        self == .deepNull || self == .spatiallyUnstable
    }
}

public struct DRCNullClassificationConfiguration: Codable, Equatable, Sendable {
    public var minimumNullDepthDB: Double
    public var deepNullDepthDB: Double
    public var spatialVarianceLimitDB: Double
    public var localWindowOctaves: Double

    public init(
        minimumNullDepthDB: Double = 3,
        deepNullDepthDB: Double = 8,
        spatialVarianceLimitDB: Double = 3,
        localWindowOctaves: Double = 0.5
    ) {
        self.minimumNullDepthDB = minimumNullDepthDB
        self.deepNullDepthDB = deepNullDepthDB
        self.spatialVarianceLimitDB = spatialVarianceLimitDB
        self.localWindowOctaves = localWindowOctaves
    }

    public var isValid: Bool {
        minimumNullDepthDB.isFinite
            && deepNullDepthDB.isFinite
            && spatialVarianceLimitDB.isFinite
            && localWindowOctaves.isFinite
            && minimumNullDepthDB >= 0
            && deepNullDepthDB >= minimumNullDepthDB
            && deepNullDepthDB <= 30
            && spatialVarianceLimitDB >= 0
            && spatialVarianceLimitDB <= 30
            && localWindowOctaves > 0
            && localWindowOctaves <= 2
    }
}

public struct DRCNullClassificationPoint: Codable, Equatable, Identifiable, Sendable {
    public var frequencyHz: Double
    public var measuredDB: Double
    public var localMedianDB: Double
    public var depthDB: Double
    public var targetGapDB: Double
    public var spatialStandardDeviationDB: Double?
    public var classification: DRCNullClassificationKind

    public var id: Double { frequencyHz }
    public var suppressesBoost: Bool { classification.suppressesBoost }

    public init(
        frequencyHz: Double,
        measuredDB: Double,
        localMedianDB: Double,
        depthDB: Double,
        targetGapDB: Double,
        spatialStandardDeviationDB: Double?,
        classification: DRCNullClassificationKind
    ) {
        self.frequencyHz = frequencyHz
        self.measuredDB = measuredDB
        self.localMedianDB = localMedianDB
        self.depthDB = depthDB
        self.targetGapDB = targetGapDB
        self.spatialStandardDeviationDB = spatialStandardDeviationDB
        self.classification = classification
    }
}

public struct DRCNullClassificationReport: Codable, Equatable, Sendable {
    public var points: [DRCNullClassificationPoint]
    public var configuration: DRCNullClassificationConfiguration
    public var isValid: Bool

    public var normalPointCount: Int {
        points.filter { $0.classification == .normal }.count
    }
    public var recoverablePointCount: Int {
        points.filter { $0.classification == .recoverable }.count
    }
    public var deepNullPointCount: Int {
        points.filter { $0.classification == .deepNull }.count
    }
    public var spatiallyUnstablePointCount: Int {
        points.filter { $0.classification == .spatiallyUnstable }.count
    }
    public var suppressedBoostPointCount: Int {
        points.filter(\.suppressesBoost).count
    }
    public var maximumDepthDB: Double {
        points.map(\.depthDB).max() ?? 0
    }
    public var maximumRecoverableDepthDB: Double {
        points.filter { $0.classification == .recoverable }
            .map(\.depthDB).max() ?? 0
    }

    public init(
        points: [DRCNullClassificationPoint],
        configuration: DRCNullClassificationConfiguration,
        isValid: Bool = true
    ) {
        self.points = points
        self.configuration = configuration
        self.isValid = isValid
    }

    public static func invalid(
        configuration: DRCNullClassificationConfiguration = .init()
    ) -> Self {
        .init(points: [], configuration: configuration, isValid: false)
    }
}

public enum DRCNullClassifier {
    /// Classifies a response against its local magnitude neighbourhood.  When
    /// spatial standard deviations are supplied they must align with the
    /// input array; high spatial variance downgrades a shallow null to
    /// "少補", while a deep null is always suppressed.
    public static func classify(
        response: [CalibrationFrequencyPoint],
        targetCurve: DRCTargetCurve? = nil,
        spatialStandardDeviationsDB: [Double]? = nil,
        configuration: DRCNullClassificationConfiguration = .init()
    ) -> DRCNullClassificationReport {
        guard configuration.isValid,
              response.count >= 2,
              response.allSatisfy({
                  $0.frequencyHz.isFinite && $0.frequencyHz > 0
                      && $0.magnitudeDB.isFinite
              }),
              zip(response, response.dropFirst()).allSatisfy({
                  $0.frequencyHz < $1.frequencyHz
              }) else {
            return .invalid(configuration: configuration)
        }
        if let spatialStandardDeviationsDB,
           (spatialStandardDeviationsDB.count != response.count
            || !spatialStandardDeviationsDB.allSatisfy(\.isFinite)) {
            return .invalid(configuration: configuration)
        }

        let points = response.enumerated().map { index, point in
            let localValues = response.filter {
                abs(log2($0.frequencyHz / point.frequencyHz))
                    <= configuration.localWindowOctaves
            }.map(\.magnitudeDB).sorted()
            let localMedian = median(localValues)
            let depth = max(0, localMedian - point.magnitudeDB)
            let spatial = spatialStandardDeviationsDB?[index]
            let classification: DRCNullClassificationKind
            if depth >= configuration.deepNullDepthDB {
                classification = .deepNull
            } else if depth >= configuration.minimumNullDepthDB,
                      spatial.map({ $0 >= configuration.spatialVarianceLimitDB }) == true {
                classification = .spatiallyUnstable
            } else if depth >= configuration.minimumNullDepthDB {
                classification = .recoverable
            } else {
                classification = .normal
            }
            let targetGap = targetCurve.map {
                max(0, $0.gainDB(at: point.frequencyHz) - point.magnitudeDB)
            } ?? 0
            return DRCNullClassificationPoint(
                frequencyHz: point.frequencyHz,
                measuredDB: point.magnitudeDB,
                localMedianDB: localMedian,
                depthDB: depth,
                targetGapDB: targetGap,
                spatialStandardDeviationDB: spatial,
                classification: classification
            )
        }
        return .init(points: points, configuration: configuration)
    }

    private static func median(_ sorted: [Double]) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }
}

/// Headroom available to the *design* before a new FIR is admitted.  It
/// includes the current attenuation layers and the worst-case absolute Matrix
/// sum.  The FIR still receives its own measured coefficient pre-trim at
/// admission; this budget only decides how much correction is worth designing.
public struct DRCHeadroomBudget: Equatable, Sendable {
    public var routerMasterAttenuationDB: Double
    public var nightAttenuationDB: Double
    public var lowFrequencySafetyAttenuationDB: Double
    public var outputCalibrationAttenuationDB: Double
    public var matrixAbsoluteGainSum: Double
    public var matrixGainDB: Double
    public var totalAttenuationDB: Double
    public var reservedSafetyDB: Double
    public var requestedMaximumBoostDB: Double
    public var availableBoostDB: Double
    public var permittedMaximumBoostDB: Double
    public var finalOutputTrimDB: Double? = nil
    public var loudnessPeakBudgetDB: Double = 0
    public var dolbyFormatGainDB: Double = 0

    public var canDesign: Bool { availableBoostDB >= -0.001 }
    public var canSupportRequestedBoost: Bool {
        requestedMaximumBoostDB <= availableBoostDB + 0.001
    }

    public var summary: String {
        let base = String(
            format: L(
                "attenuation M %+0.1f／N %+0.1f／LF %+0.1f／cal %+0.1f dB · Matrix Σ|M| %.3f (%+0.2f dB) · reserve %.1f dB · 可用 boost %+0.2f dB",
                "Attenuation M %+0.1f / N %+0.1f / LF %+0.1f / Cal %+0.1f dB · Matrix Σ|M| %.3f (%+0.2f dB) · Reserve %.1f dB · Available boost %+0.2f dB"
            ),
            routerMasterAttenuationDB,
            nightAttenuationDB,
            lowFrequencySafetyAttenuationDB,
            outputCalibrationAttenuationDB,
            matrixAbsoluteGainSum,
            matrixGainDB,
            reservedSafetyDB,
            availableBoostDB
        )
        return base + String(
            format: L(
                " · Final %+.2f／Dolby %+.1f／Loudness budget +%.2f dB（設計參考，非播放許可）",
                " · Final %+.2f / Dolby %+.1f / Loudness budget +%.2f dB (design reference, not playback admission)"
            ),
            finalOutputTrimDB ?? totalAttenuationDB,
            dolbyFormatGainDB, loudnessPeakBudgetDB
        )
    }

    public init(
        routerMasterAttenuationDB: Double,
        nightAttenuationDB: Double,
        lowFrequencySafetyAttenuationDB: Double,
        outputCalibrationAttenuationDB: Double,
        matrixAbsoluteGainSum: Double,
        matrixGainDB: Double,
        totalAttenuationDB: Double,
        reservedSafetyDB: Double,
        requestedMaximumBoostDB: Double,
        availableBoostDB: Double,
        permittedMaximumBoostDB: Double
    ) {
        self.routerMasterAttenuationDB = routerMasterAttenuationDB
        self.nightAttenuationDB = nightAttenuationDB
        self.lowFrequencySafetyAttenuationDB = lowFrequencySafetyAttenuationDB
        self.outputCalibrationAttenuationDB = outputCalibrationAttenuationDB
        self.matrixAbsoluteGainSum = matrixAbsoluteGainSum
        self.matrixGainDB = matrixGainDB
        self.totalAttenuationDB = totalAttenuationDB
        self.reservedSafetyDB = reservedSafetyDB
        self.requestedMaximumBoostDB = requestedMaximumBoostDB
        self.availableBoostDB = availableBoostDB
        self.permittedMaximumBoostDB = permittedMaximumBoostDB
    }
}

public enum DRCHeadroomPlanner {
    public static func evaluate(
        routerMasterAttenuationDB: Double,
        nightAttenuationDB: Double = 0,
        lowFrequencySafetyAttenuationDB: Double = 0,
        outputCalibrationAttenuationDB: Double = 0,
        matrixAbsoluteGainSum: Double,
        reservedSafetyDB: Double = 1,
        requestedMaximumBoostDB: Double,
        finalOutputTrimDB: Double? = nil,
        loudnessPeakBudgetDB: Double = 0,
        dolbyFormatGainDB: Double = 0
    ) -> DRCHeadroomBudget? {
        let attenuations = [
            routerMasterAttenuationDB,
            nightAttenuationDB,
            lowFrequencySafetyAttenuationDB,
            outputCalibrationAttenuationDB
        ]
        guard attenuations.allSatisfy({ $0.isFinite && (-48...0).contains($0) }),
              matrixAbsoluteGainSum.isFinite,
              matrixAbsoluteGainSum > 0,
              reservedSafetyDB.isFinite,
              (0...6).contains(reservedSafetyDB),
              requestedMaximumBoostDB.isFinite,
              (0...12).contains(requestedMaximumBoostDB),
              loudnessPeakBudgetDB.isFinite, loudnessPeakBudgetDB >= 0,
              dolbyFormatGainDB.isFinite, (0...10).contains(dolbyFormatGainDB),
              finalOutputTrimDB.map({ $0.isFinite && (LowFrequencyLevelAlignment.minimumFinalGainDB...10).contains($0) }) ?? true else {
            return nil
        }
        let matrixGainDB = 20 * log10(matrixAbsoluteGainSum)
        let totalAttenuationDB = attenuations.reduce(0, +)
        let available = -(
            (finalOutputTrimDB ?? totalAttenuationDB + dolbyFormatGainDB)
                + matrixGainDB + loudnessPeakBudgetDB + reservedSafetyDB
        )
        guard matrixGainDB.isFinite, totalAttenuationDB.isFinite, available.isFinite else {
            return nil
        }
        var budget = DRCHeadroomBudget(
            routerMasterAttenuationDB: routerMasterAttenuationDB,
            nightAttenuationDB: nightAttenuationDB,
            lowFrequencySafetyAttenuationDB: lowFrequencySafetyAttenuationDB,
            outputCalibrationAttenuationDB: outputCalibrationAttenuationDB,
            matrixAbsoluteGainSum: matrixAbsoluteGainSum,
            matrixGainDB: matrixGainDB,
            totalAttenuationDB: totalAttenuationDB,
            reservedSafetyDB: reservedSafetyDB,
            requestedMaximumBoostDB: requestedMaximumBoostDB,
            availableBoostDB: available,
            permittedMaximumBoostDB: min(
                requestedMaximumBoostDB,
                max(0, min(12, available))
            )
        )
        budget.finalOutputTrimDB = finalOutputTrimDB
        budget.loudnessPeakBudgetDB = loudnessPeakBudgetDB
        budget.dolbyFormatGainDB = dolbyFormatGainDB
        return budget
    }
}

public struct DRCAutoFIRCandidateSummary: Equatable, Sendable {
    public var maximumBoostDB: Double
    public var regularizationScale: Double
    public var scoreDB: Double
    public var predictionErrorDB: Double
    public var suppressedNullCount: Int

    public init(
        maximumBoostDB: Double,
        regularizationScale: Double,
        scoreDB: Double,
        predictionErrorDB: Double,
        suppressedNullCount: Int
    ) {
        self.maximumBoostDB = maximumBoostDB
        self.regularizationScale = regularizationScale
        self.scoreDB = scoreDB
        self.predictionErrorDB = predictionErrorDB
        self.suppressedNullCount = suppressedNullCount
    }
}

public struct DRCAutoFIROptimizationResult: Equatable, Sendable {
    public var result: MinimumPhaseDRCResult
    public var configuration: MinimumPhaseDRCConfiguration
    public var headroom: DRCHeadroomBudget
    public var nullClassification: DRCNullClassificationReport
    public var selectedScoreDB: Double
    public var candidateSummaries: [DRCAutoFIRCandidateSummary]
    public var equalLoudnessApplied: Bool

    public init(
        result: MinimumPhaseDRCResult,
        configuration: MinimumPhaseDRCConfiguration,
        headroom: DRCHeadroomBudget,
        nullClassification: DRCNullClassificationReport,
        selectedScoreDB: Double,
        candidateSummaries: [DRCAutoFIRCandidateSummary],
        equalLoudnessApplied: Bool
    ) {
        self.result = result
        self.configuration = configuration
        self.headroom = headroom
        self.nullClassification = nullClassification
        self.selectedScoreDB = selectedScoreDB
        self.candidateSummaries = candidateSummaries
        self.equalLoudnessApplied = equalLoudnessApplied
    }
}

public enum DRCAutoFIROptimizationError: LocalizedError, Equatable {
    case insufficientHeadroom
    case invalidNullClassification
    case noValidCandidate

    public var errorDescription: String? {
        switch self {
        case .insufficientHeadroom:
            return L("目前 Matrix sum 加上全域衰減後沒有可用 headroom；請先降低 Matrix gain 或 Router Master 再設計 boost。", "No headroom is available after the current Matrix sum and global attenuation; lower Matrix gain or Router Master before designing boost.")
        case .invalidNullClassification:
            return L("無法建立有效的聲學 null 分類；請確認量測 response。", "Unable to build a valid acoustic null classification; verify the measured response.")
        case .noValidCandidate:
            return L("沒有候選通過 1 dB FIR 預測誤差門檻；請增加 taps、降低 boost 或調整頻帶／修正強度後重試。", "No candidate passed the 1 dB FIR prediction error threshold; increase taps, lower boost, or adjust the frequency band or correction strength and retry.")
        }
    }
}

public enum DRCAutoFIROptimizer {
    /// Searches a small bounded set of minimum-phase designs.  The search is
    /// Float64/offline only; realtime playback receives only the selected,
    /// admitted Float32 asset. Deep or spatially unstable nulls are downweighted
    /// in the objective and are never made eligible for boost.
    public static func design(
        measuredResponse: [CalibrationFrequencyPoint],
        baseConfiguration: MinimumPhaseDRCConfiguration,
        headroom: DRCHeadroomBudget,
        equalLoudness: EqualLoudnessCompensationConfiguration? = nil,
        spatialStandardDeviationsDB: [Double]? = nil
    ) throws -> DRCAutoFIROptimizationResult {
        guard headroom.canDesign else {
            throw DRCAutoFIROptimizationError.insufficientHeadroom
        }
        if let spatialStandardDeviationsDB {
            guard spatialStandardDeviationsDB.count == measuredResponse.count,
                  spatialStandardDeviationsDB.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
                throw DRCAutoFIROptimizationError.invalidNullClassification
            }
        }
        let targetCurve: DRCTargetCurve
        let equalLoudnessApplied = equalLoudness?.enabled == true
        if let equalLoudness, equalLoudness.enabled {
            targetCurve = EqualLoudnessPreviewModel.targetCurve(
                base: baseConfiguration.targetCurve,
                configuration: equalLoudness
            )
        } else {
            targetCurve = baseConfiguration.targetCurve
        }

        let cap = min(
            12,
            max(0, min(baseConfiguration.maximumBoostDB, headroom.permittedMaximumBoostDB))
        )
        let classification = DRCNullClassifier.classify(
            response: measuredResponse,
            targetCurve: targetCurve,
            spatialStandardDeviationsDB: spatialStandardDeviationsDB,
            configuration: .init(
                minimumNullDepthDB: 3,
                deepNullDepthDB: baseConfiguration.deepNullDepthDB,
                spatialVarianceLimitDB: 3,
                localWindowOctaves: 0.5
            )
        )
        guard classification.isValid else {
            throw DRCAutoFIROptimizationError.invalidNullClassification
        }

        let boostCandidates = uniqueValues([
            0,
            cap * 0.35,
            cap * 0.65,
            cap * 0.85,
            cap
        ])
        let regularizationScales: [Double] = baseConfiguration.regularization == nil
            ? [1]
            : [0.65, 1]
        var summaries: [DRCAutoFIRCandidateSummary] = []
        var best: (score: Double, result: MinimumPhaseDRCResult,
                   configuration: MinimumPhaseDRCConfiguration)?
        for boost in boostCandidates {
            for scale in regularizationScales {
                var configuration = baseConfiguration
                configuration.maximumBoostDB = boost
                configuration.targetCurve = targetCurve
                if equalLoudnessApplied { configuration.tonalTargetOwnership = .bakedStaticISO }
                configuration.regularization = scaledRegularization(
                    baseConfiguration.regularization,
                    by: scale
                )
                do {
                    let result = try MinimumPhaseDRCSolver.design(
                        measuredResponse: measuredResponse,
                        configuration: configuration,
                        spatialStandardDeviationsDB: spatialStandardDeviationsDB
                    )
                    let score = score(
                        result: result,
                        configuration: configuration,
                        classification: classification
                    )
                    guard score.isFinite else { continue }
                    summaries.append(.init(
                        maximumBoostDB: boost,
                        regularizationScale: scale,
                        scoreDB: score,
                        predictionErrorDB: result.maximumPredictionErrorDB,
                        suppressedNullCount: result.deepNullSuppressedPointCount
                    ))
                    // A finite objective is not permission to save a filter.
                    // Retain rejected candidates for diagnostics, never select them.
                    guard MinimumPhaseFIRAdmission.predictionPassed(result) else { continue }
                    if best == nil || score < best!.score {
                        best = (score, result, configuration)
                    }
                } catch {
                    continue
                }
            }
        }
        guard let best else { throw DRCAutoFIROptimizationError.noValidCandidate }
        return .init(
            result: best.result,
            configuration: best.configuration,
            headroom: headroom,
            nullClassification: best.result.nullClassification,
            selectedScoreDB: best.score,
            candidateSummaries: summaries,
            equalLoudnessApplied: equalLoudnessApplied
        )
    }

    private static func scaledRegularization(
        _ regularization: DRCMagnitudeRegularization?,
        by scale: Double
    ) -> DRCMagnitudeRegularization? {
        guard var regularization else { return nil }
        let multiplier = min(1, max(0, scale))
        regularization.lowFrequencyStrength *= multiplier
        regularization.highFrequencyStrength *= multiplier
        regularization.strengthPoints = regularization.strengthPoints?.map {
            .init(frequencyHz: $0.frequencyHz, strength: $0.strength * multiplier)
        }
        return regularization
    }

    private static func score(
        result: MinimumPhaseDRCResult,
        configuration: MinimumPhaseDRCConfiguration,
        classification: DRCNullClassificationReport
    ) -> Double {
        guard result.predictedResponse.count == result.targetResponse.count,
              result.predictedResponse.count == classification.points.count else {
            return .infinity
        }
        var weightedError = 0.0
        var totalWeight = 0.0
        for index in result.predictedResponse.indices {
            let frequency = result.predictedResponse[index].frequencyHz
            guard frequency >= configuration.lowerCorrectionFrequencyHz,
                  frequency <= configuration.upperCorrectionFrequencyHz else { continue }
            let kind = classification.points[index].classification
            let weight: Double = switch kind {
            case .normal: 1
            case .recoverable: 1
            case .spatiallyUnstable: 0.20
            case .deepNull: 0.05
            }
            let residual = result.predictedResponse[index].magnitudeDB
                - result.targetResponse[index].magnitudeDB
            weightedError += weight * residual * residual
            totalWeight += weight
        }
        guard totalWeight > 0 else { return .infinity }
        let rms = sqrt(weightedError / totalWeight)
        return rms
            + 0.05 * result.maximumPredictionErrorDB
            + 0.01 * result.maximumRealizedBoostDB
    }

    private static func uniqueValues(_ values: [Double]) -> [Double] {
        values.reduce(into: [Double]()) { result, value in
            guard value.isFinite,
                  !result.contains(where: { abs($0 - value) < 0.000_001 }) else { return }
            result.append(value)
        }
    }
}
