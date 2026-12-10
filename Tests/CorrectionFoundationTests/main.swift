import AudioMatrixCore
import Foundation

func require(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}

require(StaticDRCISOPolicy.archived, "Static DRC ISO must remain archived")
// Optional ownership must preserve decoding and fingerprints of historical
// configurations. Explicit new ownership is part of the checksum, not inferred.
let oldConfig = MinimumPhaseDRCConfiguration(sampleRate: 96_000, tapCount: 256,
    lowerCorrectionFrequencyHz: 100, upperCorrectionFrequencyHz: 10_000, maximumBoostDB: 0)
let oldJSON = try JSONEncoder().encode(oldConfig)
require(!String(decoding: oldJSON, as: UTF8.self).contains("tonalTargetOwnership"), "nil field changed legacy JSON")
var newConfig = try JSONDecoder().decode(MinimumPhaseDRCConfiguration.self, from: oldJSON)
require(newConfig.tonalTargetOwnership == nil, "legacy config relabelled room-only")
newConfig.tonalTargetOwnership = .roomCorrectionOnly
let response = (0..<32).map { index in
    CalibrationFrequencyPoint(frequencyHz: 100 * pow(100, Double(index) / 31), magnitudeDB: 0, phaseDegrees: 0)
}
let legacyResult = try MinimumPhaseDRCSolver.design(measuredResponse: response, configuration: oldConfig)
let newResult = try MinimumPhaseDRCSolver.design(measuredResponse: response, configuration: newConfig)
require(legacyResult.coefficients == newResult.coefficients, "ownership altered DSP coefficients")
require(legacyResult.configurationChecksum != newResult.configurationChecksum, "ownership not included in checksum")
require(legacyResult.sourceResponseChecksum == newResult.sourceResponseChecksum, "ownership polluted measurement checksum")
let newConfigRoundtrip = try JSONDecoder().decode(MinimumPhaseDRCConfiguration.self,
    from: JSONEncoder().encode(newConfig))
require(newConfigRoundtrip.tonalTargetOwnership == .roomCorrectionOnly, "ownership lost on save")

// Length support is end-to-end: DFT synthesis, Float32 asset and allocation.
require(FIRDesignTapLimits.selectableTapCounts.suffix(2) == [65_536, 131_072], "long taps missing")
let lowFrequencyResponse = (0..<96).map { index in
    let frequency = 20 * pow(1_000, Double(index) / 95)
    let deficit = -12 / (1 + pow(frequency / 90, 4))
    return CalibrationFrequencyPoint(frequencyHz: frequency, magnitudeDB: deficit, phaseDegrees: 0)
}
var longConfiguration = MinimumPhaseDRCConfiguration(sampleRate: 96_000, tapCount: 32_768,
    lowerCorrectionFrequencyHz: 20, upperCorrectionFrequencyHz: 1_200,
    maximumBoostDB: 12, maximumCutDB: 10, deepNullDepthDB: 18, targetCurve: .flat)
let shortLowResult = try MinimumPhaseDRCSolver.design(measuredResponse: lowFrequencyResponse,
    configuration: longConfiguration)
var longResults: [MinimumPhaseDRCResult] = []
for count in [65_536, 131_072] {
    longConfiguration.tapCount = count
    let result = try MinimumPhaseDRCSolver.design(measuredResponse: lowFrequencyResponse,
        configuration: longConfiguration)
    require(result.coefficients.count == count && result.coefficients.allSatisfy(\.isFinite),
        "long DFT failed or truncated coefficients")
    let decoded = try FIRCoefficientAssetCodec.decode(
        data: FIRCoefficientAssetCodec.encode(coefficients: result.coefficients, sampleRate: result.sampleRate),
        expectedSampleRate: result.sampleRate, expectedTapCount: count)
    require(decoded.coefficients == result.coefficients, "long coefficients lost in asset roundtrip")
    longResults.append(result)
}
require(longResults.last!.maximumPredictionErrorDB < shortLowResult.maximumPredictionErrorDB,
        "long taps did not improve deterministic low-frequency fixture")
require(MinimumPhaseFIRAdmission.predictionPassed(longResults.last!), "long low-frequency fixture rejected")
print(String(format: "Low-frequency fixture max error: 32768 %.3f / 65536 %.3f / 131072 %.3f dB",
    shortLowResult.maximumPredictionErrorDB, longResults[0].maximumPredictionErrorDB,
    longResults[1].maximumPredictionErrorDB))
longConfiguration.tapCount = FIRDesignTapLimits.maximumTapCount + 1
do {
    _ = try MinimumPhaseDRCSolver.design(measuredResponse: lowFrequencyResponse, configuration: longConfiguration)
    fatalError("design accepted taps beyond supported product capacity")
} catch { /* Expected solver rejection, before allocating FFT buffers. */ }
var invalidPrediction = newResult
invalidPrediction.maximumPredictionErrorDB = 1.070
require(!MinimumPhaseFIRAdmission.predictionPassed(invalidPrediction), "screenshot's 1.070 dB error accepted")
invalidPrediction.maximumPredictionErrorDB = .nan
require(!MinimumPhaseFIRAdmission.predictionPassed(invalidPrediction), "nonfinite prediction accepted")
invalidPrediction.maximumPredictionErrorDB = 0.5; invalidPrediction.rmsPredictionErrorDB = 0.6
require(!MinimumPhaseFIRAdmission.predictionPassed(invalidPrediction), "RMS larger than maximum accepted")
invalidPrediction.rmsPredictionErrorDB = -0.1
require(!MinimumPhaseFIRAdmission.predictionPassed(invalidPrediction), "negative prediction RMS accepted")

longConfiguration.tapCount = 32_768
let optimizationBudget = DRCHeadroomPlanner.evaluate(routerMasterAttenuationDB: -30,
    matrixAbsoluteGainSum: 1, reservedSafetyDB: 1, requestedMaximumBoostDB: 12)!
let lowOptimization = try DRCAutoFIROptimizer.design(measuredResponse: lowFrequencyResponse,
    baseConfiguration: longConfiguration, headroom: optimizationBudget)
require(MinimumPhaseFIRAdmission.predictionPassed(lowOptimization.result), "optimizer selected rejected prediction")
let eligibleScores = lowOptimization.candidateSummaries.filter {
    $0.predictionErrorDB <= MinimumPhaseFIRAdmission.maximumPredictionErrorDB + 1e-9
}.map(\.scoreDB)
require(lowOptimization.selectedScoreDB == eligibleScores.min(), "optimizer did not choose best admissible candidate")

let longSpeaker = PhysicalSpeaker(name: "long fixture",
    endpointBinding: .init(deviceUID: "long-device", channel: 0), role: .frontLeft)
var longFilter = FIRFilterProvenance(physicalSpeakerID: longSpeaker.id,
    endpointBinding: longSpeaker.endpointBinding!, sampleRate: 96_000,
    measurementSessionID: .init(), microphoneCalibrationAssetID: nil,
    solverVersion: "long-test", coefficientAssetID: UUID(), coefficientChecksum: "test", tapCount: 131_072)
func sizedPlan(_ filter: FIRFilterProvenance, limit: Int = FIRDesignTapLimits.maximumTapCount) -> FIRBankPlan {
    FIRBankPlanner.makePlan(speakers: [longSpeaker], filters: [filter],
        availableCoefficientAssetIDs: [filter.coefficientAssetID], sampleRate: 96_000,
        maximumTapCount: limit, rightSizeAllocation: true)
}
require(sizedPlan(longFilter).canLoad && sizedPlan(longFilter).maximumTapCount == 131_072,
        "long playback plan rejected/truncated")
require(!sizedPlan(longFilter, limit: 32_768).canLoad, "oversized filter silently replaced by delta")
longFilter.tapCount = 65_536
require(sizedPlan(longFilter).maximumTapCount == 65_536, "65536 allocation changed")
longFilter.tapCount = 4_096
require(sizedPlan(longFilter).maximumTapCount == 4_096, "short bank preallocated all 131072 taps")
let unsizedPlan = FIRBankPlanner.makePlan(speakers: [longSpeaker], filters: [longFilter],
    availableCoefficientAssetIDs: [longFilter.coefficientAssetID], sampleRate: 96_000)
require(unsizedPlan.maximumTapCount == 32_768, "legacy explicit allocation contract changed")
let deltaOnlyPlan = FIRBankPlanner.makePlan(speakers: [longSpeaker], filters: [], sampleRate: 96_000,
    maximumTapCount: FIRDesignTapLimits.maximumTapCount, rightSizeAllocation: true)
require(deltaOnlyPlan.maximumTapCount == 1 && deltaOnlyPlan.deltaLaneCount == 1,
        "delta-only bank allocated a long correction history")

var ledger = OutputGainLedger(output: 3, masterDB: -15, calibrationDB: -3, nightDB: 0,
    subSafetyDB: 0, dolbyDB: 10, dolbyMode: .fullAlignment, finalOutputTrimDB: -8,
    matrixAbsoluteGainSum: 1, loudnessPeakBudgetDB: 2)
let budget = ledger.designBudget(requestedMaximumBoostDB: 8)!
require(abs(budget.availableBoostDB - 5) < 1e-9, "Dolby or loudness budget missing/double paid")
ledger.firReferences = [.init(bankID: UUID(), filterID: nil, state: "rollback", preTrimDB: -12, dryReferenceDB: -10)]
require(ledger.designBudget(requestedMaximumBoostDB: 8) == budget, "old FIR pre-trim credited to replacement")
let ledgerRoundtrip = try JSONDecoder().decode(OutputGainLedger.self, from: JSONEncoder().encode(ledger))
require(ledgerRoundtrip == ledger, "saved design gain receipt changed")
ledger.dolbyMode = .lfePeakLimited
require(ledger.designBudget(requestedMaximumBoostDB: 8) == budget, "limiter invented linear headroom")
ledger.output = 0; ledger.dolbyDB = 0; ledger.finalOutputTrimDB = -18
require(abs(ledger.designBudget(requestedMaximumBoostDB: 12)!.availableBoostDB - 15) < 1e-9,
        "LFE constrained unrelated output")
ledger.masterDB = -48; ledger.calibrationDB = -48; ledger.finalOutputTrimDB = -48
ledger.loudnessPeakBudgetDB = 0
require(ledger.designBudget(requestedMaximumBoostDB: 12)!.availableBoostDB == 47,
        "clamped trim incorrectly credited 96 dB")
ledger.loudnessPeakBudgetDB = .nan
require(ledger.designBudget(requestedMaximumBoostDB: 8) == nil, "nonfinite ledger accepted")
ledger.loudnessPeakBudgetDB = 0; ledger.matrixAbsoluteGainSum = 0
require(ledger.designBudget(requestedMaximumBoostDB: 8) == nil, "unrouted budget accepted")

print("CorrectionFoundationTests: passed (gain ledger and long-FIR numerical verification)")
