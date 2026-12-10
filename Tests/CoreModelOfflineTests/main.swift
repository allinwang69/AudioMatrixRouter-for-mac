import AudioMatrixCore
import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("CoreModelOfflineTests failed: \(message)\n", stderr)
        exit(1)
    }
}

let legacyJSON = #"""
{
  "schemaVersion": 2,
  "selectedInputDeviceUIDs": ["input-a"],
  "selectedOutputDeviceUIDs": ["output-a"],
  "systemAudioMode": "selectedApplications",
  "selectedApplicationBundleIDs": ["com.example.player", "com.example.player"],
  "redirectTappedAudio": true,
  "sampleRate": 48000,
  "bufferFrameSize": 256,
  "matrixInputCount": 2,
  "matrixOutputCount": 2,
  "matrixGains": [1, 0, 0, 1]
}
"""#.data(using: .utf8)!

let decoder = JSONDecoder()
let encoder = JSONEncoder()
let lfeMeasurementBand = CalibrationChannelRole.lfe.measurementSweepBand(sampleRate: 48_000)
let subMeasurementBand = CalibrationChannelRole.subwoofer.measurementSweepBand(sampleRate: 48_000)
let fullRangeMeasurementBand = CalibrationChannelRole.frontLeft.measurementSweepBand(sampleRate: 48_000)
require(lfeMeasurementBand == .init(startFrequencyHz: 20, endFrequencyHz: 120),
        "LFE measurement escaped its content band")
require(subMeasurementBand == .init(startFrequencyHz: 15, endFrequencyHz: 200),
        "physical subwoofer measurement band changed")
require(fullRangeMeasurementBand == .init(startFrequencyHz: 20, endFrequencyHz: 19_200),
        "full-range measurement did not respect the sample-rate safety margin")
require(CalibrationChannelRole.lfe.automaticMeasurementPath == .dedicatedLowFrequency
            && CalibrationChannelRole.subwoofer.automaticMeasurementPath
                == .dedicatedLowFrequency
            && CalibrationChannelRole.frontLeft.automaticMeasurementPath
                == .standardFullRange,
        "automatic measurement path did not separate LFE/SUB from full-range outputs")
require(LowFrequencyCalibrationPolicy.levelToneFrequencyHz == 63
            && LowFrequencyCalibrationPolicy.sweepDurationSeconds == 4
            && LowFrequencyCalibrationPolicy.sweepPreRollSeconds == 2
            && LowFrequencyCalibrationPolicy.sweepTailSeconds == 2
            && LowFrequencyCalibrationPolicy.pilotLevelDBFS == -24
            && LowFrequencyCalibrationPolicy.retryCount == 1,
        "dedicated low-frequency calibration safety policy changed")
require(LowFrequencyCalibrationPolicy.shouldRetry(
            failedAttemptIndex: 0,
            permanentFailure: false
        )
            && !LowFrequencyCalibrationPolicy.shouldRetry(
                failedAttemptIndex: 0,
                permanentFailure: true
            )
            && !LowFrequencyCalibrationPolicy.shouldRetry(
                failedAttemptIndex: 1,
                permanentFailure: false
            ),
        "dedicated low-frequency retry policy did not fail closed")
let loudnessConfiguration = LoudnessRuntimeConfiguration(
    enabled: true,
    backend: .fir,
    lfeMode: .independentLowFrequency,
    referencePhon: 80,
    targetPhon: 65,
    maximumBassBoostDB: 10,
    maximumTrebleBoostDB: 3,
    maximumLowFrequencyBoostDB: 6,
    availableHeadroomDB: 12,
    firTapCount: 129
)
let loudnessFilters = LoudnessFilterDesigner.design(
    configuration: loudnessConfiguration,
    outputRoles: [.frontLeft, .lfe, .subwoofer],
    sampleRate: 48_000
)
require(loudnessFilters.firCoefficientsByChannel.count == 3
            && loudnessFilters.firCoefficientsByChannel.allSatisfy { $0.count == 129 }
            && loudnessFilters.sosCoefficientsByChannel.count == 3
            && loudnessFilters.sosSectionCountsByChannel == [3, 1, 1],
        "ISO loudness FIR/SOS design did not produce the expected role-specific topology")
require(abs(LoudnessFilterDesigner.compensation(
    at: 1_000,
    role: .lfe,
    mode: .isoBandLimited,
    profile: loudnessFilters.responsePoints,
    maximumLowFrequencyBoostDB: 6,
    sampleRate: 48_000
)) < 1.0e-9,
        "LFE band-limited ISO mode leaked compensation outside its operating band")
let routedOnlyLoudnessFilters = LoudnessFilterDesigner.design(
    configuration: loudnessConfiguration,
    outputRoles: [.frontLeft, .lfe, .subwoofer],
    sampleRate: 48_000,
    enabledOutputChannels: [true, false, false]
)
require(
    routedOnlyLoudnessFilters.firCoefficientsByChannel[0].count == 129
        && routedOnlyLoudnessFilters.firCoefficientsByChannel[1] == [1]
        && routedOnlyLoudnessFilters.firCoefficientsByChannel[2] == [1]
        && routedOnlyLoudnessFilters.sosSectionCountsByChannel == [3, 1, 1]
        && routedOnlyLoudnessFilters.sosCoefficientsByChannel[1] == [1, 0, 0, 0, 0]
        && routedOnlyLoudnessFilters.sosCoefficientsByChannel[2] == [1, 0, 0, 0, 0],
    "routed-only loudness design did not keep disabled lanes as identity filters"
)
let loudnessBenchmark = LoudnessDSPBenchmark.run(
    configuration: loudnessConfiguration,
    outputRoles: [.frontLeft],
    sampleRate: 48_000,
    bufferFrames: 64,
    measuredCallbacks: 100
)
require(loudnessBenchmark?.resultByBackend.count == 2
            && loudnessBenchmark?.resultByBackend.allSatisfy {
                $0.p99Microseconds.isFinite && $0.nonFiniteSampleCount == 0
            } == true,
        "Accelerate loudness FIR/SOS benchmark did not complete with finite output")
let bassManagementConfiguration = BassManagementConfiguration(
    enabled: true,
    crossoverFrequencyHz: 80,
    mainHighPassOrder: .linkwitzRiley4,
    subLowPassOrder: .linkwitzRiley4,
    redirectMainBassToSubwoofer: true,
    routeLFEToPhysicalSubwoofer: true
)
let dolbyReserveAtNight = DolbyLFEGainPolicy.commonReserveDB(lfeBaseTrimDB: [-15])!
require(DolbyLFEGainPolicy.masterUpperLimitDB(staticLFETrimDB: [0]) == -10
    && DolbyLFEGainPolicy.masterUpperLimitDB(staticLFETrimDB: [-7]) == -3
    && DolbyLFEGainPolicy.masterUpperLimitDB(staticLFETrimDB: [-15]) == 0,
    "strict Dolby Master ceiling must use genuine LFE attenuation, not a common reserve")
require(DolbyLFEGainPolicy.playbackLinearGains(decibels: [-3, 7], lfeModes: [0, 2]) != nil
    && DolbyLFEGainPolicy.playbackLinearGains(decibels: [-3, 7], lfeModes: [0, 1]) == nil
    && DolbyLFEGainPolicy.playbackLinearGains(decibels: [1, 0], lfeModes: [0, 2]) == nil
    && DolbyLFEGainPolicy.playbackLinearGains(decibels: [0], lfeModes: [3]) == nil,
    "positive gain may only reach an explicit limited LFE lane")
let separatedLoudness = LoudnessFilterDesigner.design(
    configuration: loudnessConfiguration,
    outputRoles: [.frontLeft, .lfe, .frontRight], sampleRate: 96_000,
    enabledOutputChannels: [true, true, false], availableHeadroomDBByOutput: [12, 0, 0]
)
require(separatedLoudness.firCoefficientsByChannel[0] != separatedLoudness.firCoefficientsByChannel[1]
    && separatedLoudness.firCoefficientsByChannel[2] == [1],
    "per-lane headroom must not let an LFE/idle output suppress routed main loudness")
let peakBoundFixture = LoudnessDesignedFilterSet(
    sampleRate: 96_000, firTapCount: 3, maximumSOSSectionCount: 1,
    firCoefficientsByChannel: [[1, -1, 1]],
    sosCoefficientsByChannel: [[2, 0, 0, -0.5, 0]],
    sosSectionCountsByChannel: [1], responsePoints: []
)
require(abs(peakBoundFixture.samplePeakBoundDB(output: 0, backend: .fir) - (20 * log10(3) + 0.05)) < 1e-9
    && abs(peakBoundFixture.samplePeakBoundDB(output: 0, backend: .sosBiquad) - (20 * log10(4) + 0.05)) < 1e-9,
    "actual FIR/SOS impulse norm must include sample-peak headroom and not just DC gain")
let lowLevelPair = LowFrequencyLevelPair(referenceChannelID: "Rtr", lowChannelID: "LFE",
    nominalSignalDBFS: -30, baseAttenuationDB: -54)
let lowLevelMatch = LowFrequencyLevelAlignment.estimate(pair: lowLevelPair,
    referenceMicDBFS: -65.92, lowMicDBFS: -68.15, referenceTrimDB: 0)
require(lowLevelMatch.canApply && abs(lowLevelMatch.fineAdjustmentDB - 2.23) < 1e-8
    && abs(lowLevelMatch.attenuationDB - (-51.77)) < 1e-8,
    "direct LF level pair must permit a positive fine adjustment while retaining net attenuation")
let tooLoudToMatch = LowFrequencyLevelAlignment.estimate(pair: lowLevelPair,
    referenceMicDBFS: -65.92, lowMicDBFS: -55, referenceTrimDB: 0)
require(!tooLoudToMatch.canApply, "a large LF mismatch must require a new baseline and capture")
let baseTooSmall = LowFrequencyLevelPair(referenceChannelID: "Rtr", lowChannelID: "LFE",
    nominalSignalDBFS: -30, baseAttenuationDB: -1)
require(!LowFrequencyLevelAlignment.estimate(pair: baseTooSmall, referenceMicDBFS: -60,
    lowMicDBFS: -62, referenceTrimDB: 0).canApply,
    "relative level alignment must never introduce net positive digital gain")
let alignedFinalTrim = LowFrequencyLevelAlignment.applying(lowLevelMatch.attenuationDB, toLegacyTrimDB: -31)
require(abs(alignedFinalTrim - (-82.77)) < 1e-8
    && DolbyLFEGainPolicy.playbackLinearGains(decibels: [-31, alignedFinalTrim + 10], lfeModes: [0, 1]) != nil
    && DolbyLFEGainPolicy.playbackLinearGains(decibels: [-115], lfeModes: [0]) == nil,
    "LF alignment was capped by legacy master/trim range, or bypassed the new snapshot bounds")
let alignedLedger = OutputGainLedger(output: 3, masterDB: -31, calibrationDB: 0, nightDB: 0,
    subSafetyDB: 0, dolbyDB: 10, dolbyMode: .fullAlignment,
    finalOutputTrimDB: alignedFinalTrim + 10, matrixAbsoluteGainSum: 1,
    loudnessPeakBudgetDB: 2, lowFrequencyAlignmentDB: lowLevelMatch.attenuationDB)
let alignedBudget = alignedLedger.designBudget(requestedMaximumBoostDB: 12)
require(abs((alignedBudget?.availableBoostDB ?? 0) - 69.77) < 1e-8
    && alignedBudget?.permittedMaximumBoostDB == 12,
    "FIR final-output budget must include LF alignment and count Dolby gain and Loudness once")

let rtaRate = 48_000.0
let pink = try LFEInBandCalibration.pinkNoise(sampleRate: rtaRate, rmsDBFS: -35)
let pinkRMS = sqrt(pink.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(pink.count))
require(abs(20 * log10(pinkRMS) - (-35)) < 1e-4 && pink.allSatisfy { abs($0) <= 0.25 },
        "LFE pink-noise stimulus RMS/peak changed")
let rtaMic = try MicrophoneCalibrationCurve(contents: "10 3\n100 3\n1000 3")
let flatRTAMic = try MicrophoneCalibrationCurve(contents: "10 0\n100 0\n1000 0")
let rtaPreRoll = Array(repeating: Float.zero, count: Int(LFEInBandCalibration.noiseSeconds * rtaRate))
let rtaTail = Array(repeating: Float.zero, count: Int(LFEInBandCalibration.tailSeconds * rtaRate))
let centerCapture = rtaPreRoll + pink.map { $0 * 0.1 } + rtaTail
let lowCapture = rtaPreRoll + pink.map { $0 * 0.1 * Float(pow(10, -2.0 / 20)) } + rtaTail
let centerBands = try LFEInBandCalibration.analyze(capture: centerCapture, sampleRate: rtaRate, microphone: rtaMic)
let lowBands = try LFEInBandCalibration.analyze(capture: lowCapture, sampleRate: rtaRate, microphone: rtaMic)
let uncalibratedBands = try LFEInBandCalibration.analyze(capture: centerCapture, sampleRate: rtaRate,
                                                        microphone: flatRTAMic)
require(zip(centerBands, uncalibratedBands).allSatisfy { abs($0.micDBFS - $1.micDBFS + 3) < 1e-5 },
        "in-band RTA did not apply the microphone curve to band energy")
let lfeRTA = try LFEInBandCalibration.report(reference: [centerBands, centerBands], low: [lowBands, lowBands],
    referenceChannelID: "C", lowChannelID: "LFE", probeRMSDBFS: -35, referenceTrimDB: 0,
    trialTrimDB: -34, installedFIR: false, wetFIR: false)
require(lfeRTA.canApply && lfeRTA.usableBands.count == 7
    && abs((lfeRTA.recommendedTrimDB ?? 0) + 32) < 1e-4,
    "band alignment must account for the trial attenuation exactly once")
require(lfeRTA.usableBands.allSatisfy {
    abs((lfeRTA.projectedDeltaDB(for: $0, formatGainDB: DolbyLFEGainPolicy.alignmentDB) ?? 0) - 10) < 1e-4
}, "Dolby format gain belongs to projected playback and must not be baked into the alignment")
let weak = LFEInBandCalibration.Reading(micDBFS: -90, snrDB: 5)
let unreliable = Array(centerBands.prefix(2)) + Array(repeating: weak, count: 5)
let rejectedRTA = try LFEInBandCalibration.report(reference: [unreliable, unreliable], low: [lowBands, lowBands],
    referenceChannelID: "C", lowChannelID: "LFE", probeRMSDBFS: -35, referenceTrimDB: 0,
    trialTrimDB: -34, installedFIR: false, wetFIR: false)
require(rejectedRTA.usableBands.count == 2 && !rejectedRTA.canApply,
        "low SNR in the center channel must block a whole-band alignment from two points")

// A measurement-only center boost improves SNR while preserving playback matching.
let centerDrive = try LFEInBandCalibration.referenceExcitation(pink, trimDB: -18, boostDB: 0)
let raisedCenterDrive = try LFEInBandCalibration.referenceExcitation(pink, trimDB: -18, boostDB: 6)
require(zip(centerDrive, raisedCenterDrive).allSatisfy {
    abs(Double($1) - Double($0) * pow(10, 6.0 / 20)) < 1e-7 && abs($1) <= 0.25
}, "center probe boost must use one explicit gain and retain the digital peak bound")
for invalidBoost in [Double.nan, .infinity, -1, 18.1] {
    do {
        _ = try LFEInBandCalibration.referenceExcitation(pink, trimDB: -18, boostDB: invalidBoost)
        fatalError("center probe accepted an invalid boost")
    } catch is LFEInBandCalibration.Failure {}
}
require(LFEInBandCalibration.maximumReferenceBoostDB(trimDB: -6) == 6
    && LFEInBandCalibration.maximumReferenceBoostDB(trimDB: 0) == 0,
    "center probe must not exceed unity even when the user requests additional test gain")
let raisedBands = centerBands.map { LFEInBandCalibration.Reading(micDBFS: $0.micDBFS + 6, snrDB: $0.snrDB + 6) }
let boostedRTA = try LFEInBandCalibration.report(reference: [raisedBands, raisedBands], low: [lowBands, lowBands],
    referenceChannelID: "C", lowChannelID: "LFE", probeRMSDBFS: -35, referenceTrimDB: -18,
    trialTrimDB: -34, installedFIR: true, wetFIR: true, referenceProbeBoostDB: 6)
require(boostedRTA.canApply && boostedRTA.hasSeparateQuality
    && abs((boostedRTA.recommendedTrimDB ?? 0) - (lfeRTA.recommendedTrimDB ?? 0)) < 1e-5,
    "measurement-only center gain must be removed from the playback matching result")

func adaptiveRTA(centerSNR: [Double], lowSNR: [Double], lowDelta: Double = 2,
                 centerBoost: Double = 0, trial: Double = -34) throws -> LFEInBandCalibration.Report {
    let center = centerSNR.map { LFEInBandCalibration.Reading(micDBFS: -65 + centerBoost, snrDB: $0) }
    let sub = lowSNR.map { LFEInBandCalibration.Reading(micDBFS: -65 + lowDelta, snrDB: $0) }
    return try LFEInBandCalibration.report(reference: [center, center], low: [sub, sub],
        referenceChannelID: "C", lowChannelID: "LFE", probeRMSDBFS: -25, referenceTrimDB: -18,
        trialTrimDB: trial, installedFIR: true, wetFIR: true, referenceProbeBoostDB: centerBoost)
}
let lastCenterSNR = [0.0, 0, 0, 0, 13.58, 14.15, 18.99]
let lastLowSNR = [0.0, 0, 0, 0, 36.87, 34.10, 29.47]
let quietCenterRTA = try adaptiveRTA(centerSNR: lastCenterSNR, lowSNR: lastLowSNR)
let raiseOnlyCenter = LFEInBandCalibration.automaticAdjustment(report: quietCenterRTA, subCeilingDB: -34)
require(quietCenterRTA.referenceUsableBandCount == 1 && quietCenterRTA.lowUsableBandCount == 3
    && raiseOnlyCenter?.referenceBoostDB == 3 && raiseOnlyCenter?.trialTrimDB == -34,
    "separate quality must guide automatic adaptation to the weak center without raising SUB")
var recoveredRTA = try adaptiveRTA(centerSNR: lastCenterSNR.map { $0 + 3 }, lowSNR: lastLowSNR,
    centerBoost: 3)
recoveredRTA.subLevelCeilingDB = -34
require(recoveredRTA.canApply && recoveredRTA.usableBands.count == 3
    && recoveredRTA.recommendedTrimDB == -36
    && LFEInBandCalibration.automaticAdjustment(report: recoveredRTA, subCeilingDB: -34) == nil,
    "three actual good common bands must stop adaptation with the center gain normalized")
let quietLowRTA = try adaptiveRTA(centerSNR: Array(repeating: 30, count: 7),
    lowSNR: Array(repeating: 5, count: 7))
require(LFEInBandCalibration.automaticAdjustment(report: quietLowRTA, subCeilingDB: -34) == nil,
    "a weak SUB at the initial ceiling must stop instead of increasing its level")
let bothQuietRTA = try adaptiveRTA(centerSNR: Array(repeating: 5, count: 7),
    lowSNR: Array(repeating: 5, count: 7))
require(LFEInBandCalibration.automaticAdjustment(report: bothQuietRTA, subCeilingDB: -34) == nil,
    "a weak SUB already at its ceiling must not trigger pointless center gain increases")
let lowBelowCeilingRTA = try adaptiveRTA(centerSNR: Array(repeating: 30, count: 7),
    lowSNR: Array(repeating: 5, count: 7), trial: -36)
require(LFEInBandCalibration.automaticAdjustment(report: lowBelowCeilingRTA, subCeilingDB: -34)?.trialTrimDB == -34,
    "a later weak SUB measurement may recover level only as far as the initial ceiling")
let loudLowRTA = try adaptiveRTA(centerSNR: Array(repeating: 30, count: 7),
    lowSNR: Array(repeating: 30, count: 7), lowDelta: 12)
require(LFEInBandCalibration.automaticAdjustment(report: loudLowRTA, subCeilingDB: -34)?.trialTrimDB == -40,
    "large LFE mismatch must reduce the test drive by at most 6 dB per round")
var aboveCeilingRTA = lfeRTA
aboveCeilingRTA.subLevelCeilingDB = -34
require(!aboveCeilingRTA.canApply
    && LFEInBandCalibration.automaticAdjustment(report: aboveCeilingRTA, subCeilingDB: -34) == nil,
    "automatic mode must bound the final applied recommendation as well as the measurement")
var wrongBoostRTA = quietCenterRTA
wrongBoostRTA.referenceProbeBoostDB = .nan
require(LFEInBandCalibration.automaticAdjustment(report: wrongBoostRTA, subCeilingDB: -34) == nil,
    "automatic adaptation must reject non-finite restored controls")
for trimStep in 0...48 {
    let baseline = -Double(trimStep)
    var boundedRTA = loudLowRTA
    boundedRTA.subLevelCeilingDB = baseline
    if let next = LFEInBandCalibration.automaticAdjustment(report: boundedRTA, subCeilingDB: baseline) {
        require(next.trialTrimDB <= baseline && next.referenceBoostDB <= 18
            && LFEInBandCalibration.trialTrimRange.contains(next.trialTrimDB),
            "an adaptive step escaped the initial SUB ceiling")
    }
}
let reportEncoder = JSONEncoder()
let reportDecoder = JSONDecoder()
let boostedRoundTrip = try reportDecoder.decode(LFEInBandCalibration.Report.self,
    from: reportEncoder.encode(boostedRTA))
require(boostedRoundTrip == boostedRTA, "center boost and separate quality must survive report persistence")
var legacyRTAJSON = try JSONSerialization.jsonObject(with: reportEncoder.encode(lfeRTA)) as! [String: Any]
for key in ["referenceProbeBoostDB", "subLevelCeilingDB", "adaptationNotes"] { legacyRTAJSON.removeValue(forKey: key) }
legacyRTAJSON["bands"] = (legacyRTAJSON["bands"] as! [[String: Any]]).map { band in
    var legacyBand = band
    for key in ["referenceMinimumSNRDB", "lowMinimumSNRDB", "referenceRepeatSpreadDB", "lowRepeatSpreadDB"] {
        legacyBand.removeValue(forKey: key)
    }
    return legacyBand
}
let legacyRTA = try reportDecoder.decode(LFEInBandCalibration.Report.self,
    from: JSONSerialization.data(withJSONObject: legacyRTAJSON))
require(legacyRTA.canApply && !legacyRTA.hasSeparateQuality && legacyRTA.effectiveReferenceProbeBoostDB == 0,
    "legacy in-band reports must retain their matching and apply qualification without new fields")
var badCenterCapture = centerCapture

// Fixed-band fitting must not change its reference when gain changes SNR.
var fixedRTA = recoveredRTA
fixedRTA.alignmentBandCenters = [50, 63, 80]
require(fixedRTA.alignmentQualityPassed && fixedRTA.canApply
    && fixedRTA.calculationBands.map(\.frequencyHz) == [50, 63, 80],
    "new matching must use all declared bands")
var gainedExtraBands = fixedRTA
for index in 0..<4 {
    gainedExtraBands.bands[index] = .init(frequencyHz: LFEInBandCalibration.bandCenters[index],
        referenceMicDBFS: -80, lowMicDBFS: -30, minimumSNRDB: 30, repeatSpreadDB: 0,
        referenceMinimumSNRDB: 30, lowMinimumSNRDB: 30, referenceRepeatSpreadDB: 0, lowRepeatSpreadDB: 0)
}
require(gainedExtraBands.usableBands.count == 7
    && gainedExtraBands.recommendedTrimDB == fixedRTA.recommendedTrimDB,
    "new low-frequency quality must not silently move the selected level reference")
var lostSelectedBand = gainedExtraBands
lostSelectedBand.bands[6] = .init(frequencyHz: 80, referenceMicDBFS: -65, lowMicDBFS: -63,
    minimumSNRDB: 14.9, repeatSpreadDB: 0, referenceMinimumSNRDB: 30,
    lowMinimumSNRDB: 14.9, referenceRepeatSpreadDB: 0, lowRepeatSpreadDB: 0)
require(!lostSelectedBand.alignmentQualityPassed && lostSelectedBand.fineAdjustmentDB == nil
    && !lostSelectedBand.canApply && lostSelectedBand.usableBands.count == 6,
    "losing 80 Hz must block fitting instead of substituting unrelated good bands")
var invalidFixedRTA = fixedRTA
invalidFixedRTA.alignmentBandCenters = [50, 50, 80]
require(!invalidFixedRTA.canApply && !invalidFixedRTA.alignmentSelectionIsValid,
    "duplicate comparison bands must not pass")
invalidFixedRTA.alignmentBandCenters = [50, 63]
require(!invalidFixedRTA.canApply, "two comparison bands are insufficient")

var shapedRTA = try adaptiveRTA(centerSNR: Array(repeating: 30, count: 7),
    lowSNR: Array(repeating: 30, count: 7), trial: -27.37)
shapedRTA.alignmentBandCenters = [50, 63, 80]
for (index, delta) in zip(4...6, [18.0, 13.6, 5.1]) {
    shapedRTA.bands[index] = .init(frequencyHz: LFEInBandCalibration.bandCenters[index],
        referenceMicDBFS: -65, lowMicDBFS: -65 + delta, minimumSNRDB: 30, repeatSpreadDB: 0.2,
        referenceMinimumSNRDB: 30, lowMinimumSNRDB: 30,
        referenceRepeatSpreadDB: 0.2, lowRepeatSpreadDB: 0.2)
}
require(shapedRTA.alignmentQualityPassed && shapedRTA.shapeWithinTolerance == false
    && abs((shapedRTA.maximumShapeResidualDB ?? 0) - 8.5) < 1e-6
    && LFEInBandCalibration.automaticAdjustment(report: shapedRTA, subCeilingDB: -27.37) == nil,
    "the observed response shape must stop automatic attenuation rather than chasing frequency-dependent error")
var shapeOnlyManual = shapedRTA
for i in 4...6 {
    let band = shapeOnlyManual.bands[i]
    shapeOnlyManual.bands[i] = .init(frequencyHz: band.frequencyHz,
        referenceMicDBFS: band.referenceMicDBFS, lowMicDBFS: band.lowMicDBFS - 13.6,
        minimumSNRDB: 30, repeatSpreadDB: 0.2, referenceMinimumSNRDB: 30,
        lowMinimumSNRDB: 30, referenceRepeatSpreadDB: 0.2, lowRepeatSpreadDB: 0.2)
}
require(shapeOnlyManual.canApply && shapeOnlyManual.shapeWithinTolerance == false,
    "manual level application and frequency-shape acceptance must remain separate")
var savedBaseline = shapedRTA
savedBaseline.applicationReferenceTrimDB = shapedRTA.recommendedTrimDB! - 0.74
savedBaseline.subLevelCeilingDB = shapedRTA.trialTrimDB
require(savedBaseline.canApply && !shapedRTA.canApply
    && savedBaseline.sameCapturedData(as: {
        var original = savedBaseline; original.applicationReferenceTrimDB = nil; return original
    }()), "higher SNR probe must compare small playback change against saved neutral baseline")
savedBaseline.applicationReferenceTrimDB = shapedRTA.recommendedTrimDB! - 6.01
require(!savedBaseline.canApply, "saved-baseline change must remain bounded")
savedBaseline.applicationReferenceTrimDB = .nan
require(!savedBaseline.canApply, "nonfinite saved baseline must fail")
var limitedSNR = loudLowRTA
limitedSNR.alignmentBandCenters = [50, 63, 80]
for i in 4...6 {
    let band = limitedSNR.bands[i]
    limitedSNR.bands[i] = .init(frequencyHz: band.frequencyHz, referenceMicDBFS: band.referenceMicDBFS,
        lowMicDBFS: band.lowMicDBFS, minimumSNRDB: 18, repeatSpreadDB: 0,
        referenceMinimumSNRDB: 30, lowMinimumSNRDB: 18, referenceRepeatSpreadDB: 0, lowRepeatSpreadDB: 0)
}
require(LFEInBandCalibration.automaticAdjustment(report: limitedSNR, subCeilingDB: -34) == nil,
    "a planned reduction must preserve every comparison band's SNR")
var flatFixedLoud = loudLowRTA
flatFixedLoud.alignmentBandCenters = [50, 63, 80]
require(LFEInBandCalibration.automaticAdjustment(report: flatFixedLoud, subCeilingDB: -34)?.trialTrimDB == -40,
    "bounded adaptation must remain available for an actual common level offset")
let fixedRoundTrip = try reportDecoder.decode(LFEInBandCalibration.Report.self,
    from: reportEncoder.encode(shapedRTA))
require(fixedRoundTrip == shapedRTA && fixedRoundTrip.alignmentBandCenters == [50, 63, 80],
    "fixed frequency identity must survive persistence")
var quietFixedAtCeiling = quietLowRTA
quietFixedAtCeiling.alignmentBandCenters = [50, 63, 80]
require(LFEInBandCalibration.automaticAdjustment(report: quietFixedAtCeiling, subCeilingDB: -34) == nil,
    "fixed-band SNR recovery must stop at the original SUB ceiling")
var quietFixedBelowCeiling = lowBelowCeilingRTA
quietFixedBelowCeiling.alignmentBandCenters = [50, 63, 80]
require(LFEInBandCalibration.automaticAdjustment(report: quietFixedBelowCeiling, subCeilingDB: -34)?.trialTrimDB == -34,
    "fixed-band SNR recovery must respect the SUB ceiling")
var centerFixed = quietCenterRTA
centerFixed.alignmentBandCenters = [50, 63, 80]
require(LFEInBandCalibration.automaticAdjustment(report: centerFixed, subCeilingDB: -34)?.referenceBoostDB == 3,
    "fixed-band weak center must retain bounded temporary gain adaptation")

badCenterCapture[rtaPreRoll.count + 10_000] = 1
do {
    _ = try LFEInBandCalibration.analyze(capture: badCenterCapture, sampleRate: rtaRate, microphone: rtaMic)
    fatalError("in-band RTA accepted a clipped capture")
} catch is LFEInBandCalibration.Failure {}

for step in 0...480 {
    let trim = -Double(step) / 10
    let upper = DolbyLFEGainPolicy.masterUpperLimitDB(staticLFETrimDB: [trim])
    let net = max(-48, trim + upper) + 10
    require(DolbyLFEGainPolicy.playbackLinearGains(decibels: [net], lfeModes: [1]) != nil,
        "Master ceiling arithmetic produced an invalid full-alignment gain")
}
for backend in LoudnessRuntimeBackend.allCases {
    for output in 0..<separatedLoudness.firCoefficientsByChannel.count {
        let budget = separatedLoudness.samplePeakBoundDB(output: output, backend: backend)
        require(budget.isFinite && (0...38).contains(budget),
            "ordinary bounded loudness curve produced an unusable sample-peak budget")
    }
}
let protectedGain = Float(pow(10, 7.0 / 20))
require(LoudnessPeakBudgetPolicy.reservation(active: [1, 2], dormant: [8, 1], proposed: [2, 3]) == [8, 3]
    && LoudnessPeakBudgetPolicy.reservation(active: [2, 3], dormant: [8, 1], proposed: [3, 3]) == [8, 3]
    && LoudnessPeakBudgetPolicy.reservation(active: [3, 3], dormant: [3, 3], proposed: [2, 1]) == [3, 3],
    "active/dormant/new bank peak reservations must not release an audible path or add duplicate margins")
let protectedDiagnostic = OutputLevelTrimRuntimeDiagnostics(
    currentLinearGain: protectedGain, targetLinearGain: protectedGain,
    snapshotGeneration: 1, lfeProtectionMode: 2
)
require(OutputTrimContractAuditor.audit(expectedDecibels: [7],
    runtimeDiagnostics: [protectedDiagnostic], permittedLFELimitedOutputs: [0]).state == .passed
    && OutputTrimContractAuditor.audit(expectedDecibels: [7],
        runtimeDiagnostics: [protectedDiagnostic]).state == .failed,
    "trim contract must require explicit scoped LFE authorization for positive gain")
var unprotectedDiagnostic = protectedDiagnostic
unprotectedDiagnostic.lfeProtectionMode = 0
require(OutputTrimContractAuditor.audit(expectedDecibels: [7],
    runtimeDiagnostics: [unprotectedDiagnostic], permittedLFELimitedOutputs: [0]).state == .failed,
    "a positive LFE target without active peak protection must fail the contract")
let dolbyReserveAtUnity = DolbyLFEGainPolicy.commonReserveDB(lfeBaseTrimDB: [0])!
require(
    DolbyLFEGainPolicy.eligibleSourceInputs(
        gains: [1, 0, 0, 1], inputCount: 2, outputRoles: [.frontLeft, .lfe]
    ) == [1]
        && DolbyLFEGainPolicy.eligibleSourceInputs(
            gains: [1, 0, 0, 0, 1, 1], inputCount: 3,
            outputRoles: [.frontLeft, .lfe]
        ) == [1, 2]
        && DolbyLFEGainPolicy.eligibleSourceInputs(
            gains: [1, 0, 1, 1], inputCount: 2, outputRoles: [.frontLeft, .lfe]
        ) == nil
        && DolbyLFEGainPolicy.eligibleSourceInputs(
            gains: [1, 0, 0, 1], inputCount: 2, outputRoles: [.frontLeft, .subwoofer]
        ) == nil,
    "Dolby LFE source admission rejected exclusive sources or accepted a mixed/physical SUB output"
)
require(
    dolbyReserveAtNight == 0
        && DolbyLFEGainPolicy.outputTrimDB(
            baseTrimDB: -15, commonReserveDB: dolbyReserveAtNight, isLFE: true
        ) == -5
        && DolbyLFEGainPolicy.outputTrimDB(
            baseTrimDB: -15, commonReserveDB: dolbyReserveAtNight, isLFE: false
        ) == -15
        && dolbyReserveAtUnity == 10
        && DolbyLFEGainPolicy.outputTrimDB(
            baseTrimDB: 0, commonReserveDB: dolbyReserveAtUnity, isLFE: true
        ) == 0
        && DolbyLFEGainPolicy.outputTrimDB(
            baseTrimDB: 0, commonReserveDB: dolbyReserveAtUnity, isLFE: false
        ) == -10
        && DolbyLFEGainPolicy.outputTrimDB(
            baseTrimDB: 0, commonReserveDB: 0, isLFE: true
        ) == nil,
    "Dolby LFE relative 10 dB trim must reserve headroom without positive output gain"
)
for step in 0...48 {
    let master = -Double(48 - step)
    let staticBases = [-24.0, -9.0, -1.5]
    let fullReserve = DolbyLFEGainPolicy.commonReserveDB(
        lfeBaseTrimDB: staticBases.map {
            max(-48, min(0, $0 + master))
        }
    )
    let scalarReserve = DolbyLFEGainPolicy.commonReserveDBForMasterPreview(
        masterDB: master,
        staticMaximumBaseTrimDB: staticBases.max()!
    )
    require(
        fullReserve != nil && scalarReserve != nil
            && abs(fullReserve! - scalarReserve!) < 1.0e-12,
        "Dolby scalar Master preview diverged from the full LFE reserve oracle"
    )
}
let trimOracleStaticBases = [-24.0, -9.0, -1.5, -48.0]
let trimOracleRoles: [CalibrationChannelRole] = [
    .frontLeft, .lfe, .fullRangeOther, .lfe
]
for step in 0...48 {
    let master = -Double(48 - step)
    let fullBases = trimOracleStaticBases.map {
        max(-48, min(0, $0 + master))
    }
    let fullReserve = DolbyLFEGainPolicy.commonReserveDB(
        lfeBaseTrimDB: fullBases.enumerated().compactMap { index, value in
            trimOracleRoles[index] == .lfe ? value : nil
        }
    )
    let scalarReserve = DolbyLFEGainPolicy.commonReserveDBForMasterPreview(
        masterDB: master,
        staticMaximumBaseTrimDB: trimOracleStaticBases[1]
    )
    let fullEffective = fullBases.enumerated().map { index, value in
        DolbyLFEGainPolicy.outputTrimDB(
            baseTrimDB: value,
            commonReserveDB: fullReserve ?? 0,
            isLFE: trimOracleRoles[index] == .lfe
        ) ?? .nan
    }
    let scalarEffective = fullBases.enumerated().map { index, value in
        DolbyLFEGainPolicy.outputTrimDB(
            baseTrimDB: value,
            commonReserveDB: scalarReserve ?? 0,
            isLFE: trimOracleRoles[index] == .lfe
        ) ?? .nan
    }
    require(
        fullReserve != nil && scalarReserve != nil
            && zip(fullEffective, scalarEffective).allSatisfy {
                abs($0 - $1) < 1.0e-12
            },
        "Dolby scalar trim candidate diverged from the full per-output trim oracle"
    )
}
let bassManagementResponse = BassManagementDesigner.response(
    configuration: bassManagementConfiguration,
    frequenciesHz: [40, 80, 160]
)
let crossoverPoint = bassManagementResponse[1]
require(
    bassManagementConfiguration.isValid
        && bassManagementResponse.count == 3
        && crossoverPoint.mainPathDB < -5.9
        && crossoverPoint.subPathDB < -5.9
        && abs(crossoverPoint.combinedMainSubDB) < 0.01
        && bassManagementResponse[0].mainPathDB < bassManagementResponse[2].mainPathDB,
    "bass-management LR crossover preview did not preserve complementary paths"
)
let invalidBassManagement = BassManagementConfiguration(
    enabled: true,
    crossoverFrequencyHz: 5,
    subGainDB: 99,
    subDelayMilliseconds: -4
).normalized
require(
    invalidBassManagement.crossoverFrequencyHz == 30
        && invalidBassManagement.subGainDB == 12
        && invalidBassManagement.subDelayMilliseconds == 0,
    "bass-management configuration normalization did not fail closed"
)
let flatBassResponse = [20.0, 40, 80, 160, 320].map {
    CalibrationFrequencyPoint(frequencyHz: $0, magnitudeDB: 0, phaseDegrees: 0)
}
let summedBassReport = BassManagementVerifier.analyze(
    configuration: bassManagementConfiguration,
    mainResponse: flatBassResponse,
    subResponse: flatBassResponse,
    frequenciesHz: [40, 80, 160]
)
require(
    summedBassReport.isAvailable
        && summedBassReport.points.count == 3
        && abs(summedBassReport.crossoverCombinedDB ?? -99) < 0.01
        && abs(summedBassReport.crossoverPhaseDifferenceDegrees ?? 99) < 0.01
        && (summedBassReport.maximumCancellationDB ?? 99) < 0.01,
    "phase-aware LR4 summed-response verification did not preserve an aligned flat pair"
)
let invertedSubResponse = flatBassResponse.map {
    CalibrationFrequencyPoint(
        frequencyHz: $0.frequencyHz,
        magnitudeDB: $0.magnitudeDB,
        phaseDegrees: 180
    )
}
let cancellationBassReport = BassManagementVerifier.analyze(
    configuration: bassManagementConfiguration,
    mainResponse: flatBassResponse,
    subResponse: invertedSubResponse,
    frequenciesHz: [40, 80, 160]
)
require(
    cancellationBassReport.isAvailable
        && (cancellationBassReport.maximumCancellationDB ?? 0) > 20
        && !cancellationBassReport.warnings.isEmpty,
    "summed-response verification did not flag a polarity cancellation"
)
let lr2BassReport = BassManagementVerifier.analyze(
    configuration: BassManagementConfiguration(
        enabled: true,
        crossoverFrequencyHz: 80,
        mainHighPassOrder: .linkwitzRiley2,
        subLowPassOrder: .linkwitzRiley2,
        redirectMainBassToSubwoofer: true,
        subPolarityInverted: true
    ),
    mainResponse: flatBassResponse,
    subResponse: flatBassResponse,
    frequenciesHz: [40, 80, 160]
)
require(
    lr2BassReport.isAvailable
        && abs(lr2BassReport.crossoverCombinedDB ?? -99) < 0.01,
    "phase-aware LR2 verification did not honor the explicit polarity inversion"
)
for measurementRate in [96_000.0, 192_000.0] {
    let band = CalibrationChannelRole.lfe.measurementSweepBand(sampleRate: measurementRate)
    let configuration = SweepMeasurementConfiguration(
        sampleRate: measurementRate,
        durationSeconds: LowFrequencyCalibrationPolicy.sweepDurationSeconds,
        startFrequencyHz: band.startFrequencyHz,
        endFrequencyHz: band.endFrequencyHz,
        levelDBFS: -30,
        preRollSeconds: LowFrequencyCalibrationPolicy.sweepPreRollSeconds,
        tailSeconds: LowFrequencyCalibrationPolicy.sweepTailSeconds
    )
    let program = try ESSClockSyncPilot.makeProgram(
        sweep: configuration.excitation(),
        sampleRate: measurementRate,
        pilotBand: .lowFrequency,
        pilotLevelDBFS: LowFrequencyCalibrationPolicy.pilotLevelDBFS
    )
    let requiredFrames = CalibrationMeasurementBufferSizing.requiredFrameCount(
        excitationFrameCount: program.samples.count,
        preRollFrameCount: configuration.preRollFrames,
        tailFrameCount: configuration.tailFrames
    )
    require(requiredFrames != nil
                && requiredFrames! <= CalibrationMeasurementBufferSizing.capacityFrameCount(
                    sampleRate: measurementRate
                ),
            "dedicated LFE capture exceeded the \(Int(measurementRate)) Hz measurement buffer")
    if measurementRate == 96_000 {
        let measurementDSP = try MatrixDSP()
        try measurementDSP.configure(inputCount: 1, outputCount: 1)
        try measurementDSP.configureMeasurement(
            maximumFrameCount: CalibrationMeasurementBufferSizing.capacityFrameCount(
                sampleRate: measurementRate
            )
        )
        require(measurementDSP.startMeasurement(
                    output: 0,
                    excitation: program.samples,
                    preRollFrames: configuration.preRollFrames,
                    tailFrames: configuration.tailFrames
                ),
                "C realtime DSP rejected the maximum dedicated LFE capture shape")
        measurementDSP.stopMeasurement()
    }
}
require(CalibrationMeasurementBufferSizing.requiredFrameCount(
            excitationFrameCount: Int.max,
            preRollFrameCount: 1,
            tailFrameCount: 1
        ) == nil,
        "measurement buffer sizing accepted integer overflow")
let dedicatedTimingReference = CalibrationChannel(
    endpoint: .init(deviceUID: "timing-reference", channel: 1, sampleRate: 48_000),
    deviceName: "Reference",
    channelName: "Out 1",
    role: .frontLeft,
    automaticArrivalMilliseconds: 10,
    automaticTimingConfidence: 0.9,
    frequencyResponse: [.init(frequencyHz: 80, magnitudeDB: 0, phaseDegrees: 10)]
)
let dedicatedTimingPeer = CalibrationChannel(
    endpoint: .init(deviceUID: "timing-peer", channel: 1, sampleRate: 48_000),
    deviceName: "Peer",
    channelName: "Out 1",
    role: .frontRight,
    automaticArrivalMilliseconds: 12,
    automaticTimingConfidence: 0.9,
    frequencyResponse: [.init(frequencyHz: 80, magnitudeDB: 0, phaseDegrees: 12)]
)
let dedicatedLowChannel = CalibrationChannel(
    endpoint: .init(deviceUID: "timing-sub", channel: 1, sampleRate: 48_000),
    deviceName: "Sub",
    channelName: "Out 1",
    role: .lfe
)
let dedicatedLowMeasurement = DedicatedLowFrequencyTimingMeasurement(
    channelID: dedicatedLowChannel.id,
    role: .lfe,
    arrivalMilliseconds: 15,
    frequencyResponse: [.init(frequencyHz: 80, magnitudeDB: 0, phaseDegrees: 30)]
)
let dedicatedTimingPlan = DedicatedLowFrequencyTimingPlanner.makePlan(
    profileChannels: [dedicatedTimingReference, dedicatedTimingPeer, dedicatedLowChannel],
    eligibleFullRangeChannelIDs: [dedicatedTimingReference.id, dedicatedTimingPeer.id],
    lowFrequencyMeasurements: [dedicatedLowMeasurement],
    preferredReferenceChannelID: nil
)
require(dedicatedTimingPlan?.referenceChannelID == dedicatedTimingReference.id
            && dedicatedTimingPlan?.commonArrivalMilliseconds == 15
            && dedicatedTimingPlan?.fullRangeDelayMilliseconds[dedicatedTimingReference.id] == 5
            && dedicatedTimingPlan?.fullRangeDelayMilliseconds[dedicatedTimingPeer.id] == 3
            && dedicatedTimingPlan?.lowFrequencyAdjustments.first?.delayMilliseconds == 0
            && dedicatedTimingPlan?.lowFrequencyAdjustments.first?.invertPolarity == false
            && dedicatedTimingPlan?.lowFrequencyAdjustments.first?.phaseLagDegrees == 164,
        "dedicated low-frequency timing plan did not preserve the full-range group")
var independentlyImportedTimingReference = dedicatedTimingReference
independentlyImportedTimingReference.automaticESSMeasurementSessionID = .init(rawValue: "independent-ess")
require(DedicatedLowFrequencyTimingPlanner.makePlan(
    profileChannels: [independentlyImportedTimingReference, dedicatedLowChannel],
    eligibleFullRangeChannelIDs: [independentlyImportedTimingReference.id],
    lowFrequencyMeasurements: [dedicatedLowMeasurement], preferredReferenceChannelID: nil
) == nil, "independent DRC ESS was treated as a common-clock low-frequency timing reference")
require(DedicatedLowFrequencyTimingPlanner.makePlan(
            profileChannels: [dedicatedTimingReference, dedicatedLowChannel],
            eligibleFullRangeChannelIDs: [],
            lowFrequencyMeasurements: [dedicatedLowMeasurement],
            preferredReferenceChannelID: nil
        ) == nil,
        "dedicated low-frequency timing planner applied without a full-range reference")
var outOfBandTimingReference = dedicatedTimingReference
outOfBandTimingReference.frequencyResponse = [
    .init(frequencyHz: 1_000, magnitudeDB: 0, phaseDegrees: 0)
]
require(DedicatedLowFrequencyTimingPlanner.makePlan(
            profileChannels: [outOfBandTimingReference, dedicatedLowChannel],
            eligibleFullRangeChannelIDs: [outOfBandTimingReference.id],
            lowFrequencyMeasurements: [dedicatedLowMeasurement],
            preferredReferenceChannelID: outOfBandTimingReference.id
        ) == nil,
        "dedicated low-frequency timing planner extrapolated phase outside measured data")
var excessivelyLateLowMeasurement = dedicatedLowMeasurement
excessivelyLateLowMeasurement.arrivalMilliseconds = 150
require(DedicatedLowFrequencyTimingPlanner.makePlan(
            profileChannels: [dedicatedTimingReference, dedicatedLowChannel],
            eligibleFullRangeChannelIDs: [dedicatedTimingReference.id],
            lowFrequencyMeasurements: [excessivelyLateLowMeasurement],
            preferredReferenceChannelID: dedicatedTimingReference.id
        ) == nil,
        "dedicated low-frequency timing planner silently clamped an excessive delay")
require(RawESSAnalyzerVersion.supportsTimingPhase(RawESSAnalyzerVersion.broadbandPilot)
            && RawESSAnalyzerVersion.supportsTimingPhase(RawESSAnalyzerVersion.roleBandPilot)
            && RawESSAnalyzerVersion.supportsTimingPhase(
                RawESSAnalyzerVersion.capturedTemplatePilot
            )
            && !RawESSAnalyzerVersion.supportsTimingPhase("raw-ess-legacy"),
        "raw ESS timing protocol allow-list changed")
require(RawESSAnalyzerVersion.usesRoleBandPilot(RawESSAnalyzerVersion.roleBandPilot)
            && RawESSAnalyzerVersion.usesRoleBandPilot(
                RawESSAnalyzerVersion.capturedTemplatePilot
            )
            && !RawESSAnalyzerVersion.usesRoleBandPilot(
                RawESSAnalyzerVersion.broadbandPilot
            ),
        "role-band pilot analyzer version mapping changed")
require(InterfaceTextSizePolicy.normalized(-99) == -2
            && InterfaceTextSizePolicy.normalized(99) == 4,
        "interface text-size bounds changed")
require(InterfaceTextSizePolicy.increased(4) == 4
            && InterfaceTextSizePolicy.decreased(-2) == -2,
        "interface text-size keyboard steps exceeded bounds")
require(InterfaceTextSizePolicy.layoutScale(for: 0) == 1
            && InterfaceTextSizePolicy.layoutScale(for: 4)
                > InterfaceTextSizePolicy.layoutScale(for: 1),
        "interface text-size layout scale is not monotonic or resettable")
for style in InterfaceSemanticTextStyle.allCases {
    require(
        InterfaceTextSizePolicy.pointSize(for: style, level: 4)
            > InterfaceTextSizePolicy.pointSize(for: style, level: 0)
            && InterfaceTextSizePolicy.pointSize(for: style, level: -2)
                < InterfaceTextSizePolicy.pointSize(for: style, level: 0),
        "semantic font style did not scale natively at every text-size level"
    )
}
for textLevel in InterfaceTextSizePolicy.minimumLevel...InterfaceTextSizePolicy.maximumLevel {
    for matrixZoom in [0.6, 1.0, 1.6] {
        let scale = matrixZoom * InterfaceTextSizePolicy.layoutScale(for: textLevel)
        let width = 72 * scale
        let height = 40 * scale
        let headerWidth = max(190, 260 * scale)
        let headerHeight = max(92, 128 * scale)
        let hit = MatrixHitTesting.crosspoint(
            x: headerWidth + width * 1.5,
            y: headerHeight + height * 0.5,
            outputHeaderWidth: headerWidth,
            inputHeaderHeight: headerHeight,
            cellWidth: width,
            cellHeight: height,
            visibleInputs: [0, 4, 9],
            visibleOutputs: [2, 7]
        )
        require(hit == .init(input: 4, output: 2),
                "Matrix hit coordinate diverged from semantic text/layout scaling")
    }
}
require(MatrixHitTesting.crosspoint(
    x: 100,
    y: 100,
    outputHeaderWidth: 200,
    inputHeaderHeight: 120,
    cellWidth: 72,
    cellHeight: 40,
    visibleInputs: [0],
    visibleOutputs: [0]
) == nil, "Matrix header was misclassified as a crosspoint")
let migrated = try decoder.decode(RouterConfiguration.self, from: legacyJSON)
require(migrated.schemaVersion == 4, "router schema did not migrate to 4")
require(migrated.safeSumEnabled, "legacy router configuration did not enable Safe Sum")
require(migrated.appRoutes.count == 1, "legacy selected application was not uniquely migrated")
require(migrated.appRoutes[0].bundleID == "com.example.player", "migrated bundle ID changed")
require(migrated.appRoutes[0].mode == .matrix, "legacy route should migrate into Matrix mode")
require(migrated.appRoutes[0].isEnabled, "legacy route should remain enabled")

let encoded = try encoder.encode(migrated)
let encodedText = String(decoding: encoded, as: UTF8.self)
require(!encodedText.contains("systemAudioMode"), "legacy systemAudioMode was re-encoded")
require(!encodedText.contains("selectedApplicationBundleIDs"), "legacy bundle list was re-encoded")
require(!encodedText.contains("redirectTappedAudio"), "legacy redirect flag was re-encoded")

let safeSummed = RouterConfiguration.safeSummedMatrix(
    [1, 1, 0.8, -0.2],
    inputCount: 2,
    outputCount: 2
)
require(abs(safeSummed[0] - 0.5) < 0.000_001
            && abs(safeSummed[1] - 0.5) < 0.000_001,
        "Safe Sum did not proportionally attenuate two unity inputs")
require(abs(safeSummed[2] - 0.8) < 0.000_001
            && abs(safeSummed[3] + 0.2) < 0.000_001,
        "Safe Sum changed a safe signed row or its polarity")
let quietSafeSum = RouterConfiguration.safeSummedMatrix(
    [0.25, 0.25],
    inputCount: 2,
    outputCount: 1
)
require(quietSafeSum == [0.25, 0.25],
        "Safe Sum raised or changed a row already below unity")
let safeSumConfiguration = RouterConfiguration(
    matrixInputCount: 2,
    matrixOutputCount: 1,
    matrixGains: [1, 1]
)
require(safeSumConfiguration.safeSumEnabled
            && abs(safeSumConfiguration.matrixGains[0] - 0.5) < 0.000_001,
        "new Router configuration did not apply Safe Sum by default")
let unrestrictedSumConfiguration = RouterConfiguration(
    matrixInputCount: 2,
    matrixOutputCount: 1,
    matrixGains: [1, 1],
    safeSumEnabled: false
)
require(unrestrictedSumConfiguration.matrixGains == [1, 1],
        "disabled Safe Sum still modified Matrix gains")

let oldRouteJSON = #"""
{
  "bundleID": "com.example.old",
  "displayName": "Old Player",
  "mode": "direct",
  "outputDeviceUIDs": ["one", "one", "two"],
  "isEnabled": true
}
"""#.data(using: .utf8)!
let oldRoute = try decoder.decode(AppRouteConfiguration.self, from: oldRouteJSON)
require(oldRoute.gainTrimDB == 0, "missing trim should migrate to 0 dB")
require(oldRoute.outputDeviceUIDs == ["one"], "direct route must normalize to one output")

var highTrim = AppRouteConfiguration(bundleID: "high", displayName: "High", gainTrimDB: 99)
var lowTrim = AppRouteConfiguration(bundleID: "low", displayName: "Low", gainTrimDB: -99)
highTrim.normalize()
lowTrim.normalize()
require(highTrim.gainTrimDB == 12, "positive trim clamp failed")
require(lowTrim.gainTrimDB == -24, "negative trim clamp failed")

let curve = try MicrophoneCalibrationCurve(contents: "Sens Factor = -0.100 dB\n20 -2\n200 0\n2000 2\n")
require(curve.hasSensitivityMetadata, "UMIK sensitivity metadata was not detected")
require(curve.points.count == 3, "UMIK curve point count is wrong")
require(abs(curve.correctionDB(at: 200) - 0) < 0.0001, "exact UMIK correction lookup failed")
require(abs(curve.correctionDB(at: sqrt(200 * 2000)) - 1) < 0.0001, "log interpolation failed")

let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
let endpoint48 = CalibrationEndpointID(deviceUID: "device-a", channel: 3, sampleRate: 48_000)
let endpoint96 = CalibrationEndpointID(deviceUID: "device-a", channel: 3, sampleRate: 96_000)
let legacyWorkspaceSource = CalibrationWorkspace(schemaVersion: 3, profiles: [
    CalibrationProfile(
        id: profileID,
        listeningPosition: "Main Seat",
        channels: [
            CalibrationChannel(
                endpoint: endpoint48,
                deviceName: "Interface",
                channelName: "Out 3",
                role: .frontLeft
            ),
            CalibrationChannel(
                endpoint: endpoint96,
                deviceName: "Interface",
                channelName: "Out 3",
                role: .frontLeft
            )
        ]
    )
])
var legacyObject = try JSONSerialization.jsonObject(
    with: CalibrationConfigurationStore.encoder.encode(legacyWorkspaceSource)
) as! [String: Any]
legacyObject["schemaVersion"] = 3
legacyObject.removeValue(forKey: "physicalSpeakers")
legacyObject.removeValue(forKey: "measurementPositions")
legacyObject.removeValue(forKey: "measurementSessions")
legacyObject.removeValue(forKey: "firFilters")
legacyObject.removeValue(forKey: "multiPositionCaptureCampaigns")
var legacyProfiles = legacyObject["profiles"] as! [[String: Any]]
for profileIndex in legacyProfiles.indices {
    legacyProfiles[profileIndex].removeValue(forKey: "measurementPositionID")
    var channels = legacyProfiles[profileIndex]["channels"] as! [[String: Any]]
    for channelIndex in channels.indices {
        channels[channelIndex].removeValue(forKey: "physicalSpeakerID")
    }
    legacyProfiles[profileIndex]["channels"] = channels
}
legacyObject["profiles"] = legacyProfiles
let legacyWorkspaceData = try JSONSerialization.data(withJSONObject: legacyObject)
let migratedWorkspace = try CalibrationConfigurationStore.decoder.decode(
    CalibrationWorkspace.self,
    from: legacyWorkspaceData
)
require(migratedWorkspace.schemaVersion == 8, "calibration workspace did not migrate to schema 8")
require(migratedWorkspace.physicalSpeakers.count == 1, "same endpoint at two rates must map to one speaker")
require(migratedWorkspace.measurementPositions.count == 1, "legacy listening position was not migrated")
let migratedChannels = migratedWorkspace.profiles[0].channels
require(migratedChannels[0].physicalSpeakerID == migratedChannels[1].physicalSpeakerID,
        "physical speaker identity still depends on sample rate")
require(migratedWorkspace.physicalSpeakers[0].endpointBinding?.deviceUID == "device-a",
        "speaker endpoint binding was not preserved")
require(migratedWorkspace.physicalSpeakers[0].endpointBinding?.channel == 3,
        "speaker endpoint channel was not preserved")

let roundTripWorkspace = try CalibrationConfigurationStore.decoder.decode(
    CalibrationWorkspace.self,
    from: CalibrationConfigurationStore.encoder.encode(migratedWorkspace)
)
require(roundTripWorkspace.physicalSpeakers.map(\.id) == migratedWorkspace.physicalSpeakers.map(\.id),
        "speaker IDs changed after a save/load round trip")
require(roundTripWorkspace.measurementPositions.map(\.id) == migratedWorkspace.measurementPositions.map(\.id),
        "measurement position IDs changed after a save/load round trip")

let normalizedPose = ListenerPose(
    position: .init(x: .nan, y: 1, z: .infinity),
    yawDegrees: 540,
    pitchDegrees: 120,
    rollDegrees: -540
)
require(normalizedPose.position.x == 0 && normalizedPose.position.y == 1 && normalizedPose.position.z == 0,
        "listener position did not reject non-finite coordinates")
require(normalizedPose.yawDegrees == -180 && normalizedPose.pitchDegrees == 90
        && normalizedPose.rollDegrees == -180,
        "listener orientation normalization failed")

let speakerID = migratedWorkspace.physicalSpeakers[0].id
let binding = migratedWorkspace.physicalSpeakers[0].endpointBinding!
let positionID = migratedWorkspace.measurementPositions[0].id
let microphoneAssetID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
let coefficientAssetID = UUID(uuidString: "66666666-7777-8888-9999-aaaaaaaaaaaa")!
let provenanceDate = Date(timeIntervalSince1970: 1_700_000_000)
let session = MeasurementProvenance(
    id: .init(rawValue: "measurement-one"),
    physicalSpeakerID: speakerID,
    endpointBinding: binding,
    measurementPositionID: positionID,
    sampleRate: 48_000,
    microphoneInputDeviceUID: "umik-1",
    microphoneCalibrationAssetID: microphoneAssetID,
    microphoneOrientation: .onAxis,
    createdAt: provenanceDate,
    analyzerVersion: "0.9-lab"
)
var bassMainSession = session
bassMainSession.rawAssetIDs = [UUID(), UUID(), UUID()]
bassMainSession.sweepLevelDBFS = -18
var bassSubSession = bassMainSession
bassSubSession.id = .init(rawValue: "physical-sub-measurement")
bassSubSession.physicalSpeakerID = .init(rawValue: "physical-sub")
bassSubSession.endpointBinding = .init(
    deviceUID: bassMainSession.endpointBinding.deviceUID,
    channel: bassMainSession.endpointBinding.channel + 1
)
let admittedBassPair = BassManagementAdmission.rejectionReasons(
    main: bassMainSession,
    sub: bassSubSession,
    mainRole: .frontLeft,
    subRole: .subwoofer,
    positionKind: .mainListeningPosition,
    mainRawPassed: true,
    subRawPassed: true,
    mainTimingPhaseEligible: true,
    subTimingPhaseEligible: true
)
require(admittedBassPair.isEmpty, "matching main / physical SUB raw pair was rejected")
let lfeBassPair = BassManagementAdmission.rejectionReasons(
    main: bassMainSession,
    sub: bassSubSession,
    mainRole: .frontLeft,
    subRole: .lfe,
    positionKind: .mainListeningPosition,
    mainRawPassed: true,
    subRawPassed: true,
    mainTimingPhaseEligible: true,
    subTimingPhaseEligible: true
)
require(!lfeBassPair.isEmpty, "LFE content was admitted as a physical SUB")
var mismatchedBassSub = bassSubSession
mismatchedBassSub.measurementPositionID = .init(rawValue: "different-position")
mismatchedBassSub.sweepLevelDBFS = -12
let rejectedBassPair = BassManagementAdmission.rejectionReasons(
    main: bassMainSession,
    sub: mismatchedBassSub,
    mainRole: .frontLeft,
    subRole: .subwoofer,
    positionKind: .mainListeningPosition,
    mainRawPassed: true,
    subRawPassed: true,
    mainTimingPhaseEligible: true,
    subTimingPhaseEligible: false
)
require(rejectedBassPair.count >= 3,
        "mismatched position, sweep level or timing evidence was admitted")
let filter = FIRFilterProvenance(
    id: .init(rawValue: "filter-one"),
    physicalSpeakerID: speakerID,
    endpointBinding: binding,
    sampleRate: 48_000,
    measurementSessionID: session.id,
    microphoneCalibrationAssetID: microphoneAssetID,
    solverVersion: "delta-fixture",
    coefficientAssetID: coefficientAssetID,
    coefficientChecksum: "ABCDEF",
    tapCount: 32_768,
    createdAt: provenanceDate
)
let compatibleContext = FIRPlaybackContext(
    physicalSpeakerID: speakerID,
    endpointBinding: binding,
    sampleRate: 48_000,
    availableMeasurements: [session.id: session],
    availableCoefficientAssetIDs: [coefficientAssetID]
)
require(filter.compatibility(with: compatibleContext).isCompatible,
        "matching FIR provenance was rejected")
let incompatibleContext = FIRPlaybackContext(
    physicalSpeakerID: speakerID,
    endpointBinding: binding,
    sampleRate: 96_000,
    outputChannelCount: 2,
    availableMeasurements: [:],
    availableCoefficientAssetIDs: []
)
let incompatibilities = filter.compatibility(with: incompatibleContext).issues
require(incompatibilities.contains(.sampleRateMismatch), "sample-rate mismatch was not detected")
require(incompatibilities.contains(.channelTopologyMismatch), "channel topology mismatch was not detected")
require(incompatibilities.contains(.measurementSessionMissing), "missing measurement was not detected")
require(incompatibilities.contains(.coefficientAssetMissing), "missing coefficient asset was not detected")
require(filter.coefficientChecksum == "abcdef", "coefficient checksum was not normalized")

let coefficientFixture: [Float] = [1, 0.25, -0.125, 0]
let coefficientData = try FIRCoefficientAssetCodec.encode(
    coefficients: coefficientFixture,
    sampleRate: 48_000
)
let coefficientRoundTrip = try FIRCoefficientAssetCodec.decode(data: coefficientData)
require(coefficientRoundTrip.coefficients == coefficientFixture,
        "FIR coefficient binary round trip changed samples")
require(coefficientRoundTrip.sampleRate == 48_000 && coefficientRoundTrip.channelCount == 1,
        "FIR coefficient binary header changed")
require(coefficientRoundTrip.checksum.count == 64,
        "FIR coefficient SHA-256 was not generated")
var corruptedCoefficientData = coefficientData
corruptedCoefficientData[corruptedCoefficientData.count - 1] ^= 0x01
do {
    _ = try FIRCoefficientAssetCodec.decode(
        data: corruptedCoefficientData,
        expectedChecksum: coefficientRoundTrip.checksum
    )
    require(false, "corrupted FIR coefficient asset passed checksum validation")
} catch FIRCoefficientAssetError.checksumMismatch {
    // Expected fail-closed behavior.
}

let coefficientTestRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("AudioMatrixRouter-FIRAsset-\(UUID().uuidString)", isDirectory: true)
defer { try? FileManager.default.removeItem(at: coefficientTestRoot) }
let coefficientStore = CalibrationConfigurationStore(
    fileURL: coefficientTestRoot.appendingPathComponent("calibration.json"),
    assetsDirectoryURL: coefficientTestRoot.appendingPathComponent("assets", isDirectory: true)
)
let storedCoefficient = try coefficientStore.writeFIRCoefficientAsset(
    coefficients: coefficientFixture,
    sampleRate: 48_000,
    displayName: "Fixture",
    endpointID: "device-a#3"
)
let storedFilter = FIRFilterProvenance(
    id: .init(rawValue: "stored-filter"),
    physicalSpeakerID: speakerID,
    endpointBinding: binding,
    sampleRate: 48_000,
    measurementSessionID: session.id,
    microphoneCalibrationAssetID: microphoneAssetID,
    solverVersion: "asset-codec-test",
    coefficientAssetID: storedCoefficient.metadata.id,
    coefficientChecksum: storedCoefficient.asset.checksum,
    tapCount: coefficientFixture.count,
    createdAt: provenanceDate
)
let storedValidation = FIRCoefficientAssetCatalog.validate(
    filters: [storedFilter],
    calibrationAssets: [storedCoefficient.metadata],
    assetsDirectoryURL: coefficientStore.assetsDirectoryURL
)
require(storedValidation.count == 1 && storedValidation[0].isValid,
        "stored FIR coefficient asset did not validate")
let correctionBankPlan = FIRBankPlanner.makePlan(
    speakers: migratedWorkspace.physicalSpeakers,
    filters: [storedFilter],
    availableCoefficientAssetIDs: [storedCoefficient.metadata.id],
    sampleRate: 48_000
)
require(correctionBankPlan.canLoad && correctionBankPlan.lanes.first?.mode == .correction,
        "validated FIR coefficient asset did not produce a correction lane")
let fixtureCoefficients = FIRValidationFixture.coefficients(tapCount: 128)
require(fixtureCoefficients.count == 128
            && fixtureCoefficients[0] == 1
            && fixtureCoefficients.dropFirst().allSatisfy { $0 == 0 },
        "validation FIR fixture is not a padded unity impulse")
let fixtureAssetID = UUID()
let fixtureFilter = FIRFilterProvenance(
    id: .init(rawValue: "validation-fixture"),
    physicalSpeakerID: storedFilter.physicalSpeakerID,
    endpointBinding: storedFilter.endpointBinding,
    sampleRate: 48_000,
    measurementSessionID: FIRValidationFixture.syntheticMeasurementSessionID,
    microphoneCalibrationAssetID: nil,
    solverVersion: FIRValidationFixture.solverVersion,
    coefficientAssetID: fixtureAssetID,
    coefficientChecksum: String(repeating: "a", count: 64),
    tapCount: 128,
    createdAt: storedFilter.createdAt.addingTimeInterval(60)
)
require(fixtureFilter.isValidationFixture,
        "validation FIR provenance marker changed")
let realFilterPriorityPlan = FIRBankPlanner.makePlan(
    speakers: migratedWorkspace.physicalSpeakers,
    filters: [storedFilter, fixtureFilter],
    availableCoefficientAssetIDs: [storedCoefficient.metadata.id, fixtureAssetID],
    sampleRate: 48_000
)
require(realFilterPriorityPlan.lanes.first?.filterID == storedFilter.id,
        "newer validation fixture overrode a real correction filter")
let fixtureOnlyPlan = FIRBankPlanner.makePlan(
    speakers: migratedWorkspace.physicalSpeakers,
    filters: [fixtureFilter],
    availableCoefficientAssetIDs: [fixtureAssetID],
    sampleRate: 48_000
)
require(fixtureOnlyPlan.lanes.first?.mode == .correction
            && fixtureOnlyPlan.lanes.first?.filterID == fixtureFilter.id,
        "validation fixture did not exercise the correction lane")
require(!fixtureOnlyPlan.canLoad
            && fixtureOnlyPlan.issues.contains(where: {
                $0.id == "validation-fixture-headroom" && $0.isBlocking
            }),
        "validation fixture accepted non-unity headroom settings")
let fixtureUnityPlan = FIRBankPlanner.makePlan(
    speakers: migratedWorkspace.physicalSpeakers,
    filters: [fixtureFilter],
    availableCoefficientAssetIDs: [fixtureAssetID],
    sampleRate: 48_000,
    headroomPolicy: .init(inputTrimDB: 0, maximumDesignedBoostDB: 0)
)
require(fixtureUnityPlan.canLoad
            && fixtureUnityPlan.lanes.first?.isValidationFixture == true,
        "unity validation fixture plan did not become loadable at 0 dB")
var unsafeMetadata = storedCoefficient.metadata
unsafeMetadata.storedFilename = "../outside.amfir"
let unsafeValidation = FIRCoefficientAssetCatalog.validate(
    filters: [storedFilter],
    calibrationAssets: [unsafeMetadata],
    assetsDirectoryURL: coefficientStore.assetsDirectoryURL
)
require(unsafeValidation.first?.isValid == false,
        "unsafe FIR coefficient path was accepted")

let deltaBankPlan = FIRBankPlanner.makePlan(
    speakers: migratedWorkspace.physicalSpeakers,
    filters: [filter],
    sampleRate: 48_000
)
require(deltaBankPlan.canLoad, "assigned physical output did not produce a loadable FIR bank plan")
require(deltaBankPlan.lanes.count == 1, "FIR bank planner did not remain sparse")
require(deltaBankPlan.lanes[0].mode == .latencyMatchedDelta,
        "missing coefficient asset did not fail closed to latency-matched delta")
require(deltaBankPlan.latencySamples == 256, "FIR bank common latency changed")
require(abs(deltaBankPlan.headroomPolicy.linearInputGain - 0.5011872) < 0.0001,
        "FIR bank headroom gain changed")
let inactiveEndpointPlan = FIRBankPlanner.makePlan(
    speakers: migratedWorkspace.physicalSpeakers,
    filters: [],
    allowedOutputDeviceUIDs: [],
    sampleRate: 48_000
)
require(inactiveEndpointPlan.lanes.isEmpty && !inactiveEndpointPlan.canLoad,
        "FIR bank included an endpoint outside current Matrix outputs")

var duplicateSpeaker = migratedWorkspace.physicalSpeakers[0]
duplicateSpeaker.id = .init(rawValue: "duplicate-speaker")
duplicateSpeaker.name = "Duplicate"
let duplicateBankPlan = FIRBankPlanner.makePlan(
    speakers: migratedWorkspace.physicalSpeakers + [duplicateSpeaker],
    filters: [],
    sampleRate: 48_000
)
require(!duplicateBankPlan.canLoad, "duplicate physical endpoints were accepted by FIR bank")
require(duplicateBankPlan.issues.contains(where: { $0.id.hasPrefix("duplicate-") && $0.isBlocking }),
        "duplicate endpoint issue was not reported")

let insufficientHeadroomPlan = FIRBankPlanner.makePlan(
    speakers: migratedWorkspace.physicalSpeakers,
    filters: [],
    sampleRate: 48_000,
    headroomPolicy: .init(inputTrimDB: -3, maximumDesignedBoostDB: 6)
)
require(!insufficientHeadroomPlan.canLoad, "unsafe FIR headroom policy was accepted")

let provenanceWorkspace = CalibrationWorkspace(
    profiles: migratedWorkspace.profiles,
    physicalSpeakers: migratedWorkspace.physicalSpeakers,
    measurementPositions: migratedWorkspace.measurementPositions,
    measurementSessions: [session],
    firFilters: [filter]
)
let provenanceRoundTrip = try CalibrationConfigurationStore.decoder.decode(
    CalibrationWorkspace.self,
    from: CalibrationConfigurationStore.encoder.encode(provenanceWorkspace)
)
require(provenanceRoundTrip.schemaVersion == 8, "provenance workspace schema changed")
require(provenanceRoundTrip.measurementSessions == [session], "measurement provenance did not round trip")
require(provenanceRoundTrip.firFilters == [filter], "FIR provenance did not round trip")

let firLaboratory = FIRLaboratory.run(knownDelaySamples: 8)
require(firLaboratory?.deltaPassed == true, "FIR laboratory delta fixture failed")
require(firLaboratory?.delayPassed == true, "FIR laboratory known-delay fixture failed")
require(firLaboratory?.partitionedPassed == true, "partitioned FIR did not match the reference")
require(firLaboratory?.partitionedLatencySamples == 16, "partitioned FIR latency changed")
require(firLaboratory?.callbackFramePattern == [1, 7, 3, 11, 2, 5, 3],
        "FIR laboratory callback-boundary fixture changed")

let benchmark = FIRPerformanceBenchmark.run(
    simulatedDurationSeconds: 0.02,
    tapCount: 1_024,
    partitionSize: 64,
    scenarios: [.init(sampleRate: 48_000, callbackFrames: 64)]
)
require(benchmark?.controlContractPassed == true,
        "partitioned FIR accepted a filter load while processing")
require(benchmark?.results.count == 1, "FIR benchmark scenario was not recorded")
require(benchmark?.results.first?.callbackCount == 15,
        "FIR benchmark callback count changed")
require(benchmark?.results.first?.processedPartitionCount == 15,
        "FIR benchmark partition count changed")

let longRunValidation = FIRLongRunValidation.run(
    simulatedDurationSeconds: 0.02,
    sampleRate: 48_000,
    tapCount: 1_024,
    partitionSize: 64
)
require(longRunValidation?.passed == true,
        "partitioned FIR changed output across callback segmentation")
require(longRunValidation?.fixedBlockCount == 15,
        "long-run FIR fixed callback block count changed")
require(longRunValidation?.irregularBlockCount == 15,
        "long-run FIR irregular callback block count changed")

let activationSpeakers = [
    PhysicalSpeaker(
        id: .init(rawValue: "activation-left"),
        name: "Activation Left",
        endpointBinding: .init(deviceUID: "validation-device", channel: 1),
        role: .frontLeft
    ),
    PhysicalSpeaker(
        id: .init(rawValue: "activation-right"),
        name: "Activation Right",
        endpointBinding: .init(deviceUID: "validation-device", channel: 2),
        role: .frontRight
    )
]
let activationPlan = FIRBankPlanner.makePlan(
    speakers: activationSpeakers,
    filters: [],
    sampleRate: 48_000,
    maximumTapCount: 128,
    partitionSize: 32
)
let activationReport = FIRBankActivationValidator.validate(
    plan: activationPlan,
    validatedAssets: [:]
)
require(activationReport?.passed == true,
        "FIR bank activation admission test failed")
require(activationReport?.laneCount == 2,
        "FIR bank activation lane topology changed")
require(activationReport?.latencySamples == 32,
        "FIR bank activation latency changed")
require(activationReport?.maximumSegmentationResidual == 0,
        "FIR bank wet ramp depends on callback segmentation")
require((activationReport?.maximumCorrectionGainResidual ?? 1) < 1e-6,
        "FIR bank correction gain did not match the impulse reference")

let bankCostReport = FIRBankRealtimeCostBenchmark.run(
    sampleRate: 48_000,
    callbackFrames: 32,
    laneCount: 2,
    simulatedDurationSeconds: 0.01,
    tapCount: 128,
    partitionSize: 32
)
require(bankCostReport?.results.count == FIRBankRealtimeCostMode.allCases.count,
        "FIR bank cost benchmark did not isolate every mode")
require(bankCostReport?.parallelCorrectionIncrementPercent != nil,
        "FIR bank parallel correction delta is missing")
require(bankCostReport?.peakEstimatorIncrementPercent != nil,
        "FIR bank peak estimator delta is missing")
for result in bankCostReport?.results ?? [] {
    require(result.averageMicroseconds >= 0, "negative FIR bank callback cost")
    require(result.p50Microseconds <= result.p95Microseconds,
            "FIR bank P50/P95 ordering is invalid")
    require(result.p95Microseconds <= result.p99Microseconds,
            "FIR bank P95/P99 ordering is invalid")
    require(result.p99Microseconds <= result.maximumMicroseconds,
            "FIR bank P99/max ordering is invalid")
}

let complexMACAB = FIRComplexMACABBenchmark.run(
    sampleRate: 48_000,
    callbackFrames: 32,
    simulatedDurationSeconds: 0.02,
    tapCount: 128,
    partitionSize: 32
)
require(complexMACAB?.numericalTolerancePassed == true,
        "scalar/vDSP complex MAC numerical A/B failed")
require((complexMACAB?.maximumResidual ?? 1) < 1e-5,
        "scalar/vDSP complex MAC maximum residual is too large")
require((complexMACAB?.callbackCount ?? 0) >= 32,
        "scalar/vDSP complex MAC A/B sample count is too small")
require((complexMACAB?.scalar.p50Microseconds ?? -1) >= 0,
        "scalar complex MAC timing is invalid")
require((complexMACAB?.vdsp.p50Microseconds ?? -1) >= 0,
        "vDSP complex MAC timing is invalid")

let matrixMixBenchmark = MatrixMixMicrobenchmark.run(
    sampleRate: 48_000,
    callbackFrames: 32,
    inputChannelCount: 2,
    outputChannelCount: 2,
    actualGains: [1, 0, 0.25, 0.75],
    simulatedDurationSeconds: 0.001
)
require(matrixMixBenchmark?.scenarios.count == 4,
        "matrix microbenchmark scenario map is incomplete")
for scenario in matrixMixBenchmark?.scenarios ?? [] {
    require(scenario.timings.count == MatrixMixMicrobenchmarkBackend.allCases.count,
            "matrix microbenchmark backend timing is incomplete")
    require(scenario.numericalTolerancePassed,
            "matrix microbenchmark numerical null failed")
    require(scenario.fastestP99Backend != nil,
            "matrix microbenchmark did not rank valid backends")
}

let evidenceDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent("amr-admission-\(UUID().uuidString)", isDirectory: true)
let shadowSnapshot = FIRShadowIOProcProbeSnapshot(
    state: .complete,
    backend: .scalar,
    targetCallbackCount: 4,
    completedCallbackCount: 4,
    deadlineMissCount: 0,
    nonFiniteSampleCount: 0,
    frameCapacityExceededCount: 0,
    lastFrameCount: 32,
    sampleRate: 48_000,
    probeDurationsNanoseconds: [10_000, 11_000, 12_000, 13_000],
    fullCallbackDurationsNanoseconds: [20_000, 21_000, 22_000, 23_000]
)
let evidenceStore = FIRAdmissionEvidenceStore(directoryURL: evidenceDirectory)
let savedEvidence = try evidenceStore.makeAndSave(
    snapshot: shadowSnapshot,
    appVersion: "test",
    appBuild: "1",
    outputDeviceUIDs: ["validation-device"],
    offlineAB: complexMACAB,
    offlineBankCost: bankCostReport
)
require(savedEvidence.evidence.admitted,
        "valid offline plus shadow admission was not admitted")
require(savedEvidence.evidence.schemaVersion == 11,
        "AUHAL boundary instrumentation did not invalidate older admission evidence")
require(evidenceStore.verify(savedEvidence.evidence),
        "admission evidence integrity verification failed")
require(FileManager.default.fileExists(atPath: savedEvidence.fileURL.path),
        "admission evidence was not persisted")
var tamperedEvidence = savedEvidence.evidence
tamperedEvidence.probeP99Microseconds += 1
require(!evidenceStore.verify(tamperedEvidence),
        "tampered admission evidence passed integrity verification")
let validationDevice = AudioDeviceDescriptor(
    id: 1,
    uid: "validation-device",
    name: "Validation Output",
    manufacturer: "Tests",
    inputChannelCount: 0,
    outputChannelCount: 2,
    nominalSampleRate: 48_000,
    availableSampleRates: [.init(minimum: 48_000, maximum: 48_000)],
    isDefaultInput: false,
    isDefaultOutput: true
)
let playbackConfiguration = RouterConfiguration(
    selectedInputDeviceUIDs: ["test-input"],
    selectedOutputDeviceUIDs: ["validation-device"],
    sampleRate: 48_000,
    bufferFrameSize: 32,
    matrixInputCount: 1,
    matrixOutputCount: 2,
    matrixGains: [1, 1]
)
let playbackDeployment = try FIRPlaybackDeploymentBuilder.build(
    plan: activationPlan,
    validatedAssets: [:],
    evidence: savedEvidence.evidence,
    configuration: playbackConfiguration,
    devices: [validationDevice],
    evidenceStore: evidenceStore
)
require(playbackDeployment.lanes.count == 2,
        "admitted playback deployment lost a FIR lane")
require(playbackDeployment.lanes.map(\.logicalOutputIndex) == [0, 1],
        "playback deployment endpoint mapping changed")
// An AUHAL slice can be larger than the buffer requested from the device.
var largerCallback = shadowSnapshot
largerCallback.firstFrameCount = 64
largerCallback.lastFrameCount = 64
var largerCallbackAB = complexMACAB!
largerCallbackAB.callbackFrames = 64
var largerCallbackCost = bankCostReport!
largerCallbackCost.callbackFrames = 64
let splitSizeEvidence = try evidenceStore.makeAndSave(
    snapshot: largerCallback, appVersion: "test", appBuild: "1",
    outputDeviceUIDs: ["validation-device"], offlineAB: largerCallbackAB,
    offlineBankCost: largerCallbackCost, requestedBufferFrames: 32
).evidence
require(splitSizeEvidence.admitted, "matching 64-frame tests with a 32-frame request were rejected")
let splitDeployment = try FIRPlaybackDeploymentBuilder.build(
    plan: activationPlan, validatedAssets: [:], evidence: splitSizeEvidence,
    configuration: playbackConfiguration, devices: [validationDevice], evidenceStore: evidenceStore
)
require(splitDeployment.qualifiedCallbackFrames == 64 && splitDeployment.bufferFrames == 32,
        "deployment conflated the requested buffer with the observed callback")
let restoredSplitSize = evidenceStore.latestCompatible(
    sampleRate: 48_000, callbackFrames: 32, outputDeviceUIDs: ["validation-device"],
    laneCount: activationPlan.lanes.count, tapCount: activationPlan.maximumTapCount,
    partitionSize: activationPlan.partitionSize, observedCallbackFrames: 64
)
require(restoredSplitSize?.evidence.id == splitSizeEvidence.id,
        "cache did not restore evidence with matching requested and actual frames")
let wrongLiveSize = evidenceStore.latestCompatible(
    sampleRate: 48_000, callbackFrames: 32, outputDeviceUIDs: ["validation-device"],
    laneCount: activationPlan.lanes.count, tapCount: activationPlan.maximumTapCount,
    partitionSize: activationPlan.partitionSize, observedCallbackFrames: 128
)
require(wrongLiveSize == nil, "cache accepted a different live callback size")
require(!FIRAdmissionEvidenceStore.admissionFailures(
    snapshot: largerCallback, offlineAB: complexMACAB, offlineBankCost: bankCostReport
).isEmpty, "offline reports measured at the requested size passed against a larger callback")

var smallerBankCost = bankCostReport!
smallerBankCost.laneCount = 1
let smallerWorkloadEvidence = try evidenceStore.makeAndSave(
    snapshot: shadowSnapshot,
    appVersion: "test",
    appBuild: "1",
    outputDeviceUIDs: ["validation-device"],
    offlineAB: complexMACAB,
    offlineBankCost: smallerBankCost
).evidence
require(smallerWorkloadEvidence.admitted,
        "independently valid smaller workload evidence was not admitted")
do {
    _ = try FIRPlaybackDeploymentBuilder.build(
        plan: activationPlan,
        validatedAssets: [:],
        evidence: smallerWorkloadEvidence,
        configuration: playbackConfiguration,
        devices: [validationDevice],
        evidenceStore: evidenceStore
    )
    require(false, "evidence for a smaller playback workload was accepted")
} catch let error as FIRPlaybackDeploymentError {
    require(error == .evidenceWorkloadMismatch,
            "smaller workload evidence failed for the wrong reason")
}
let soakStartingOutput = AudioOutputRuntimeDiagnostics(
    sampleRate: 48_000,
    callbackCount: 100,
    renderedFrameCount: 3_200,
    deadlineMissCount: 2,
    lastFrameCount: 32,
    lastCallbackNanoseconds: 20_000,
    peakCallbackNanoseconds: 30_000,
    totalCallbackNanoseconds: 2_000_000,
    lastDeadlineUtilizationPPM: 30_000,
    peakDeadlineUtilizationPPM: 45_000,
    processorOverloadMonitoringAvailable: true
)
let soakEndingOutput = AudioOutputRuntimeDiagnostics(
    sampleRate: 48_000,
    callbackCount: 200,
    renderedFrameCount: 6_400,
    deadlineMissCount: 2,
    lastFrameCount: 32,
    lastCallbackNanoseconds: 22_000,
    peakCallbackNanoseconds: 35_000,
    totalCallbackNanoseconds: 4_100_000,
    lastDeadlineUtilizationPPM: 33_000,
    peakDeadlineUtilizationPPM: 52_000,
    processorOverloadMonitoringAvailable: true,
    lastCallbackIntervalDeviationNanoseconds: 4_000
)
let soakFIR = FIRPlaybackRuntimeDiagnostics(
    installed: true,
    laneCount: 2,
    latencySamples: 32,
    currentWetMix: 1,
    targetWetMix: 1,
    automaticDryFallbackCount: 3,
    overloadSampleCount: 5,
    nonFiniteSampleCount: 1
)
let soakInput = FIRPlaybackSoakEvaluationInput(
    deploymentID: playbackDeployment.id,
    admissionEvidenceChecksum: playbackDeployment.evidenceChecksum,
    sampleRate: 48_000,
    bufferFrames: 32,
    outputDeviceUIDs: ["validation-device"],
    laneCount: 2,
    correctionLaneCount: 1,
    requestedDurationSeconds: 1,
    observedDurationSeconds: 1.01,
    startingOutput: soakStartingOutput,
    endingOutput: soakEndingOutput,
    startingFIR: soakFIR,
    endingFIR: soakFIR,
    polledDeadlineUtilizationPercent: [3, 7, 5, 9, 4],
    remainedInstalledAndWet: true,
    polledCallbackIntervalDeviationNanoseconds: [1_000, 4_000, 2_000],
    polledStageTimingSamples: [
        .init(
            inputNanoseconds: 10_000,
            matrixNanoseconds: 20_000,
            firNanoseconds: 30_000,
            primaryCopyNanoseconds: 4_000,
            shadowNanoseconds: 5_000,
            secondaryNanoseconds: 6_000
        )
    ]
)
let soakStore = FIRPlaybackSoakEvidenceStore(directoryURL: evidenceDirectory)
let savedSoak = try soakStore.makeAndSave(
    input: soakInput,
    appVersion: "test",
    appBuild: "1"
)
require(savedSoak.evidence.admitted, "valid playback soak evidence was rejected")
require(savedSoak.evidence.schemaVersion == 11,
        "AUHAL boundary instrumentation did not invalidate older soak evidence")
require(savedSoak.evidence.callbackCount == 100,
        "playback soak did not subtract baseline callback counters")
require(savedSoak.evidence.deadlineMissCount == 0,
        "playback soak reported historical deadline misses as new")
require(savedSoak.evidence.polledP99FIRStageMicroseconds == 30,
        "playback soak lost polled FIR stage timing")
require(soakStore.verify(savedSoak.evidence),
        "playback soak evidence integrity verification failed")
var tamperedSoak = savedSoak.evidence
tamperedSoak.callbackCount += 1
require(!soakStore.verify(tamperedSoak),
        "tampered playback soak evidence passed integrity verification")
var changedBankSoakInput = soakInput
changedBankSoakInput.endingHotSwap = .init(
    state: .stable,
    generation: 1,
    completedSwapCount: 1
)
let changedBankSoakEvidence = FIRPlaybackSoakEvidenceStore.evaluate(
    input: changedBankSoakInput,
    appVersion: "test",
    appBuild: "1"
)
require(!changedBankSoakEvidence.admitted,
        "playback soak admitted a bank generation change")
require(changedBankSoakEvidence.completedHotSwapCount == 1,
        "playback soak did not preserve the hot-swap counter delta")
var highUtilizationInput = soakInput
highUtilizationInput.polledDeadlineUtilizationPercent = [81]
let highUtilizationEvidence = FIRPlaybackSoakEvidenceStore.evaluate(
    input: highUtilizationInput,
    appVersion: "test",
    appBuild: "1"
)
require(!highUtilizationEvidence.admitted,
        "playback soak admitted P99 above the 80% limit")
require(highUtilizationEvidence.failureReason?.contains("80%") == true,
        "playback soak did not explain its P99 rejection")
var allDeltaSoakInput = soakInput
allDeltaSoakInput.correctionLaneCount = 0
let allDeltaSoakEvidence = FIRPlaybackSoakEvidenceStore.evaluate(
    input: allDeltaSoakInput,
    appVersion: "test",
    appBuild: "1"
)
require(!allDeltaSoakEvidence.admitted,
        "all-delta playback soak incorrectly closed the FIR exit gate")
require(allDeltaSoakEvidence.failureReason?.contains("correction lane") == true,
        "all-delta soak rejection was not explained")
var protectedSoakInput = soakInput
protectedSoakInput.endingFIR.protectionFallbackCount = 1
let protectedSoakEvidence = FIRPlaybackSoakEvidenceStore.evaluate(
    input: protectedSoakInput,
    appVersion: "test",
    appBuild: "1"
)
require(!protectedSoakEvidence.admitted
            && protectedSoakEvidence.protectionFallbackCount == 1,
        "playback soak admitted or lost a same-callback FIR protection event")
var interSampleSoakInput = soakInput
interSampleSoakInput.endingFIR.estimatedInterSampleOverloadCount = 2
let interSampleSoakEvidence = FIRPlaybackSoakEvidenceStore.evaluate(
    input: interSampleSoakInput,
    appVersion: "test",
    appBuild: "1"
)
require(!interSampleSoakEvidence.admitted
            && interSampleSoakEvidence.estimatedInterSampleOverloadCount == 2,
        "playback soak admitted or lost estimated inter-sample overloads")
var missedDeadlineInput = soakInput
missedDeadlineInput.endingOutput = AudioOutputRuntimeDiagnostics(
    sampleRate: 48_000,
    callbackCount: 200,
    renderedFrameCount: 6_400,
    deadlineMissCount: 3,
    lastFrameCount: 32,
    lastCallbackNanoseconds: 22_000,
    peakCallbackNanoseconds: 35_000,
    totalCallbackNanoseconds: 4_100_000,
    lastDeadlineUtilizationPPM: 33_000,
    peakDeadlineUtilizationPPM: 52_000,
    processorOverloadMonitoringAvailable: true
)
missedDeadlineInput.deadlineMissEvents = [
    .init(
        sequence: 3,
        callbackIndex: 150,
        callbackOffsetFromSoakStart: 50,
        callbackNanoseconds: 800_000,
        deadlineNanoseconds: 666_667,
        utilizationPercent: 120,
        inputStageNanoseconds: 50_000,
        matrixStageNanoseconds: 80_000,
        firStageNanoseconds: 500_000,
        primaryCopyStageNanoseconds: 20_000,
        shadowStageNanoseconds: 10_000,
        secondaryStageNanoseconds: 30_000
    )
]
let missedDeadlineEvidence = FIRPlaybackSoakEvidenceStore.evaluate(
    input: missedDeadlineInput,
    appVersion: "test",
    appBuild: "1"
)
require(!missedDeadlineEvidence.admitted,
        "playback soak admitted a new deadline miss")
require(missedDeadlineEvidence.retainedDeadlineMissEventCount == 1,
        "playback soak lost exact deadline miss events")
require(missedDeadlineEvidence.maximumRetainedConsecutiveDeadlineMisses == 1,
        "playback soak consecutive miss classification is invalid")
require(missedDeadlineEvidence.deadlineMissEvents.first?.dominantStage == "FIR + Trim",
        "playback soak lost deadline miss stage attribution")
var hardOverloadInput = soakInput
hardOverloadInput.endingOutput = AudioOutputRuntimeDiagnostics(
    sampleRate: 48_000,
    callbackCount: 200,
    renderedFrameCount: 6_400,
    deadlineMissCount: 2,
    lastFrameCount: 32,
    lastCallbackNanoseconds: 22_000,
    peakCallbackNanoseconds: 35_000,
    totalCallbackNanoseconds: 4_100_000,
    lastDeadlineUtilizationPPM: 33_000,
    peakDeadlineUtilizationPPM: 52_000,
    processorOverloadCount: 1,
    processorOverloadMonitoringAvailable: true
)
let hardOverloadEvidence = FIRPlaybackSoakEvidenceStore.evaluate(
    input: hardOverloadInput,
    appVersion: "test",
    appBuild: "1"
)
require(!hardOverloadEvidence.admitted,
        "playback soak admitted a Core Audio processor overload")
require(hardOverloadEvidence.processorOverloadCount == 1,
        "playback soak lost Core Audio processor overload count")

let rawAssetURL = evidenceDirectory.appendingPathComponent("fixture.amrraw")
let rawFixture: [Float] = [0, 0.25, -0.5, 1]
let writtenRaw = try RawMeasurementAssetCodec.write(
    samples: rawFixture,
    sampleRate: 96_000,
    kind: .rawMicrophoneCapture,
    to: rawAssetURL
)
let readRaw = try RawMeasurementAssetCodec.read(from: rawAssetURL)
require(readRaw.kind == .rawMicrophoneCapture,
        "raw measurement asset lost its kind")
require(readRaw.sampleRate == 96_000 && readRaw.samples == rawFixture,
        "raw measurement asset Float32 round trip failed")
require(readRaw.checksum == writtenRaw.checksum,
        "raw measurement asset checksum changed after round trip")

let qualityRate = 48_000.0
let qualityExcitation = SweepMeasurementConfiguration(
    sampleRate: qualityRate,
    durationSeconds: 1,
    preRollSeconds: 0.1,
    tailSeconds: 0.1
).excitation()
let qualityPreRoll = Int(qualityRate * 0.1)
var qualityCapture = Array(repeating: Float(0.000_1), count: qualityPreRoll)
qualityCapture.append(contentsOf: qualityExcitation.map { $0 * 0.5 })
qualityCapture.append(contentsOf: repeatElement(0, count: Int(qualityRate * 0.1)))
let qualityResult = try SweepMeasurementAnalyzer.analyze(
    excitation: qualityExcitation,
    capture: qualityCapture,
    preRollFrames: qualityPreRoll,
    sampleRate: qualityRate,
    lowFrequencyRole: false
)
require(qualityResult.quality.clippedSampleCount == 0,
        "ESS quality reported false clipping")
require(qualityResult.quality.signalToNoiseDB > 20,
        "ESS quality SNR calculation rejected a clean fixture")

let driftDelayFrames = 240
let driftTailFrames = 2_400
let driftExcitation = SweepMeasurementConfiguration(
    sampleRate: qualityRate,
    durationSeconds: 4,
    preRollSeconds: 0.1,
    tailSeconds: 0.1
).excitation()
func continuousDriftSweepSample(referencePosition: Double) -> Float {
    let count = driftExcitation.count
    guard referencePosition >= 0, referencePosition <= Double(count - 1) else { return 0 }
    let duration = 4.0
    let lower = 20.0
    let upper = min(20_000.0, qualityRate * 0.45)
    let logRatio = log(upper / lower)
    let phaseScale = 2 * Double.pi * lower * duration / logRatio
    let time = referencePosition / qualityRate
    let phase = phaseScale * (exp(time * logRatio / duration) - 1)
    let fadeFrames = Double(max(1, min(count / 4, Int(0.025 * qualityRate))))
    let fadeIn = min(1, referencePosition / fadeFrames)
    let fadeOut = min(1, (Double(count - 1) - referencePosition) / fadeFrames)
    let envelope = sin(Double.pi * 0.5 * min(fadeIn, fadeOut))
    let amplitude = pow(10, -30.0 / 20)
    return Float(amplitude * envelope * envelope * sin(phase))
}
func clockDriftCapture(partsPerMillion: Double) -> [Float] {
    let scale = 1 + partsPerMillion / 1_000_000
    let signalFrames = Int((Double(driftExcitation.count) * scale).rounded())
    var capture = Array(
        repeating: Float.zero,
        count: qualityPreRoll + driftDelayFrames + signalFrames + driftTailFrames
    )
    for captureOffset in 0..<signalFrames {
        let referencePosition = Double(captureOffset) / scale
        capture[qualityPreRoll + driftDelayFrames + captureOffset] =
            continuousDriftSweepSample(referencePosition: referencePosition)
    }
    return capture
}

func clockDriftFixture(partsPerMillion: Double) throws -> ESSClockDriftEstimate {
    try ESSClockDriftEstimator.estimate(
        excitation: driftExcitation,
        capture: clockDriftCapture(partsPerMillion: partsPerMillion),
        preRollFrames: qualityPreRoll,
        sampleRate: qualityRate,
        approximateArrivalMilliseconds: Double(driftDelayFrames) / qualityRate * 1_000
    )
}

for expectedPPM in [150.0, -180.0, 0.0] {
    let driftEstimate = try clockDriftFixture(partsPerMillion: expectedPPM)
    require(driftEstimate.reliable,
            "known \(expectedPPM) ppm clock-drift fixture was classified unreliable")
    require(abs(driftEstimate.estimatedPartsPerMillion - expectedPPM) < 15,
            "known \(expectedPPM) ppm clock drift estimate is outside tolerance")
    require(driftEstimate.medianAbsoluteCorrelation > 0.9,
            "known clock drift fixture did not retain strong correlation")
    require(driftEstimate.residualRMSMicroseconds < 10,
            "known clock drift fixture left excessive timing residual")
}

let correctionInput = clockDriftCapture(partsPerMillion: 150)
let correctionEstimate = try ESSClockDriftEstimator.estimate(
    excitation: driftExcitation,
    capture: correctionInput,
    preRollFrames: qualityPreRoll,
    sampleRate: qualityRate,
    approximateArrivalMilliseconds: Double(driftDelayFrames) / qualityRate * 1_000
)
var exactCorrectionEstimate = correctionEstimate
exactCorrectionEstimate.estimatedPartsPerMillion = 150
exactCorrectionEstimate.interceptDelaySamples = Double(driftDelayFrames)
let correctedCapture = try ESSClockDriftCorrector.correctedCapture(
    correctionInput,
    preRollFrames: qualityPreRoll,
    sampleRate: qualityRate,
    estimate: exactCorrectionEstimate
)
let correctedSweepStart = qualityPreRoll + driftDelayFrames
let correctedSweepRMS = sqrt((0..<driftExcitation.count).reduce(0.0) { sum, index in
    let difference = Double(correctedCapture[correctedSweepStart + index]
        - driftExcitation[index])
    return sum + difference * difference
} / Double(driftExcitation.count))
require(correctedSweepRMS < 0.001,
        "clock-corrected sweep does not align with reference: RMS \(correctedSweepRMS), source ppm \(correctionEstimate.estimatedPartsPerMillion), intercept \(correctionEstimate.interceptDelaySamples)")

let synchronizedProgram = try ESSClockSyncPilot.makeProgram(
    sweep: driftExcitation,
    sampleRate: qualityRate
)
func synchronizedCapture(partsPerMillion: Double) -> [Float] {
    let scale = 1 + partsPerMillion / 1_000_000
    let signalFrames = Int((Double(synchronizedProgram.samples.count) * scale).rounded())
    var capture = Array(
        repeating: Float.zero,
        count: qualityPreRoll + driftDelayFrames + signalFrames + driftTailFrames
    )
    for captureOffset in 0..<signalFrames {
        let referencePosition = Double(captureOffset) / scale
        let lower = Int(floor(referencePosition))
        guard lower >= 0, lower + 1 < synchronizedProgram.samples.count else { continue }
        let fraction = Float(referencePosition - Double(lower))
        capture[qualityPreRoll + driftDelayFrames + captureOffset] =
            synchronizedProgram.samples[lower] * (1 - fraction)
            + synchronizedProgram.samples[lower + 1] * fraction
    }
    return capture
}

for expectedPPM in [420.0, -350.0, 0.0] {
    let pilotEstimate = try ESSClockSyncPilot.estimate(
        program: synchronizedProgram,
        capture: synchronizedCapture(partsPerMillion: expectedPPM),
        preRollFrames: qualityPreRoll,
        approximateArrivalMilliseconds: Double(driftDelayFrames) / qualityRate * 1_000
    )
    require(pilotEstimate.reliable,
            "clock-sync pilot \(expectedPPM) ppm fixture was classified unreliable")
    require(abs(pilotEstimate.estimatedPartsPerMillion - expectedPPM) < 3,
            "clock-sync pilot estimate is outside phase-grade tolerance: expected \(expectedPPM), estimated \(pilotEstimate.estimatedPartsPerMillion)")
    require(min(pilotEstimate.leadingAbsoluteCorrelation,
                pilotEstimate.trailingAbsoluteCorrelation) > 0.9,
            "clock-sync pilot correlation is unexpectedly weak")
}

let lowFrequencySweepBand = CalibrationChannelRole.lfe.measurementSweepBand(
    sampleRate: qualityRate
)
let lowFrequencySweep = SweepMeasurementConfiguration(
    sampleRate: qualityRate,
    durationSeconds: 4,
    startFrequencyHz: lowFrequencySweepBand.startFrequencyHz,
    endFrequencyHz: lowFrequencySweepBand.endFrequencyHz,
    levelDBFS: -30,
    preRollSeconds: 0.1,
    tailSeconds: 0.1
).excitation()
let lowFrequencyPilotProgram = try ESSClockSyncPilot.makeProgram(
    sweep: lowFrequencySweep,
    sampleRate: qualityRate,
    pilotBand: .lowFrequency,
    pilotLevelDBFS: -30
)
func lowPass120Hz(_ source: [Float], stageCount: Int = 4) -> [Float] {
    let alpha = Float(1 - exp(-2 * Double.pi * 120 / qualityRate))
    var result = source
    for _ in 0..<stageCount {
        var previous = Float.zero
        for index in result.indices {
            previous += alpha * (result[index] - previous)
            result[index] = previous
        }
    }
    return result
}
let lowPassedProgram = lowPass120Hz(lowFrequencyPilotProgram.samples)
var lowFrequencyPilotCapture = Array(
    repeating: Float.zero,
    count: qualityPreRoll + driftDelayFrames + lowPassedProgram.count + driftTailFrames
)
for index in lowPassedProgram.indices {
    lowFrequencyPilotCapture[qualityPreRoll + driftDelayFrames + index] = lowPassedProgram[index]
}
let lowFrequencyPilotEstimate = try ESSClockSyncPilot.estimate(
    program: lowFrequencyPilotProgram,
    capture: lowFrequencyPilotCapture,
    preRollFrames: qualityPreRoll,
    approximateArrivalMilliseconds: Double(driftDelayFrames) / qualityRate * 1_000
)
require(lowFrequencyPilotEstimate.reliable,
        "role-band pilot did not survive a four-pole 120 Hz low-pass path")
require(abs(lowFrequencyPilotEstimate.estimatedPartsPerMillion) < 5,
        "role-band pilot introduced a false clock-drift estimate")
require(min(lowFrequencyPilotEstimate.leadingAbsoluteCorrelation,
            lowFrequencyPilotEstimate.trailingAbsoluteCorrelation) >= 0.20,
        "role-band pilot correlation fell below the timing gate")
func lowFrequencyPilotCapture(partsPerMillion: Double) -> [Float] {
    let scale = 1 + partsPerMillion / 1_000_000
    let signalFrames = Int((Double(lowFrequencyPilotProgram.samples.count) * scale).rounded())
    var rateShifted = Array(repeating: Float.zero, count: signalFrames)
    for captureOffset in 0..<signalFrames {
        let referencePosition = Double(captureOffset) / scale
        let lower = Int(floor(referencePosition))
        guard lower >= 0,
              lower + 1 < lowFrequencyPilotProgram.samples.count else { continue }
        let fraction = Float(referencePosition - Double(lower))
        rateShifted[captureOffset] = lowFrequencyPilotProgram.samples[lower] * (1 - fraction)
            + lowFrequencyPilotProgram.samples[lower + 1] * fraction
    }
    let filtered = lowPass120Hz(rateShifted)
    var capture = Array(
        repeating: Float.zero,
        count: qualityPreRoll + driftDelayFrames + filtered.count + driftTailFrames
    )
    for index in filtered.indices {
        capture[qualityPreRoll + driftDelayFrames + index] = filtered[index]
    }
    return capture
}
let lowFrequencyDriftEstimate = try ESSClockSyncPilot.estimate(
    program: lowFrequencyPilotProgram,
    capture: lowFrequencyPilotCapture(partsPerMillion: 420),
    preRollFrames: qualityPreRoll,
    approximateArrivalMilliseconds: Double(driftDelayFrames) / qualityRate * 1_000
)
require(lowFrequencyDriftEstimate.reliable,
        "role-band pilot rejected a valid low-passed clock-drift capture")
require(abs(lowFrequencyDriftEstimate.estimatedPartsPerMillion - 420) < 15,
        "role-band pilot clock-drift estimate exceeded low-frequency tolerance")

var noiseState = UInt32(0x1234_5678)
var colouredPilotNoise = (0..<lowFrequencyPilotProgram.pilot.count).map { _ -> Float in
    noiseState = 1_664_525 &* noiseState &+ 1_013_904_223
    return Float(Double(noiseState) / Double(UInt32.max) * 2 - 1)
}
colouredPilotNoise = lowPass120Hz(colouredPilotNoise, stageCount: 4)
let colouredPilotPeak = colouredPilotNoise.map { abs($0) }.max() ?? 1
for index in colouredPilotNoise.indices {
    let hann = 0.5 - 0.5 * cos(
        2 * Double.pi * Double(index) / Double(max(1, colouredPilotNoise.count - 1))
    )
    colouredPilotNoise[index] *= Float(0.03 * hann) / max(1.0e-9, colouredPilotPeak)
}
var resonantLowFrequencyProgram = lowFrequencyPilotProgram.samples
for range in [
    lowFrequencyPilotProgram.leadingPilotRange,
    lowFrequencyPilotProgram.trailingPilotRange
] {
    for offset in 0..<range.count {
        resonantLowFrequencyProgram[range.lowerBound + offset]
            = colouredPilotNoise[offset]
    }
}
var resonantPilotCapture = Array(
    repeating: Float.zero,
    count: qualityPreRoll + driftDelayFrames
        + resonantLowFrequencyProgram.count + driftTailFrames
)
for index in resonantLowFrequencyProgram.indices {
    resonantPilotCapture[qualityPreRoll + driftDelayFrames + index]
        = resonantLowFrequencyProgram[index]
}
let capturedTemplateEstimate = try ESSClockSyncPilot.estimate(
    program: lowFrequencyPilotProgram,
    capture: resonantPilotCapture,
    preRollFrames: qualityPreRoll,
    approximateArrivalMilliseconds: Double(driftDelayFrames) / qualityRate * 1_000
)
require(capturedTemplateEstimate.usedCapturedTemplate,
        "strongly coloured low-frequency path did not select captured-template fallback: generated \(capturedTemplateEstimate.leadingAbsoluteCorrelation) / \(capturedTemplateEstimate.trailingAbsoluteCorrelation)")
require(capturedTemplateEstimate.reliable
            && (capturedTemplateEstimate.capturedTemplateSignalToNoiseDB ?? 0) >= 10,
        "captured-template pilot did not admit a repeated resonant response")
require(abs(capturedTemplateEstimate.estimatedPartsPerMillion) < 5,
        "captured-template pilot introduced a false repeated-response drift")

let lowFrequencyReferenceSeparation = lowFrequencyPilotProgram.trailingPilotRange.lowerBound
    - lowFrequencyPilotProgram.leadingPilotRange.lowerBound
let requestedPilotSearchFrames = Int((0.030 * qualityRate).rounded())
let boundedPilotSearchFrames = ESSClockSyncPilot.capturedTemplateSearchFrameCount(
    referenceSeparationFrames: lowFrequencyReferenceSeparation,
    requestedSearchFrames: requestedPilotSearchFrames
)
require(boundedPilotSearchFrames < requestedPilotSearchFrames,
        "captured-template search was not bounded by the reliable clock-drift window")
require(Double(boundedPilotSearchFrames) / qualityRate < 0.012,
        "captured-template search can reach the adjacent low-frequency cycle")

let adjacentCycleFrames = Int((qualityRate / 59).rounded())
var cycleSlippedPilotCapture = resonantPilotCapture
let recordedTrailingStart = qualityPreRoll + driftDelayFrames
    + lowFrequencyPilotProgram.trailingPilotRange.lowerBound
for offset in 0..<colouredPilotNoise.count {
    cycleSlippedPilotCapture[recordedTrailingStart + offset] = 0
    cycleSlippedPilotCapture[recordedTrailingStart + adjacentCycleFrames + offset]
        = colouredPilotNoise[offset]
}
let cycleSlippedPilotEstimate = try ESSClockSyncPilot.estimate(
    program: lowFrequencyPilotProgram,
    capture: cycleSlippedPilotCapture,
    preRollFrames: qualityPreRoll,
    approximateArrivalMilliseconds: Double(driftDelayFrames) / qualityRate * 1_000
)
require(!cycleSlippedPilotEstimate.usedCapturedTemplate,
        "captured-template matching locked to an adjacent 59 Hz cycle")
require(!cycleSlippedPilotEstimate.reliable,
        "adjacent-cycle pilot shift was incorrectly admitted as clock drift")

let sharedAcousticOffsetFrames = Int((0.028 * qualityRate).rounded())
var sharedOffsetPilotCapture = resonantPilotCapture
let recordedLeadingStart = qualityPreRoll + driftDelayFrames
    + lowFrequencyPilotProgram.leadingPilotRange.lowerBound
for offset in 0..<colouredPilotNoise.count {
    sharedOffsetPilotCapture[recordedLeadingStart + offset] = 0
    sharedOffsetPilotCapture[recordedTrailingStart + offset] = 0
}
for offset in 0..<colouredPilotNoise.count {
    sharedOffsetPilotCapture[recordedLeadingStart + sharedAcousticOffsetFrames + offset]
        = colouredPilotNoise[offset]
    sharedOffsetPilotCapture[recordedTrailingStart + sharedAcousticOffsetFrames + offset]
        = colouredPilotNoise[offset]
}
let sharedOffsetPilotEstimate = try ESSClockSyncPilot.estimate(
    program: lowFrequencyPilotProgram,
    capture: sharedOffsetPilotCapture,
    preRollFrames: qualityPreRoll,
    approximateArrivalMilliseconds: Double(driftDelayFrames) / qualityRate * 1_000
)
require(sharedOffsetPilotEstimate.usedCapturedTemplate,
        "captured-template matching did not follow a shared 28 ms acoustic lobe offset")
require(sharedOffsetPilotEstimate.reliable
            && abs(sharedOffsetPilotEstimate.estimatedPartsPerMillion) < 5,
        "shared acoustic/group delay was incorrectly reported as clock drift")

var noiseOnlyState = UInt32(0xCAFE_BABE)
var noiseOnlyCapture = resonantPilotCapture.map { _ -> Float in
    noiseOnlyState = 1_664_525 &* noiseOnlyState &+ 1_013_904_223
    return Float((Double(noiseOnlyState) / Double(UInt32.max) * 2 - 1) * 0.002)
}
let noiseOnlyPilotEstimate = try ESSClockSyncPilot.estimate(
    program: lowFrequencyPilotProgram,
    capture: noiseOnlyCapture,
    preRollFrames: qualityPreRoll,
    approximateArrivalMilliseconds: Double(driftDelayFrames) / qualityRate * 1_000
)
require(!noiseOnlyPilotEstimate.reliable,
        "captured-template fallback admitted a noise-only low-frequency capture")
require((noiseOnlyPilotEstimate.capturedTemplateSignalToNoiseDB ?? 100) < 10,
        "noise-only capture incorrectly satisfied the captured-template SNR gate")

let rawSessionStore = CalibrationConfigurationStore(
    fileURL: evidenceDirectory.appendingPathComponent("raw-session-calibration.json"),
    assetsDirectoryURL: evidenceDirectory.appendingPathComponent("raw-session-assets")
)
let rawSessionAssets = try rawSessionStore.writeRawMeasurementAssets(
    excitation: qualityExcitation,
    capture: qualityCapture,
    impulse: qualityResult.rawImpulseResponse,
    sampleRate: qualityRate,
    impulseSampleRate: qualityResult.rawImpulseSampleRate,
    displayStem: "offline-reanalysis-fixture",
    endpointID: "fixture-device#1@48000"
)
let rawSession = MeasurementProvenance(
    physicalSpeakerID: .init(rawValue: "fixture-speaker"),
    endpointBinding: .init(deviceUID: "fixture-device", channel: 1),
    measurementPositionID: .init(rawValue: "fixture-position"),
    sampleRate: qualityRate,
    microphoneInputDeviceUID: "fixture-microphone",
    microphoneCalibrationAssetID: UUID(),
    microphoneOrientation: .onAxis,
    analyzerVersion: "raw-ess-1",
    rawAssetIDs: rawSessionAssets.map(\.id),
    sweepDurationSeconds: 1,
    sweepStartFrequencyHz: 20,
    sweepEndFrequencyHz: 20_000,
    sweepLevelDBFS: -30,
    preRollFrames: qualityPreRoll,
    tailFrames: Int(qualityRate * 0.1)
)
let reanalysis = try RawESSSessionReanalyzer.reanalyze(
    session: rawSession,
    assets: rawSessionAssets,
    assetsDirectoryURL: rawSessionStore.assetsDirectoryURL,
    microphoneCalibration: [
        .init(frequencyHz: 10, magnitudeDB: 0, phaseDegrees: 0),
        .init(frequencyHz: 24_000, magnitudeDB: 0, phaseDegrees: 0)
    ],
    lowFrequencyRole: false
)
require(reanalysis.passed && reanalysis.checksumValidatedAssetCount == 3,
        "valid raw ESS session failed offline reanalysis")
require(reanalysis.impulseMaximumResidual <= 1.0e-5,
        "offline reanalysis did not reproduce the stored impulse")
let pilotSessionCapture = synchronizedCapture(partsPerMillion: 420)
let pilotSessionResult = try SweepMeasurementAnalyzer.analyze(
    excitation: driftExcitation,
    capture: pilotSessionCapture,
    preRollFrames: qualityPreRoll + synchronizedProgram.sweepRange.lowerBound,
    sampleRate: qualityRate,
    lowFrequencyRole: false,
    qualityPreRollFrames: qualityPreRoll,
    qualitySignalStartFrames: qualityPreRoll + synchronizedProgram.sweepRange.lowerBound
)
let pilotSessionAssets = try rawSessionStore.writeRawMeasurementAssets(
    excitation: synchronizedProgram.samples,
    capture: pilotSessionCapture,
    impulse: pilotSessionResult.rawImpulseResponse,
    sampleRate: qualityRate,
    impulseSampleRate: pilotSessionResult.rawImpulseSampleRate,
    displayStem: "pilot-reanalysis-fixture",
    endpointID: "fixture-device#1@48000"
)
let pilotSession = MeasurementProvenance(
    physicalSpeakerID: .init(rawValue: "fixture-speaker"),
    endpointBinding: .init(deviceUID: "fixture-device", channel: 1),
    measurementPositionID: .init(rawValue: "fixture-position"),
    sampleRate: qualityRate,
    microphoneInputDeviceUID: "fixture-microphone",
    microphoneCalibrationAssetID: UUID(),
    microphoneOrientation: .onAxis,
    analyzerVersion: "raw-ess-2-pilot",
    rawAssetIDs: pilotSessionAssets.map(\.id),
    sweepDurationSeconds: 4,
    sweepStartFrequencyHz: 20,
    sweepEndFrequencyHz: 20_000,
    sweepLevelDBFS: -30,
    preRollFrames: qualityPreRoll,
    tailFrames: driftTailFrames,
    analysisSweepStartFrame: synchronizedProgram.sweepRange.lowerBound,
    analysisSweepFrameCount: synchronizedProgram.sweepRange.count,
    clockSyncPilotFrameCount: synchronizedProgram.pilot.count,
    clockSyncLeadingPilotStartFrame: synchronizedProgram.leadingPilotRange.lowerBound,
    clockSyncTrailingPilotStartFrame: synchronizedProgram.trailingPilotRange.lowerBound
)
let pilotReanalysis = try RawESSSessionReanalyzer.reanalyze(
    session: pilotSession,
    assets: pilotSessionAssets,
    assetsDirectoryURL: rawSessionStore.assetsDirectoryURL,
    microphoneCalibration: [
        .init(frequencyHz: 10, magnitudeDB: 0, phaseDegrees: 0),
        .init(frequencyHz: 24_000, magnitudeDB: 0, phaseDegrees: 0)
    ],
    lowFrequencyRole: false
)
require(pilotReanalysis.passed,
        "pilot raw ESS session failed deterministic offline reanalysis")
require(!pilotReanalysis.spatialMagnitudeResponse.isEmpty,
        "raw reanalysis lost unnormalized spatial magnitude data")
let attenuatedSpatialResult = try SweepMeasurementAnalyzer.analyze(
    excitation: driftExcitation,
    capture: pilotSessionCapture.map { $0 * 0.5 },
    preRollFrames: qualityPreRoll + synchronizedProgram.sweepRange.lowerBound,
    sampleRate: qualityRate,
    lowFrequencyRole: false,
    qualityPreRollFrames: qualityPreRoll,
    qualitySignalStartFrames: qualityPreRoll + synchronizedProgram.sweepRange.lowerBound
)
let transferDifferences = zip(pilotSessionResult.unnormalizedFrequencyResponse,
                              attenuatedSpatialResult.unnormalizedFrequencyResponse)
    .map { $1.magnitudeDB - $0.magnitudeDB }
require(!transferDifferences.isEmpty && transferDifferences.allSatisfy {
    abs($0 + 6.020599913) < 0.01
}, "spatial response erased the measured 6 dB level difference")
require(abs((pilotReanalysis.pilotClockDriftEstimate?.estimatedPartsPerMillion ?? 0) - 420) < 3,
        "pilot raw ESS reanalysis lost clock-rate evidence")
require(pilotReanalysis.clockDriftCorrection?.passed == true,
        "pilot-derived capture correction did not pass residual validation")
require(abs(pilotReanalysis.clockDriftCorrection?.residualPartsPerMillion ?? 100) <= 5,
        "pilot-derived capture correction retained excessive residual ppm")
require(pilotReanalysis.timingPhaseEligible,
        "validated pilot correction did not admit timing/phase analysis")
let transportOffsetFrames = 329
let transportOffsetCapture = Array(repeating: Float.zero, count: transportOffsetFrames)
    + pilotSessionCapture
let transportOffsetResult = try SweepMeasurementAnalyzer.analyze(
    excitation: driftExcitation,
    capture: transportOffsetCapture,
    preRollFrames: qualityPreRoll + synchronizedProgram.sweepRange.lowerBound,
    sampleRate: qualityRate,
    lowFrequencyRole: false,
    qualityPreRollFrames: qualityPreRoll,
    qualitySignalStartFrames: qualityPreRoll + synchronizedProgram.sweepRange.lowerBound
)
let transportOffsetAssets = try rawSessionStore.writeRawMeasurementAssets(
    excitation: synchronizedProgram.samples,
    capture: transportOffsetCapture,
    impulse: transportOffsetResult.rawImpulseResponse,
    sampleRate: qualityRate,
    impulseSampleRate: transportOffsetResult.rawImpulseSampleRate,
    displayStem: "pilot-transport-offset-fixture",
    endpointID: "fixture-device#1@48000"
)
var transportOffsetSession = pilotSession
transportOffsetSession.id = .init(rawValue: "pilot-transport-offset-session")
transportOffsetSession.rawAssetIDs = transportOffsetAssets.map(\.id)
let transportOffsetReanalysis = try RawESSSessionReanalyzer.reanalyze(
    session: transportOffsetSession,
    assets: transportOffsetAssets,
    assetsDirectoryURL: rawSessionStore.assetsDirectoryURL,
    microphoneCalibration: [
        .init(frequencyHz: 10, magnitudeDB: 0, phaseDegrees: 0),
        .init(frequencyHz: 24_000, magnitudeDB: 0, phaseDegrees: 0)
    ],
    lowFrequencyRole: false
)
let rawTransportShift = transportOffsetReanalysis.arrivalMilliseconds
    - pilotReanalysis.arrivalMilliseconds
let normalizedTransportShift = transportOffsetReanalysis.repeatabilityArrivalMilliseconds
    - pilotReanalysis.repeatabilityArrivalMilliseconds
require(abs(rawTransportShift - Double(transportOffsetFrames) * 1_000 / qualityRate) < 0.02,
        "transport-offset fixture did not shift raw arrival by the requested amount")
require(abs(normalizedTransportShift) < 0.02,
        "leading pilot did not remove a shared HAL transport offset: \(normalizedTransportShift) ms")

let multiPositionIDs = (0..<9).map {
    MeasurementPositionID(rawValue: "multi-position-\($0)")
}
let multiPositions = multiPositionIDs.enumerated().map { index, id in
    MeasurementPosition(
        id: id,
        name: index == 0 ? "MLP" : "P\(index + 1)",
        kind: index == 0 ? .mainListeningPosition : .secondary
    )
}
require(MultiPositionCapturePlanner.suggestedPositionIDs(
            preset: .one,
            positions: multiPositions
        ).count == 1
            && MultiPositionCapturePlanner.suggestedPositionIDs(
                preset: .five,
                positions: multiPositions
            ).count == 5
            && MultiPositionCapturePlanner.suggestedPositionIDs(
                preset: .nine,
                positions: multiPositions
            ).count == 9,
        "multi-position presets did not select 1/5/9 positions")

let multiSpeaker = PhysicalSpeaker(
    id: pilotSession.physicalSpeakerID,
    name: "Multi-position Fixture Speaker",
    endpointBinding: pilotSession.endpointBinding,
    role: .frontLeft
)
let multiSpeaker2 = PhysicalSpeaker(
    id: .init(rawValue: "fixture-speaker-right"),
    name: "Multi-position Fixture Speaker R",
    endpointBinding: .init(deviceUID: pilotSession.endpointBinding.deviceUID, channel: 2),
    role: .frontRight
)
let multiProfileID = UUID()
let multiCampaign = MultiPositionCaptureCampaign(
    profileID: multiProfileID,
    name: "Five-position fixture",
    preset: .five,
    physicalSpeakerIDs: [multiSpeaker.id, multiSpeaker2.id],
    measurementPositionIDs: Array(multiPositionIDs.prefix(5)),
    mainListeningPositionID: multiPositionIDs[0],
    sampleRate: pilotSession.sampleRate,
    microphoneInputDeviceUID: pilotSession.microphoneInputDeviceUID,
    microphoneCalibrationAssetID: pilotSession.microphoneCalibrationAssetID,
    microphoneOrientation: pilotSession.microphoneOrientation
)
let multiMicrophoneAsset = CalibrationAsset(
    id: pilotSession.microphoneCalibrationAssetID!,
    kind: .microphoneCalibration,
    displayName: "UMIK fixture",
    storedFilename: "umik-fixture.txt"
)
let secondEndpointID = CalibrationEndpointID(
    deviceUID: pilotSession.endpointBinding.deviceUID,
    channel: 2,
    sampleRate: pilotSession.sampleRate
).id
let secondSpeakerRawAssets = pilotSessionAssets.map { original in
    var copy = original
    copy.id = UUID()
    copy.endpointID = secondEndpointID
    return copy
}
var multiSessions: [MeasurementProvenance] = []
var multiReports: [MeasurementSessionID: RawESSReanalysisReport] = [:]
for (positionIndex, positionID) in multiCampaign.measurementPositionIDs.enumerated() {
    for (speakerIndex, speaker) in [multiSpeaker, multiSpeaker2].enumerated() {
        var capture = pilotSession
        capture.id = .init(rawValue: "multi-capture-\(positionIndex)-\(speakerIndex)")
        capture.physicalSpeakerID = speaker.id
        capture.endpointBinding = speaker.endpointBinding!
        capture.measurementPositionID = positionID
        capture.rawAssetIDs = speakerIndex == 0
            ? pilotSessionAssets.map(\.id) : secondSpeakerRawAssets.map(\.id)
        capture.createdAt = provenanceDate.addingTimeInterval(
            Double(positionIndex * 2 + speakerIndex)
        )
        multiSessions.append(capture)
        var report = pilotReanalysis
        report.sessionID = capture.id
        multiReports[capture.id] = report
    }
}
let multiAvailableAssets = Set(
    (pilotSessionAssets + secondSpeakerRawAssets).map(\.id)
)
let multiAssets = [multiMicrophoneAsset] + pilotSessionAssets + secondSpeakerRawAssets
let multiPlan = MultiPositionCapturePlanner.makePlan(
    campaign: multiCampaign,
    activeProfileID: multiProfileID,
    speakers: [multiSpeaker, multiSpeaker2],
    positions: multiPositions,
    sessions: multiSessions,
    calibrationAssets: multiAssets,
    availableRawAssetIDs: multiAvailableAssets,
    reanalysisReports: multiReports
)
var poorQualityReports = multiReports
var poorQualityReport = poorQualityReports[multiSessions[0].id]!
poorQualityReport.quality.signalToNoiseDB = 10
poorQualityReports[multiSessions[0].id] = poorQualityReport
let poorQualityPlan = MultiPositionCapturePlanner.makePlan(
    campaign: multiCampaign,
    activeProfileID: multiProfileID,
    speakers: [multiSpeaker, multiSpeaker2],
    positions: multiPositions,
    sessions: multiSessions,
    calibrationAssets: multiAssets,
    availableRawAssetIDs: multiAvailableAssets,
    reanalysisReports: poorQualityReports
)
require(!poorQualityPlan.analysisReady,
        "reproducible but low-SNR capture was admitted to spatial statistics")
require(multiPlan.configurationPassed
            && multiPlan.captureComplete
            && multiPlan.analysisReady
            && multiPlan.mlpTimingReady
            && multiPlan.expectedCaptureCount == 10,
        "complete five-position fixture did not satisfy the guided-capture plan")
require(multiPlan.cells.map(\.positionID)
            == Array(multiPositionIDs.prefix(5)).flatMap { [$0, $0] }
            && Array(multiPlan.cells.prefix(2).map(\.speakerID))
                == [multiSpeaker.id, multiSpeaker2.id],
        "guided capture did not preserve position-major microphone movement order")

var missingAnalysisReports = multiReports
missingAnalysisReports.removeValue(forKey: multiSessions[0].id)
let pendingReanalysisPlan = MultiPositionCapturePlanner.makePlan(
    campaign: multiCampaign,
    activeProfileID: multiProfileID,
    speakers: [multiSpeaker, multiSpeaker2],
    positions: multiPositions,
    sessions: multiSessions,
    calibrationAssets: multiAssets,
    availableRawAssetIDs: multiAvailableAssets,
    reanalysisReports: missingAnalysisReports
)
require(pendingReanalysisPlan.captureComplete
            && !pendingReanalysisPlan.analysisReady
            && pendingReanalysisPlan.nextReanalysisSessionID == multiSessions[0].id
            && pendingReanalysisPlan.cells[0].status == .capturedNeedsReanalysis,
        "guided capture did not distinguish raw completeness from reanalysis")

var secondaryMagnitudeOnlyReports = multiReports
var secondaryMagnitudeOnly = secondaryMagnitudeOnlyReports[multiSessions[2].id]!
secondaryMagnitudeOnly.clockDriftCorrection = nil
secondaryMagnitudeOnly.pilotClockDriftEstimate = nil
secondaryMagnitudeOnly.clockDriftEstimate = nil
secondaryMagnitudeOnlyReports[multiSessions[2].id] = secondaryMagnitudeOnly
let secondaryMagnitudeOnlyPlan = MultiPositionCapturePlanner.makePlan(
    campaign: multiCampaign,
    activeProfileID: multiProfileID,
    speakers: [multiSpeaker, multiSpeaker2],
    positions: multiPositions,
    sessions: multiSessions,
    calibrationAssets: multiAssets,
    availableRawAssetIDs: multiAvailableAssets,
    reanalysisReports: secondaryMagnitudeOnlyReports
)
require(secondaryMagnitudeOnlyPlan.analysisReady
            && secondaryMagnitudeOnlyPlan.mlpTimingReady,
        "secondary-position phase incorrectly blocked magnitude readiness")

var mlpMagnitudeOnlyReports = multiReports
var mlpMagnitudeOnly = mlpMagnitudeOnlyReports[multiSessions[0].id]!
mlpMagnitudeOnly.clockDriftCorrection = nil
mlpMagnitudeOnly.pilotClockDriftEstimate = nil
mlpMagnitudeOnly.clockDriftEstimate = nil
mlpMagnitudeOnlyReports[multiSessions[0].id] = mlpMagnitudeOnly
let mlpMagnitudeOnlyPlan = MultiPositionCapturePlanner.makePlan(
    campaign: multiCampaign,
    activeProfileID: multiProfileID,
    speakers: [multiSpeaker, multiSpeaker2],
    positions: multiPositions,
    sessions: multiSessions,
    calibrationAssets: multiAssets,
    availableRawAssetIDs: multiAvailableAssets,
    reanalysisReports: mlpMagnitudeOnlyReports
)
require(mlpMagnitudeOnlyPlan.analysisReady
            && !mlpMagnitudeOnlyPlan.mlpTimingReady,
        "MLP timing evidence was not kept separate from magnitude readiness")

var incompatibleLatestCapture = multiSessions[0]
incompatibleLatestCapture.id = .init(rawValue: "multi-newest-wrong-rate")
incompatibleLatestCapture.sampleRate = 96_000
incompatibleLatestCapture.createdAt = provenanceDate.addingTimeInterval(100)
let incompatibleLatestPlan = MultiPositionCapturePlanner.makePlan(
    campaign: multiCampaign,
    activeProfileID: multiProfileID,
    speakers: [multiSpeaker, multiSpeaker2],
    positions: multiPositions,
    sessions: multiSessions + [incompatibleLatestCapture],
    calibrationAssets: multiAssets,
    availableRawAssetIDs: multiAvailableAssets,
    reanalysisReports: multiReports
)
require(incompatibleLatestPlan.cells[0].status == .incompatibleLatestCapture
            && !incompatibleLatestPlan.captureComplete,
        "guided capture cherry-picked an older valid session over a newer incompatible one")

var incompleteLatestCapture = multiSessions[0]
incompleteLatestCapture.id = .init(rawValue: "multi-newest-missing-asset")
incompleteLatestCapture.rawAssetIDs.removeLast()
incompleteLatestCapture.createdAt = provenanceDate.addingTimeInterval(100)
let incompleteRawPlan = MultiPositionCapturePlanner.makePlan(
    campaign: multiCampaign,
    activeProfileID: multiProfileID,
    speakers: [multiSpeaker, multiSpeaker2],
    positions: multiPositions,
    sessions: multiSessions + [incompleteLatestCapture],
    calibrationAssets: multiAssets,
    availableRawAssetIDs: multiAvailableAssets,
    reanalysisReports: multiReports
)
require(incompleteRawPlan.cells[0].status == .rawAssetsIncomplete
            && !incompleteRawPlan.captureComplete,
        "guided capture accepted a session missing one of the three raw assets")

var malformedNinePointCampaign = multiCampaign
malformedNinePointCampaign.preset = .nine
let malformedPresetPlan = MultiPositionCapturePlanner.makePlan(
    campaign: malformedNinePointCampaign,
    activeProfileID: multiProfileID,
    speakers: [multiSpeaker, multiSpeaker2],
    positions: multiPositions,
    sessions: multiSessions,
    calibrationAssets: multiAssets,
    availableRawAssetIDs: multiAvailableAssets,
    reanalysisReports: multiReports
)
require(!malformedPresetPlan.configurationPassed
            && malformedPresetPlan.issues.contains(where: {
                $0.id == "preset-count" && $0.isBlocking
            }),
        "nine-position preset accepted only five positions")

let duplicateMLPPlan = MultiPositionCapturePlanner.makePlan(
    campaign: multiCampaign,
    activeProfileID: multiProfileID,
    speakers: [multiSpeaker, multiSpeaker2],
    positions: multiPositions + [
        MeasurementPosition(name: "Second MLP", kind: .mainListeningPosition)
    ],
    sessions: multiSessions,
    calibrationAssets: multiAssets,
    availableRawAssetIDs: multiAvailableAssets,
    reanalysisReports: multiReports
)
require(!duplicateMLPPlan.configurationPassed
            && duplicateMLPPlan.issues.contains(where: {
                $0.id == "mlp-count" && $0.isBlocking
            }),
        "guided capture accepted a workspace with multiple MLP records")

let campaignWorkspace = CalibrationWorkspace(
    activeProfileID: multiProfileID,
    profiles: [CalibrationProfile(
        id: multiProfileID,
        measurementInputDeviceUID: pilotSession.microphoneInputDeviceUID,
        microphoneOrientation: pilotSession.microphoneOrientation,
        regularCalibrationAssetID: pilotSession.microphoneCalibrationAssetID,
        measurementPositionID: multiPositionIDs[0],
        assets: multiAssets
    )],
    physicalSpeakers: [multiSpeaker, multiSpeaker2],
    measurementPositions: multiPositions,
    measurementSessions: multiSessions,
    multiPositionCaptureCampaigns: [multiCampaign]
)
let campaignRoundTrip = try CalibrationConfigurationStore.decoder.decode(
    CalibrationWorkspace.self,
    from: CalibrationConfigurationStore.encoder.encode(campaignWorkspace)
)
var weightedCampaign = multiCampaign
weightedCampaign.positionWeights = [multiPositionIDs[0].rawValue: 4,
                                    multiPositionIDs[1].rawValue: 0.25]
let weightedRoundTrip = try CalibrationConfigurationStore.decoder.decode(
    MultiPositionCaptureCampaign.self,
    from: CalibrationConfigurationStore.encoder.encode(weightedCampaign)
)
require(weightedRoundTrip.positionWeights == weightedCampaign.positionWeights,
        "per-position weights were lost during persistence")
let persistedCampaign = campaignRoundTrip.multiPositionCaptureCampaigns.first
require(campaignRoundTrip.schemaVersion == 8
            && campaignRoundTrip.multiPositionCaptureCampaigns.count == 1
            && persistedCampaign?.id == multiCampaign.id
            && persistedCampaign?.profileID == multiCampaign.profileID
            && persistedCampaign?.preset == .five
            && persistedCampaign?.physicalSpeakerIDs == multiCampaign.physicalSpeakerIDs
            && persistedCampaign?.measurementPositionIDs
                == multiCampaign.measurementPositionIDs
            && persistedCampaign?.mainListeningPositionID
                == multiCampaign.mainListeningPositionID
            && persistedCampaign?.microphoneCalibrationAssetID
                == multiCampaign.microphoneCalibrationAssetID,
        "multi-position campaign did not survive workspace persistence")

require(ESSRepeatabilityAnalyzer.groupID(for: pilotSession)
            != ESSRepeatabilityAnalyzer.groupID(for: rawSession),
        "legacy and pilot measurement protocols were grouped together")
guard let pilotRepeatabilityGroupID = ESSRepeatabilityAnalyzer.groupID(for: pilotSession) else {
    fatalError("pilot session did not produce a repeatability group ID")
}
var repeatedPilotReanalysis = pilotReanalysis
repeatedPilotReanalysis.sessionID = .init(rawValue: "pilot-repeat-session-2")
if var repeatedCorrection = repeatedPilotReanalysis.clockDriftCorrection {
    repeatedCorrection.correctedArrivalMilliseconds += 0.02
    repeatedCorrection.correctedFrequencyResponse = repeatedCorrection.correctedFrequencyResponse.map {
        .init(
            frequencyHz: $0.frequencyHz,
            magnitudeDB: $0.magnitudeDB + 0.2,
            phaseDegrees: $0.phaseDegrees
        )
    }
    repeatedPilotReanalysis.clockDriftCorrection = repeatedCorrection
}
repeatedPilotReanalysis.transportNormalizedArrivalMilliseconds =
    (pilotReanalysis.transportNormalizedArrivalMilliseconds ?? 0) + 0.02
let pilotRepeatability = try ESSRepeatabilityAnalyzer.evaluate(
    groupID: pilotRepeatabilityGroupID,
    reports: [pilotReanalysis, repeatedPilotReanalysis]
)
require(pilotRepeatability.passed
            && abs(pilotRepeatability.arrivalSpreadMilliseconds - 0.02) < 0.000_1,
        "repeatability did not consume corrected pilot-session data")
require(pilotReanalysis.transportNormalizedArrivalMilliseconds != nil,
        "pilot reanalysis did not derive transport-normalized arrival evidence")
let transportShiftRepeatability = try ESSRepeatabilityAnalyzer.evaluate(
    groupID: pilotRepeatabilityGroupID,
    reports: [pilotReanalysis, transportOffsetReanalysis]
)
require(transportShiftRepeatability.passed
            && transportShiftRepeatability.arrivalSpreadMilliseconds < 0.02,
        "shared pilot/sweep transport offset caused a false repeatability failure")
var repeatedPilotSession = pilotSession
repeatedPilotSession.id = repeatedPilotReanalysis.sessionID
repeatedPilotSession.rawAssetIDs = [UUID(), UUID(), UUID()]
let exitGatePass = RawESSExitGateAnalyzer.evaluate(
    groupID: pilotRepeatabilityGroupID,
    sessions: [pilotSession, repeatedPilotSession],
    reanalysisReports: [pilotReanalysis, repeatedPilotReanalysis],
    repeatabilityReport: pilotRepeatability
)
require(exitGatePass.passed
            && exitGatePass.satisfiedRequirementCount == exitGatePass.requirementCount,
        "complete pilot repeatability evidence did not pass the raw ESS exit gate")

// Output Correction must follow the bank's exact source, preserve gain owners,
// and never replace invalid provenance with a different speaker or After take.
let sharedESSIDs: Set<MeasurementSessionID> = [pilotSession.id, repeatedPilotSession.id]
let sharedSource = OutputCorrectionMeasurement.resolve(
    speakerID: pilotSession.physicalSpeakerID, endpoint: pilotSession.endpointBinding,
    sampleRate: pilotSession.sampleRate, sessions: [pilotSession, repeatedPilotSession],
    preferredSessionIDs: [pilotSession.id, repeatedPilotSession.id],
    compatibleSessionIDs: sharedESSIDs
)
require(sharedSource?.id == pilotSession.id, "bank's exact FIR measurement lost priority to a newer take")
var foreignESSSession = pilotSession
foreignESSSession.physicalSpeakerID = .init(rawValue: "other-speaker")
foreignESSSession.id = .init(rawValue: "foreign-session")
var afterESSSession = pilotSession
afterESSSession.id = .init(rawValue: "after-session")
afterESSSession.appliedFIRFilterID = .init(rawValue: "installed-filter")
for invalidSource in [foreignESSSession, afterESSSession] {
    require(OutputCorrectionMeasurement.resolve(
        speakerID: pilotSession.physicalSpeakerID, endpoint: pilotSession.endpointBinding,
        sampleRate: pilotSession.sampleRate,
        sessions: [pilotSession, repeatedPilotSession, invalidSource],
        preferredSessionIDs: [invalidSource.id], compatibleSessionIDs: sharedESSIDs
    ) == nil, "wrong-speaker/After bank provenance silently fell back to another take")
}
require(OutputCorrectionMeasurement.resolve(
    speakerID: pilotSession.physicalSpeakerID, endpoint: pilotSession.endpointBinding,
    sampleRate: pilotSession.sampleRate, sessions: [pilotSession, repeatedPilotSession],
    preferredSessionIDs: [.init(rawValue: "deleted-bank-source")],
    compatibleSessionIDs: sharedESSIDs
) == nil, "missing bank provenance silently fell back to history")
let latestEligibleESS = OutputCorrectionMeasurement.resolve(
    speakerID: pilotSession.physicalSpeakerID, endpoint: pilotSession.endpointBinding,
    sampleRate: pilotSession.sampleRate, sessions: [pilotSession, repeatedPilotSession],
    preferredSessionIDs: [], compatibleSessionIDs: [repeatedPilotSession.id]
)
require(latestEligibleESS?.id == repeatedPilotSession.id, "automatic ESS fallback ignored profile compatibility")
var oldESSChannel = CalibrationChannel(
    endpoint: .init(deviceUID: pilotSession.endpointBinding.deviceUID,
                    channel: pilotSession.endpointBinding.channel, sampleRate: pilotSession.sampleRate),
    physicalSpeakerID: pilotSession.physicalSpeakerID,
    deviceName: "Fixture", channelName: "Output",
    measuredLevelDBSPL: 79, levelTrimDB: -7, delayMilliseconds: 98.56,
    invertPolarity: true, phaseAlignmentEnabled: true, phaseReferenceFrequencyHz: 80,
    phaseLagDegrees: 79.6, automaticArrivalMilliseconds: 101,
    filters: [.init(frequencyHz: 100, gainDB: -2)], notes: "keep manual settings"
)
let oldESSChannelRoundTrip = try decoder.decode(CalibrationChannel.self, from: encoder.encode(oldESSChannel))
require(oldESSChannelRoundTrip.automaticESSMeasurementSessionID == nil,
        "legacy channel incorrectly acquired ESS provenance during migration")
guard let importedESSChannel = OutputCorrectionMeasurement.importing(
    into: oldESSChannel, speakerID: pilotSession.physicalSpeakerID,
    session: pilotSession, report: pilotReanalysis,
    magnitudeEligible: true, profileCompatible: true, resetTiming: false
) else { fatalError("valid DRC measurement could not be imported") }
require(importedESSChannel.levelTrimDB == -7 && importedESSChannel.measuredLevelDBSPL == 79
            && importedESSChannel.delayMilliseconds == 98.56
            && importedESSChannel.invertPolarity && importedESSChannel.phaseAlignmentEnabled == true
            && importedESSChannel.phaseLagDegrees == 79.6
            && importedESSChannel.filters == oldESSChannel.filters,
        "ESS import duplicated headroom or changed manual timing/SPL/PEQ")
let persistedESSChannel = try decoder.decode(CalibrationChannel.self, from: encoder.encode(importedESSChannel))
require(persistedESSChannel.essMeasurementSourceSessionID == pilotSession.id
            && persistedESSChannel.automaticESSMeasurementSessionID == pilotSession.id,
        "shared ESS selection/provenance did not survive save/reload")
let resetESSChannel = OutputCorrectionMeasurement.importing(
    into: oldESSChannel, speakerID: pilotSession.physicalSpeakerID,
    session: pilotSession, report: pilotReanalysis,
    magnitudeEligible: true, profileCompatible: true, resetTiming: true
)
require(resetESSChannel?.delayMilliseconds == 0
            && resetESSChannel?.invertPolarity == false
            && resetESSChannel?.phaseAlignmentEnabled == false
            && resetESSChannel?.levelTrimDB == -7,
        "explicit stale-timing reset affected headroom or failed to clear obsolete correction")
require(resetESSChannel?.timingCorrectionResetAt != nil
            && oldESSChannelRoundTrip.timingCorrectionResetAt == nil
            && importedESSChannel.timingCorrectionResetAt == nil,
        "neutral reset was not distinguished from legacy/manual timing")
let persistedResetESS = try decoder.decode(CalibrationChannel.self, from: encoder.encode(resetESSChannel!))
require(persistedResetESS.timingCorrectionResetAt == resetESSChannel?.timingCorrectionResetAt,
        "reset provenance did not survive save/reload")
var editedAfterESSImport = resetESSChannel!
editedAfterESSImport.levelTrimDB = -11
editedAfterESSImport.notes = "new manual edit"
let restoredESSEvidence = OutputCorrectionMeasurement.restoringEvidence(
    in: editedAfterESSImport, from: oldESSChannel, restoreTiming: true
)
require(restoredESSEvidence.delayMilliseconds == 98.56
            && restoredESSEvidence.levelTrimDB == -11
            && restoredESSEvidence.notes == "new manual edit"
            && restoredESSEvidence.timingCorrectionResetAt == nil
            && restoredESSEvidence.automaticESSMeasurementSessionID == nil,
        "undo ESS import overwrote subsequent unrelated volume/settings edits")
require(OutputCorrectionMeasurement.importing(
    into: oldESSChannel, speakerID: pilotSession.physicalSpeakerID,
    session: pilotSession, report: pilotReanalysis,
    magnitudeEligible: false, profileCompatible: true, resetTiming: true
) == nil, "failed magnitude gate was admitted by one-click import")
require(OutputCorrectionMeasurement.importing(
    into: oldESSChannel, speakerID: pilotSession.physicalSpeakerID,
    session: pilotSession, report: pilotReanalysis,
    magnitudeEligible: true, profileCompatible: false, resetTiming: true
) == nil, "incompatible profile was admitted by one-click import")
require(OutputCorrectionMeasurement.importing(
    into: oldESSChannel, speakerID: pilotSession.physicalSpeakerID,
    session: pilotSession, report: repeatedPilotReanalysis,
    magnitudeEligible: true, profileCompatible: true, resetTiming: true
) == nil, "another session's reanalysis was admitted by one-click import")

// Visualization is a DSP transfer oracle, not a fabricated acoustic PASS.
var visualChannel = resetESSChannel!
let scopedResetProfileID = UUID()
let scopedReset = OutputTimingResetIntent(profileID: scopedResetProfileID, channelID: oldESSChannel.id)
require(scopedReset.matches(profileID: scopedResetProfileID, channelID: oldESSChannel.id)
            && !scopedReset.matches(profileID: UUID(), channelID: oldESSChannel.id)
            && !scopedReset.matches(profileID: scopedResetProfileID, channelID: "different-output"),
        "timing reset consent leaked across outputs or profiles")
var channelSetBeforeImport = [oldESSChannel]
for number in 2...10 {
    var neighbor = oldESSChannel
    neighbor.endpoint.channel = number
    neighbor.channelName = "Out \(number)"
    neighbor.delayMilliseconds = Double(number) * 3
    neighbor.phaseLagDegrees = Double(number) * 7
    neighbor.invertPolarity = number.isMultiple(of: 2)
    channelSetBeforeImport.append(neighbor)
}
var channelSetAfterImport = channelSetBeforeImport
channelSetAfterImport[0] = resetESSChannel!
require(Array(channelSetAfterImport.dropFirst()) == Array(channelSetBeforeImport.dropFirst())
            && channelSetAfterImport[0].delayMilliseconds == 0,
        "single-output ESS reset altered neighboring channels' manual timing")
require(OutputTimingVisualization.isNeutral(visualChannel), "neutral reset displayed as a timing correction")
let neutralTimingPoint = OutputTimingVisualization.point(channel: visualChannel, frequencyHz: 80, sampleRate: 96_000)!
require(neutralTimingPoint.combinedPhaseDegrees == 0 && neutralTimingPoint.magnitudeDB == 0,
        "neutral timing graph is not unity")
visualChannel.delayMilliseconds = 1
let delayTimingPoint = OutputTimingVisualization.point(channel: visualChannel, frequencyHz: 100, sampleRate: 96_000)!
require(abs(delayTimingPoint.delayPhaseDegrees + 36) < 1e-5, "timing graph omitted delay phase")
visualChannel.invertPolarity = true
let polarityTimingPoint = OutputTimingVisualization.point(channel: visualChannel, frequencyHz: 100, sampleRate: 96_000)!
require(abs(polarityTimingPoint.combinedPhaseDegrees - 144) < 1e-5, "timing graph omitted polarity")
visualChannel.delayMilliseconds = 0
visualChannel.invertPolarity = false
visualChannel.phaseAlignmentEnabled = true
visualChannel.phaseReferenceFrequencyHz = 80
visualChannel.phaseLagDegrees = 79.6
let allPassTimingPoint = OutputTimingVisualization.point(channel: visualChannel, frequencyHz: 80, sampleRate: 96_000)!
require(abs(allPassTimingPoint.allPassPhaseDegrees + 79.6) < 0.01
            && abs(allPassTimingPoint.magnitudeDB) < 1e-10,
        "all-pass visualization changed magnitude or used incorrect phase sign")
visualChannel.phaseAlignmentEnabled = false
visualChannel.delayMilliseconds = 2.5 / 48
let fractionalTimingPoint = OutputTimingVisualization.point(channel: visualChannel, frequencyHz: 12_000, sampleRate: 48_000)!
require(abs(fractionalTimingPoint.delayPhaseDegrees - 135) < 1e-3
            && abs(fractionalTimingPoint.magnitudeDB + 3.01029995664) < 1e-4,
        "visualization treated linear fractional delay as an ideal all-pass")
require(OutputTimingVisualization.point(channel: visualChannel, frequencyHz: 24_000, sampleRate: 48_000) == nil
            && OutputTimingVisualization.point(channel: visualChannel, frequencyHz: 80, sampleRate: .nan) == nil
            && OutputTimingVisualization.curve(channel: visualChannel, sampleRate: 0).isEmpty,
        "timing graph admitted invalid/Nyquist frequencies")
let timingCurve = OutputTimingVisualization.curve(channel: visualChannel, sampleRate: 48_000)
require(timingCurve.count == 161 && timingCurve.allSatisfy {
    $0.combinedPhaseDegrees.isFinite && (-180...180).contains($0.combinedPhaseDegrees)
}, "timing graph produced invalid or unwrapped values")
require(ESSBatchEvidence.matchesCurrentPair(captured: [pilotSession.id, repeatedPilotSession.id],
    checked: [repeatedPilotSession.id, pilotSession.id]), "batch gate depended on session ordering")
require(!ESSBatchEvidence.matchesCurrentPair(captured: [pilotSession.id], checked: [pilotSession.id, repeatedPilotSession.id])
            && !ESSBatchEvidence.matchesCurrentPair(captured: [pilotSession.id, pilotSession.id], checked: [pilotSession.id, pilotSession.id])
            && !ESSBatchEvidence.matchesCurrentPair(captured: [pilotSession.id, repeatedPilotSession.id], checked: [pilotSession.id, afterESSSession.id]),
        "batch used old/duplicate/partial captures as this run's PASS")

let batchTargets: [LevelCalibrationTarget] = [
    .init(channelID: "lfe", displayName: "LFE", outputIndex: 3, role: .lfe),
    .init(channelID: "right", displayName: "R", outputIndex: 1, role: .frontRight),
    .init(channelID: "sub", displayName: "SUB", outputIndex: 0, role: .subwoofer),
    .init(channelID: "left", displayName: "L", outputIndex: 0, role: .frontLeft)
]
let batchSteps = ESSBatchEvidence.pairedSteps(targets: batchTargets)
let singleRetake = ESSBatchEvidence.singleTarget(channelID: "right", targets: batchTargets)
require(singleRetake.map(\.channelID) == ["right"]
            && ESSBatchEvidence.pairedSteps(targets: singleRetake).map { $0.target.channelID } == ["right", "right"],
        "single-channel retake measured other outputs or failed to capture its new pair")
require(ESSBatchEvidence.singleTarget(channelID: nil, targets: batchTargets).isEmpty
            && ESSBatchEvidence.singleTarget(channelID: "unrouted-or-removed", targets: batchTargets).isEmpty
            && ESSBatchEvidence.singleTarget(channelID: "right", targets: batchTargets + singleRetake).isEmpty,
        "stale/missing/ambiguous single-output selection fell back to another speaker")
let lowFrequencyRetake = ESSBatchEvidence.singleTarget(channelID: "lfe", targets: batchTargets)
require(ESSBatchEvidence.pairedSteps(targets: lowFrequencyRetake).map(\.take) == [1, 2]
            && lowFrequencyRetake.first?.role.measurementSweepBand(sampleRate: 96_000).endFrequencyHz == 120,
        "single-channel LFE retake lost its low-frequency protocol")
require(batchSteps.map { $0.target.channelID } == ["left", "left", "right", "right", "sub", "sub", "lfe", "lfe"]
            && batchSteps.map(\.take) == [1, 2, 1, 2, 1, 2, 1, 2]
            && ESSBatchEvidence.pairedSteps(targets: []).isEmpty,
        "batch did not perform target-major independent pairs/full-range before low frequency")
let lfeBatchBand = batchSteps.last!.target.role.measurementSweepBand(sampleRate: 96_000)
require(lfeBatchBand.startFrequencyHz == 20 && lfeBatchBand.endFrequencyHz == 120,
        "batch gave LFE a full-range sweep")

// Shared-reference plans, unlike independent DRC arrivals, have an explicit
// fixed speaker anchor and exact new-take pairs. Test the actual DSP all-pass.
var timingAP = visualChannel
timingAP.delayMilliseconds = 0
timingAP.invertPolarity = false
timingAP.phaseAlignmentEnabled = true
timingAP.phaseReferenceFrequencyHz = 80
timingAP.phaseLagDegrees = 40
let sharedTargets: [LevelCalibrationTarget] = [batchTargets[3], batchTargets[1], batchTargets[0]]
func commonTake(_ id: String, arrival: Double, inversePhase: Bool = false, sign: Double = 1) -> CommonTimingTake {
    let points = (0...12).map { index -> CalibrationFrequencyPoint in
        let f = 80 * pow(2, Double(index - 6) / 12)
        let ap = OutputTimingVisualization.point(channel: timingAP, frequencyHz: f, sampleRate: 96_000)!.allPassPhaseDegrees
        return .init(frequencyHz: f, magnitudeDB: 0,
            phaseDegrees: OutputTimingVisualization.wrap(-360 * f * arrival / 1_000 - (inversePhase ? ap : 0)))
    }
    var take = CommonTimingTake(channelID: id, relativeArrivalMS: arrival, phaseResponse: points,
        earlyImpulse: [0, sign, 0.5 * sign, 0], signalToNoiseDB: 30,
        confidence: 0.9, driftPPM: 0, rawAssetIDs: [UUID(), UUID(), UUID()])
    take.arrivalEvidence = .init(version: CommonTimingArrivalLocator.version,
        method: id == "lfe" ? "band-limited-envelope" : "band-limited-noise-aware-onset",
        bandStartHz: id == "lfe" ? 20 : 300, bandEndHz: id == "lfe" ? 120 : 16_000,
        peakToNoiseDB: 33, thresholdToNoiseRatio: 6)
    return take
}
let sharedTakes = [commonTake("left", arrival: 1), commonTake("left", arrival: 1.02),
    commonTake("right", arrival: 3, sign: -1), commonTake("right", arrival: 3.02, sign: -1),
    commonTake("lfe", arrival: 5, inversePhase: true), commonTake("lfe", arrival: 5.02, inversePhase: true)]
let sharedPlan = try CommonTimingAlignment.adjustments(targets: sharedTargets, takes: sharedTakes,
    referenceChannelID: "left", crossoverHz: 80, sampleRate: 96_000)
var legacyArrival = sharedTakes[0]
legacyArrival.arrivalEvidence = nil
require(CommonTimingAlignment.pairProblem(target: sharedTargets[0], pair: [legacyArrival, sharedTakes[1]]) != nil,
        "old arrival values mixed with new locator evidence")
var invalidArrival = sharedTakes[0]
invalidArrival.arrivalEvidence?.peakToNoiseDB = .nan
require(CommonTimingAlignment.pairProblem(target: sharedTargets[0], pair: [invalidArrival, sharedTakes[1]]) != nil,
        "non-finite locator evidence admitted")
require(abs(sharedPlan[0].delayMS - 4) < 1e-6 && abs(sharedPlan[1].delayMS - 2) < 1e-6
            && sharedPlan[2].delayMS == 0 && sharedPlan[1].invertPolarity == true,
        "shared timing did not align to latest or flipped polarity from an uncorrelated peak")
require(abs((sharedPlan[2].phaseLagDegrees ?? -100) - 40) <= 2
            && sharedPlan[2].phaseAfterErrorDegrees! < 1,
        "crossover optimizer did not match the first-order all-pass transfer")
var badSharedTakes = sharedTakes
badSharedTakes[1].relativeArrivalMS = 20
do {
    _ = try CommonTimingAlignment.adjustments(targets: sharedTargets, takes: badSharedTakes,
        referenceChannelID: "left", crossoverHz: 80, sampleRate: 96_000)
    require(false, "shared timing silently accepted inconsistent pairs")
} catch { }
var uncertainSharedTakes = sharedTakes
uncertainSharedTakes[2].earlyImpulse = [1, 0, 0, 0]
let uncertainPlan = try CommonTimingAlignment.adjustments(targets: sharedTargets, takes: uncertainSharedTakes,
    referenceChannelID: "left", crossoverHz: 80, sampleRate: 48_000)
require(uncertainPlan[1].invertPolarity == nil, "unrelated speakers were forced into polarity inversion")
var verificationPlan = CommonTimingPlan(id: UUID(), createdAt: Date(), profileID: UUID(),
    positionID: MeasurementPositionID(rawValue: "synthetic-mlp"), microphoneUID: "fixture-mic",
    microphoneAssetID: UUID(), orientation: .ninetyDegrees, sampleRate: 96_000,
    bankSignature: "fixture", referenceChannelID: "left", originalChannels: [],
    takes: sharedTakes, adjustments: sharedPlan, appliedAt: Date())
let timingAfterTakes = ["left", "right", "lfe"].flatMap { id in
    [commonTake(id, arrival: 5), commonTake(id, arrival: 5.02)]
}
let timingAfterPass = try CommonTimingAlignment.verifyAfter(plan: verificationPlan,
    targets: sharedTargets, takes: timingAfterTakes)
require(timingAfterPass.allSatisfy(\.passed), "known aligned After failed timing/relative-polarity/crossover verification")
var timingAfterBad = timingAfterTakes
timingAfterBad[2].relativeArrivalMS += 1
timingAfterBad[3].relativeArrivalMS += 1
for index in [4, 5] {
    timingAfterBad[index].phaseResponse = timingAfterBad[index].phaseResponse.map {
        .init(frequencyHz: $0.frequencyHz, magnitudeDB: $0.magnitudeDB,
            phaseDegrees: OutputTimingVisualization.wrap($0.phaseDegrees + 60))
    }
}
let timingAfterFail = try CommonTimingAlignment.verifyAfter(plan: verificationPlan,
    targets: sharedTargets, takes: timingAfterBad)
require(timingAfterFail.filter { !$0.passed }.count == 2,
        "After accepted misaligned delay or 60-degree crossover error")
let partialAfter = try CommonTimingAlignment.verifyAfter(plan: verificationPlan,
    targets: sharedTargets, takes: timingAfterTakes.filter { $0.channelID != "right" })
require(partialAfter.count == sharedTargets.count
    && partialAfter.first { $0.id == "right" }?.outcome == .notEvaluated
    && partialAfter.first { $0.id == "right" }?.delayStatus == .notEvaluated
    && partialAfter.filter(\.passed).count == 2,
    "one missing After pair hid valid channels or became a false PASS")
let missingReferenceAfter = try CommonTimingAlignment.verifyAfter(plan: verificationPlan,
    targets: sharedTargets, takes: timingAfterTakes.filter { $0.channelID != "left" })
require(missingReferenceAfter.allSatisfy { !$0.passed && $0.outcome == .notEvaluated },
    "missing fixed reference produced a relative After PASS")
var unknownPolarityPlan = verificationPlan
unknownPolarityPlan.adjustments = uncertainPlan
let uncertainAfter = try CommonTimingAlignment.verifyAfter(plan: unknownPolarityPlan,
    targets: sharedTargets, takes: timingAfterTakes)
require(uncertainAfter.first { $0.id == "right" }?.delayStatus == .passed
    && uncertainAfter.first { $0.id == "right" }?.polarityStatus == .notEvaluated
    && uncertainAfter.first { $0.id == "right" }?.allPassStatus == .notApplicable
    && uncertainAfter.first { $0.id == "right" }?.outcome == .notEvaluated,
    "unknown polarity hid valid delay evidence or certified full-range All-pass")
var wrongPolarityAfter = timingAfterTakes
for i in [2, 3] { wrongPolarityAfter[i].earlyImpulse = wrongPolarityAfter[i].earlyImpulse.map { -$0 } }
let polarityOnlyFailure = try CommonTimingAlignment.verifyAfter(plan: verificationPlan,
    targets: sharedTargets, takes: wrongPolarityAfter).first { $0.id == "right" }!
require(polarityOnlyFailure.outcome == .failed && polarityOnlyFailure.delayStatus == .passed
    && polarityOnlyFailure.polarityStatus == .failed,
    "polarity-only failure hid passing Delay or falsely passed")
let uncertainButLate = try CommonTimingAlignment.verifyAfter(plan: unknownPolarityPlan,
    targets: sharedTargets, takes: timingAfterBad).first { $0.id == "right" }!
require(uncertainButLate.outcome == .failed && uncertainButLate.delayStatus == .failed
    && uncertainButLate.polarityStatus == .notEvaluated,
    "unverifiable polarity hid a measured delay failure")
verificationPlan.appliedChannels = []
verificationPlan.sweepTargets = sharedTargets
let afterReportContext = CommonTimingCaptureContext(profileID: verificationPlan.profileID,
    positionID: verificationPlan.positionID, microphoneUID: verificationPlan.microphoneUID,
    microphoneAssetID: verificationPlan.microphoneAssetID, orientation: verificationPlan.orientation,
    sampleRate: verificationPlan.sampleRate, bankSignature: verificationPlan.bankSignature,
    referenceChannelID: verificationPlan.referenceChannelID, channels: [], targets: sharedTargets,
    crossoverHz: 80, levelDBFS: -24, verificationPlanID: verificationPlan.id)
var afterReportBatch = CommonTimingCaptureBatch(context: afterReportContext)
afterReportBatch.takes = timingAfterTakes.filter { $0.channelID != "right" }
let savedPartial = CommonTimingAlignment.reportAfter(plan: verificationPlan, batch: afterReportBatch)
require(savedPartial.count == 3 && savedPartial.filter(\.passed).count == 2,
    "completed partial After did not generate one row per channel")
let reportRoundTrip = try CalibrationConfigurationStore.decoder.decode([CommonTimingAfterResult].self,
    from: CalibrationConfigurationStore.encoder.encode(savedPartial))
require(reportRoundTrip == savedPartial, "partial/component After status failed persistence roundtrip")
let legacyAfterJSON = Data("[{\"id\":\"old\",\"name\":\"old\",\"passed\":true,\"detail\":\"legacy\"}]".utf8)
let legacyAfterReport = try CalibrationConfigurationStore.decoder.decode([CommonTimingAfterResult].self,
    from: legacyAfterJSON)
require(legacyAfterReport[0].outcome == .passed && legacyAfterReport[0].delayStatus == nil,
    "legacy After report migration fabricated per-component evidence")
afterReportBatch.context.bankSignature = "changed-bank"
require(CommonTimingAlignment.reportAfter(plan: verificationPlan, batch: afterReportBatch)
    .allSatisfy { !$0.passed && $0.outcome == .notEvaluated }, "stale-bank partial After retained PASS")
afterReportBatch.context = afterReportContext
afterReportBatch.blockingReason = "engine stopped"
require(CommonTimingAlignment.reportAfter(plan: verificationPlan, batch: afterReportBatch)
    .allSatisfy { !$0.passed && $0.detail.contains("engine stopped") }, "interrupted After had no report/retained PASS")
afterReportBatch.blockingReason = nil
require(CommonTimingAlignment.reportAfter(plan: verificationPlan, batch: afterReportBatch,
    invalidationReason: "cancelled").allSatisfy { !$0.passed && $0.detail == "cancelled" },
    "cancelled After reused a prior PASS")
afterReportBatch.takes = sharedTakes
require(CommonTimingAlignment.reportAfter(plan: verificationPlan, batch: afterReportBatch)
    .allSatisfy { !$0.passed }, "report wrapper certified Before Raw reused as After")
print("Partial After report, component status and migration tests passed")
do {
    _ = try CommonTimingAlignment.verifyAfter(plan: verificationPlan, targets: sharedTargets, takes: sharedTakes)
    require(false, "After reused Before raw assets as proof")
} catch { }
verificationPlan.appliedAt = nil
do {
    _ = try CommonTimingAlignment.verifyAfter(plan: verificationPlan, targets: sharedTargets, takes: timingAfterTakes)
    require(false, "After verified an unapplied plan")
} catch { }

// Bounded, resumable per-channel evidence. Never select a best historical pair;
// only the latest two accepted captures may qualify. Failed takes stay in logs.
let retryContext = CommonTimingCaptureContext(profileID: UUID(),
    positionID: .init(rawValue: "retry-mlp"), microphoneUID: "retry-mic",
    microphoneAssetID: UUID(), orientation: .ninetyDegrees, sampleRate: 96_000,
    bankSignature: "same-session-bank", referenceChannelID: "left", channels: [],
    targets: sharedTargets, crossoverHz: 80, levelDBFS: -30, verificationPlanID: nil)
var retryBatch = CommonTimingCaptureBatch(context: retryContext)
require(CommonTimingCaptureBatch.normalizedAttemptLimit(-1) == 2
    && CommonTimingCaptureBatch.normalizedAttemptLimit(4) == 4
    && CommonTimingCaptureBatch.normalizedAttemptLimit(999) == 12, "retry budget is not bounded")
require(retryBatch.pendingTargets.count == sharedTargets.count, "empty batch pretended to have usable pairs")
for take in sharedTakes.prefix(2) { retryBatch.accept(take) }
require(retryBatch.pendingTargets.count == sharedTargets.count - 1, "successful channel did not survive another channel failure")
retryBatch.accept(commonTake("right", arrival: 3))
retryBatch.accept(commonTake("right", arrival: 4))
require(CommonTimingAlignment.pairProblem(target: sharedTargets[1], pair: retryBatch.pair(for: sharedTargets[1])) != nil,
    "mismatched arrivals passed the retry pair gate")
retryBatch.accept(commonTake("right", arrival: 4.02))
require(CommonTimingAlignment.pairProblem(target: sharedTargets[1], pair: retryBatch.pair(for: sharedTargets[1])) == nil,
    "latest consistent pair could not recover without touching the other channel")
retryBatch.clearPair(channelID: "right")
require(retryBatch.pair(for: sharedTargets[1]).isEmpty && retryBatch.pair(for: sharedTargets[0]).count == 2,
    "single-channel retake erased other channels or retained its own old PASS")
var preflightRetryBatch = retryBatch
let preservedReferencePair = preflightRetryBatch.pair(for: sharedTargets[0])
let preflightAttemptCounts = preflightRetryBatch.attemptCounts
preflightRetryBatch.rejectPreflight(channelID: "right", reason: "pilot 暫時不可用；未發目標 ESS")
require(preflightRetryBatch.blockingReason == nil
    && preflightRetryBatch.pair(for: sharedTargets[0]) == preservedReferencePair
    && preflightRetryBatch.attemptCounts == preflightAttemptCounts
    && preflightRetryBatch.preflightProblems?["right"] != nil,
    "reference preflight failure poisoned the batch, counted as a sweep, or erased other successes")
let preflightRetryRoundtrip = try JSONDecoder().decode(CommonTimingCaptureBatch.self,
    from: JSONEncoder().encode(preflightRetryBatch))
require(preflightRetryRoundtrip == preflightRetryBatch, "pending preflight evidence did not persist")
preflightRetryBatch.clearPair(channelID: "right")
require(preflightRetryBatch.id == retryBatch.id && preflightRetryBatch.preflightProblems?["right"] == nil
    && preflightRetryBatch.pair(for: sharedTargets[0]) == preservedReferencePair,
    "single-cell preflight retry forced a new group or lost the reference")
var excessiveResidual = sharedTakes[0]
excessiveResidual.driftPPM = 21
require(CommonTimingAlignment.pairProblem(target: sharedTargets[0], pair: [excessiveResidual, sharedTakes[1]]) != nil,
    "retry resumed an above-limit clock residual")
var weakTake = sharedTakes[0]
weakTake.signalToNoiseDB = 19.9
require(CommonTimingAlignment.pairProblem(target: sharedTargets[0], pair: [weakTake, sharedTakes[1]]) != nil,
    "retry relaxed the SNR gate")
let failedInputs = try rawSessionStore.writeCommonTimingInputs(excitation: [0.1, 0.2], capture: [0.01, -0.01],
    sampleRate: 48_000, displayStem: "common-timing-failed", endpointID: "right")
require(failedInputs.count == 2 && failedInputs.allSatisfy { $0.kind != .rawImpulseResponse },
    "failed timing capture fabricated an impulse or lost raw inputs")
let restoredFailedCapture = try RawMeasurementAssetCodec.read(from: rawSessionStore.assetsDirectoryURL
    .appendingPathComponent(failedInputs.first { $0.kind == .rawMicrophoneCapture }!.storedFilename))
require(restoredFailedCapture.samples == [0.01, -0.01], "failed input persistence changed the Raw samples")
let successfulImpulse = try rawSessionStore.writeCommonTimingImpulse([0, 1, 0], sampleRate: 48_000,
    displayStem: "common-timing-failed", endpointID: "right")
require((failedInputs + successfulImpulse).count == 3
    && Set((failedInputs + successfulImpulse).map(\.id)).count == 3,
    "separate persistence no longer satisfies three-asset identity gates")
for number in 1...205 {
    var attempt = CommonTimingCaptureAttempt(channelID: "right", number: number,
        preRollFrames: qualityPreRoll, program: synchronizedProgram, rawAssetIDs: failedInputs.map(\.id))
    attempt.detail = "SNR 19.9 < 20 dB；未採納。"
    attempt.metrics = ["snrDB": 19.9]
    retryBatch.record(attempt)
}
require(retryBatch.attempts.count == 200 && retryBatch.attemptCounts["right"] == 205,
    "retry logs are unbounded or cumulative count was lost")
let retryRoundTrip = try CalibrationConfigurationStore.decoder.decode(CommonTimingCaptureBatch.self,
    from: CalibrationConfigurationStore.encoder.encode(retryBatch))
require(retryRoundTrip.id == retryBatch.id && retryRoundTrip.context == retryBatch.context
    && retryRoundTrip.takes == retryBatch.takes && retryRoundTrip.attemptCounts == retryBatch.attemptCounts
    && retryRoundTrip.attempts.map(\.rawAssetIDs) == retryBatch.attempts.map(\.rawAssetIDs)
    && retryRoundTrip.attempts.map(\.metrics) == retryBatch.attempts.map(\.metrics),
    "retry context, program metadata or failed diagnostics did not round-trip")
let invalidMetrics = CommonTimingAnalysisFailure("failure", metrics: ["nan": .nan, "infinity": .infinity, "snrDB": 19])
require(invalidMetrics.metrics == ["snrDB": 19], "non-finite diagnostics would corrupt saved JSON")
retryBatch.blockingReason = "fixture storage failure"
let blockedRoundTrip = try CalibrationConfigurationStore.decoder.decode(CommonTimingCaptureBatch.self,
    from: CalibrationConfigurationStore.encoder.encode(retryBatch))
require(blockedRoundTrip.blockingReason == retryBatch.blockingReason,
    "fatal retry block was lost on reload")

let exitGateMissingReport = RawESSExitGateAnalyzer.evaluate(
    groupID: pilotRepeatabilityGroupID,
    sessions: [pilotSession, repeatedPilotSession],
    reanalysisReports: [pilotReanalysis],
    repeatabilityReport: pilotRepeatability
)
require(!exitGateMissingReport.passed
            && exitGateMissingReport.reanalysisPassCount == 1,
        "raw ESS exit gate accepted a missing reanalysis report")
var reusedRawSession = repeatedPilotSession
reusedRawSession.rawAssetIDs = pilotSession.rawAssetIDs
let exitGateReusedAssets = RawESSExitGateAnalyzer.evaluate(
    groupID: pilotRepeatabilityGroupID,
    sessions: [pilotSession, reusedRawSession],
    reanalysisReports: [pilotReanalysis, repeatedPilotReanalysis],
    repeatabilityReport: pilotRepeatability
)
require(!exitGateReusedAssets.passed
            && exitGateReusedAssets.failureReasons.contains(where: { $0.contains("重用") }),
        "raw ESS exit gate accepted reused capture assets")
var failedCorrectionReanalysis = repeatedPilotReanalysis
failedCorrectionReanalysis.clockDriftCorrection?.passed = false
let exitGateFailedCorrection = RawESSExitGateAnalyzer.evaluate(
    groupID: pilotRepeatabilityGroupID,
    sessions: [pilotSession, repeatedPilotSession],
    reanalysisReports: [pilotReanalysis, failedCorrectionReanalysis],
    repeatabilityReport: pilotRepeatability
)
require(!exitGateFailedCorrection.passed
            && exitGateFailedCorrection.magnitudePassed
            && !exitGateFailedCorrection.timingPassed
            && exitGateFailedCorrection.timingEligibleSessionCount == 1,
        "failed drift correction was not isolated from the magnitude gate")
var invalidPilotSession = pilotSession
invalidPilotSession.clockSyncTrailingPilotStartFrame = synchronizedProgram.samples.count
do {
    _ = try RawESSSessionReanalyzer.reanalyze(
        session: invalidPilotSession,
        assets: pilotSessionAssets,
        assetsDirectoryURL: rawSessionStore.assetsDirectoryURL,
        microphoneCalibration: [
            .init(frequencyHz: 10, magnitudeDB: 0, phaseDegrees: 0),
            .init(frequencyHz: 24_000, magnitudeDB: 0, phaseDegrees: 0)
        ],
        lowFrequencyRole: false
    )
    require(false, "out-of-range clock-sync provenance was accepted")
} catch {
    require(error.localizedDescription.contains("provenance ranges"),
            "invalid clock-sync provenance rejection was not explicit")
}
let duplicatedMetadataReanalysis = try RawESSSessionReanalyzer.reanalyze(
    session: rawSession,
    assets: rawSessionAssets + rawSessionAssets,
    assetsDirectoryURL: rawSessionStore.assetsDirectoryURL,
    microphoneCalibration: [
        .init(frequencyHz: 10, magnitudeDB: 0, phaseDegrees: 0),
        .init(frequencyHz: 24_000, magnitudeDB: 0, phaseDegrees: 0)
    ],
    lowFrequencyRole: false
)
require(duplicatedMetadataReanalysis.passed,
        "duplicated profile metadata references broke raw ESS reanalysis")
guard let repeatabilityGroupID = ESSRepeatabilityAnalyzer.groupID(for: rawSession) else {
    fatalError("complete raw session did not produce a repeatability group ID")
}
var repeatedReanalysis = reanalysis
repeatedReanalysis.sessionID = .init(rawValue: "repeat-session-2")
repeatedReanalysis.arrivalMilliseconds += 0.02
repeatedReanalysis.frequencyResponse = repeatedReanalysis.frequencyResponse.map {
    .init(
        frequencyHz: $0.frequencyHz,
        magnitudeDB: $0.magnitudeDB + 0.2,
        phaseDegrees: $0.phaseDegrees
    )
}
let repeatabilityPass = try ESSRepeatabilityAnalyzer.evaluate(
    groupID: repeatabilityGroupID,
    reports: [reanalysis, repeatedReanalysis]
)
require(repeatabilityPass.passed,
        "stable repeated ESS fixtures failed repeatability")
require(abs(repeatabilityPass.arrivalSpreadMilliseconds - 0.02) < 0.000_1,
        "repeatability arrival spread is incorrect")
var unstableReanalysis = repeatedReanalysis
unstableReanalysis.sessionID = .init(rawValue: "repeat-session-3")
unstableReanalysis.arrivalMilliseconds = reanalysis.arrivalMilliseconds + 0.25
unstableReanalysis.impulsePositive.toggle()
unstableReanalysis.frequencyResponse = unstableReanalysis.frequencyResponse.map {
    .init(
        frequencyHz: $0.frequencyHz,
        magnitudeDB: $0.magnitudeDB + 3,
        phaseDegrees: $0.phaseDegrees
    )
}
let repeatabilityFail = try ESSRepeatabilityAnalyzer.evaluate(
    groupID: repeatabilityGroupID,
    reports: [reanalysis, unstableReanalysis]
)
require(!repeatabilityFail.passed,
        "unstable repeated ESS fixtures passed repeatability")
require(!repeatabilityFail.polarityConsistent
            && repeatabilityFail.arrivalSpreadMilliseconds > 0.1,
        "repeatability did not classify timing/polarity instability")
var tamperedRawSessionAssets = rawSessionAssets
tamperedRawSessionAssets[0].notes = "SHA-256 " + String(repeating: "0", count: 64)
do {
    _ = try RawESSSessionReanalyzer.reanalyze(
        session: rawSession,
        assets: tamperedRawSessionAssets,
        assetsDirectoryURL: rawSessionStore.assetsDirectoryURL,
        microphoneCalibration: [
            .init(frequencyHz: 10, magnitudeDB: 0, phaseDegrees: 0),
            .init(frequencyHz: 24_000, magnitudeDB: 0, phaseDegrees: 0)
        ],
        lowFrequencyRole: false
    )
    require(false, "tampered raw ESS checksum was accepted")
} catch {
    require(error.localizedDescription.contains("SHA-256"),
            "tampered raw ESS rejection did not explain checksum failure")
}

var drcFrequencies: [Double] = []
var drcFrequency = 20.0
while drcFrequency <= 20_000 {
    drcFrequencies.append(drcFrequency)
    drcFrequency *= pow(2, 1.0 / 12.0)
}
func drcResponse(_ magnitude: (Double) -> Double) -> [CalibrationFrequencyPoint] {
    drcFrequencies.map {
        .init(frequencyHz: $0, magnitudeDB: magnitude($0), phaseDegrees: 0)
    }
}
let flatDRCConfiguration = MinimumPhaseDRCConfiguration(
    sampleRate: 48_000,
    tapCount: 2_048,
    lowerCorrectionFrequencyHz: 30,
    upperCorrectionFrequencyHz: 18_000,
    maximumBoostDB: 4,
    maximumCutDB: 10,
    targetCurve: .flat
)
let logarithmicTarget = DRCTargetCurve(points: [
    .init(frequencyHz: 100, gainDB: 0),
    .init(frequencyHz: 10_000, gainDB: -4)
])
require(abs(logarithmicTarget.gainDB(at: 1_000) + 2) < 0.000_1,
        "DRC target curve interpolation is not logarithmic in frequency")
let flatDRCResult = try MinimumPhaseDRCSolver.design(
    measuredResponse: drcResponse { _ in 0 },
    configuration: flatDRCConfiguration
)
require(flatDRCResult.coefficients.count == 2_048
            && abs(flatDRCResult.coefficients[0] - 1) < 0.000_1,
        "flat minimum-phase fixture did not produce a delta FIR")
require(flatDRCResult.coefficients.dropFirst().map { abs($0) }.max() ?? 0 < 0.000_1,
        "flat minimum-phase fixture produced a non-delta tail")
require(flatDRCResult.maximumPredictionErrorDB < 0.01
            && flatDRCResult.requiredInputTrimDB == 0,
        "flat minimum-phase fixture failed prediction/headroom null")
require(MinimumPhaseDRCSolver.requiredInputTrimDB(
            maximumDesignedBoostDB: 0,
            maximumRealizedBoostDB: 0.045234663,
            headroomSafetyDB: 1
        ) == 0,
        "sub-threshold realized boost incorrectly required attenuation")
require(abs(MinimumPhaseDRCSolver.requiredInputTrimDB(
            maximumDesignedBoostDB: 0,
            maximumRealizedBoostDB: 0.051,
            headroomSafetyDB: 1
        ) + 1.051) < 1.0e-9,
        "above-threshold realized boost did not include safety headroom")
require(!FIRHeadroomPolicy(inputTrimDB: 0, maximumDesignedBoostDB: 0.045234663)
            .hasNominalBoostCoverage,
        "playback headroom silently ignored a real sub-threshold FIR gain")
require(FIRHeadroomPolicy(inputTrimDB: -0.045234663, maximumDesignedBoostDB: 0.045234663)
            .hasNominalBoostCoverage,
        "playback headroom rejected exact numerical-residue coverage")
require(!FIRHeadroomPolicy(inputTrimDB: 0, maximumDesignedBoostDB: 0.051)
            .hasNominalBoostCoverage,
        "playback headroom accepted uncovered above-threshold boost")
require(FIRHeadroomPolicy(inputTrimDB: -1.051, maximumDesignedBoostDB: 0.051)
            .hasNominalBoostCoverage,
        "playback headroom rejected covered above-threshold boost")

let broadPeakResponse = drcResponse { frequency in
    let octaves = log2(frequency / 200)
    return 6 * exp(-0.5 * pow(octaves / 0.55, 2))
}
let broadPeakResult = try MinimumPhaseDRCSolver.design(
    measuredResponse: broadPeakResponse,
    configuration: flatDRCConfiguration
)
let offGridPredictionIndex = broadPeakResponse.indices.min(by: {
    abs(broadPeakResponse[$0].frequencyHz - 213) < abs(broadPeakResponse[$1].frequencyHz - 213)
})!
let offGridFrequency = broadPeakResponse[offGridPredictionIndex].frequencyHz
let offGridOmega = 2 * Double.pi * offGridFrequency / broadPeakResult.sampleRate
var offGridReal = 0.0
var offGridImaginary = 0.0
for (index, coefficient) in broadPeakResult.coefficients.enumerated() {
    let phase = offGridOmega * Double(index)
    offGridReal += Double(coefficient) * cos(phase)
    offGridImaginary -= Double(coefficient) * sin(phase)
}
let independentlyPredictedMagnitude = broadPeakResponse[offGridPredictionIndex].magnitudeDB
    + 20 * log10(max(1.0e-15, hypot(offGridReal, offGridImaginary)))
require(abs(independentlyPredictedMagnitude
            - broadPeakResult.predictedResponse[offGridPredictionIndex].magnitudeDB) < 0.001,
        "DRC prediction rounded an off-grid measurement frequency to an FFT bin")
require(broadPeakResult.maximumPredictionErrorFrequencyHz.isFinite,
        "DRC prediction did not report the maximum-error frequency")
var regularizedConfiguration = flatDRCConfiguration
regularizedConfiguration.regularization = .init(lowFrequencyStrength: 0, highFrequencyStrength: 0)
let zeroStrengthResult = try MinimumPhaseDRCSolver.design(
    measuredResponse: broadPeakResponse, configuration: regularizedConfiguration)
require(abs(zeroStrengthResult.coefficients[0] - 1) < 1e-6
            && zeroStrengthResult.coefficients.dropFirst().allSatisfy { abs($0) < 1e-6 },
        "zero regularization strength must preserve unity, even on a nonflat room")
regularizedConfiguration.regularization = .init(lowFrequencyStrength: 1, highFrequencyStrength: 1)
let fullStrengthResult = try MinimumPhaseDRCSolver.design(
    measuredResponse: broadPeakResponse, configuration: regularizedConfiguration)
require(fullStrengthResult.coefficients == broadPeakResult.coefficients,
        "unit strength must reproduce legacy coefficients exactly")
require(fullStrengthResult.configurationChecksum != broadPeakResult.configurationChecksum,
        "explicit regularization policy must be bound to the design receipt")
let regularization = DRCMagnitudeRegularization()
require(regularization.strength(at: 100) == 1
            && regularization.strength(at: 10_000) == 0.25
            && abs(regularization.strength(at: sqrt(200 * 2_000)) - 0.625) < 1e-9,
        "frequency-dependent correction strength is not logarithmic")
var segmentedRegularization = DRCMagnitudeRegularization()
segmentedRegularization.strengthPoints = [
    .init(frequencyHz: 20, strength: 1),
    .init(frequencyHz: 200, strength: 0.75),
    .init(frequencyHz: 1_000, strength: 0.5),
    .init(frequencyHz: 5_000, strength: 0.25),
    .init(frequencyHz: 20_000, strength: 0.1)
]
require(segmentedRegularization.isValid
            && segmentedRegularization.strength(at: 20) == 1
            && segmentedRegularization.strength(at: 1_000) == 0.5
            && segmentedRegularization.strength(at: 20_000) == 0.1
            && segmentedRegularization.strength(at: sqrt(200 * 1_000)) > 0.5
            && segmentedRegularization.strength(at: sqrt(200 * 1_000)) < 0.75,
        "segmented correction strength did not interpolate on log frequency")
let segmentedRoundTrip = try decoder.decode(DRCMagnitudeRegularization.self,
    from: encoder.encode(segmentedRegularization))
require(segmentedRoundTrip == segmentedRegularization,
        "segmented correction strength was lost during persistence")
let regularizedRoundTrip = try decoder.decode(MinimumPhaseDRCConfiguration.self,
    from: encoder.encode(regularizedConfiguration))
require(regularizedRoundTrip == regularizedConfiguration,
        "regularization was lost while saving a design")
let legacyConfigRoundTrip = try decoder.decode(MinimumPhaseDRCConfiguration.self,
    from: encoder.encode(flatDRCConfiguration))
require(legacyConfigRoundTrip.regularization == nil,
        "legacy config without regularization must retain its old behavior")
regularizedConfiguration.regularization?.highFrequencyStrength = .nan
do {
    _ = try MinimumPhaseDRCSolver.design(measuredResponse: broadPeakResponse,
                                        configuration: regularizedConfiguration)
    require(false, "non-finite correction strength was accepted")
} catch { }
let peakInput = broadPeakResponse.min(by: { abs($0.frequencyHz - 200) < abs($1.frequencyHz - 200) })!
let peakOutput = broadPeakResult.predictedResponse.min(by: {
    abs($0.frequencyHz - 200) < abs($1.frequencyHz - 200)
})!
require(abs(peakOutput.magnitudeDB) < abs(peakInput.magnitudeDB) * 0.25,
        "bounded solver did not reduce a broad response peak")
require(broadPeakResult.maximumDesignedCutDB <= 10.001
            && broadPeakResult.maximumDesignedBoostDB < 0.1,
        "broad peak fixture violated cut/boost limits")

let broadTroughResponse = drcResponse { frequency in
    (300...3_000).contains(frequency) ? -10 : 0
}
let broadTroughResult = try MinimumPhaseDRCSolver.design(
    measuredResponse: broadTroughResponse,
    configuration: flatDRCConfiguration
)
require(broadTroughResult.maximumDesignedBoostDB <= 4.001
            && broadTroughResult.maximumDesignedBoostDB >= 3.9,
        "minimum-phase solver violated maximum boost")
require(broadTroughResult.requiredInputTrimDB
            <= -(broadTroughResult.maximumRealizedBoostDB + 1) + 0.001,
        "minimum-phase solver headroom did not cover realized boost plus safety margin")

let nullFrequency = drcFrequencies.min(by: { abs($0 - 1_000) < abs($1 - 1_000) })!
let deepNullResponse = drcResponse { frequency in
    abs(frequency - nullFrequency) < 0.001 ? -20 : 0
}
let deepNullResult = try MinimumPhaseDRCSolver.design(
    measuredResponse: deepNullResponse,
    configuration: flatDRCConfiguration
)
let nullCorrection = deepNullResult.requestedCorrectionResponse.first {
    abs($0.frequencyHz - nullFrequency) < 0.001
}!
require(deepNullResult.deepNullSuppressedPointCount >= 1
            && abs(nullCorrection.magnitudeDB) < 0.001,
        "minimum-phase solver attempted to boost a deep narrow null")

let spatialNullResponse = drcResponse { frequency in
    abs(log2(frequency / nullFrequency)) < 0.02 ? -5 : 0
}
let spatialStandardDeviations = spatialNullResponse.map { point in
    abs(log2(point.frequencyHz / nullFrequency)) < 0.02 ? 4.0 : 0.0
}
let spatialNullResult = try MinimumPhaseDRCSolver.design(
    measuredResponse: spatialNullResponse,
    configuration: flatDRCConfiguration,
    spatialStandardDeviationsDB: spatialStandardDeviations
)
let spatialNullCorrection = spatialNullResult.requestedCorrectionResponse.first {
    abs($0.frequencyHz - nullFrequency) < 0.001
}!
require(spatialNullResult.nullClassification.spatiallyUnstablePointCount >= 1
            && abs(spatialNullCorrection.magnitudeDB) < 0.001,
        "spatially unstable null was not suppressed by the minimum-phase solver")
do {
    _ = try MinimumPhaseDRCSolver.design(
        measuredResponse: spatialNullResponse,
        configuration: flatDRCConfiguration,
        spatialStandardDeviationsDB: [0]
    )
    require(false, "misaligned spatial standard deviation data was accepted")
} catch {
    require(error.localizedDescription.contains("空間標準差"),
            "misaligned spatial standard deviation rejection lacked context")
}
require(flatDRCResult.maximumPredictionErrorDB < 0.01
            && broadPeakResult.maximumPredictionErrorDB < 0.5
            && broadTroughResult.maximumPredictionErrorDB < 1.0,
        "truncated minimum-phase FIR prediction exceeded tolerance")

var edgeConfiguration = flatDRCConfiguration
edgeConfiguration.lowerCorrectionFrequencyHz = 100
edgeConfiguration.upperCorrectionFrequencyHz = 10_000
edgeConfiguration.transitionWidthOctaves = 0.5
let edgeResult = try MinimumPhaseDRCSolver.design(
    measuredResponse: drcResponse { _ in -6 },
    configuration: edgeConfiguration
)
let lowerEdgeCorrection = edgeResult.requestedCorrectionResponse.min(by: {
    abs($0.frequencyHz - 100) < abs($1.frequencyHz - 100)
})!.magnitudeDB
let interiorCorrection = edgeResult.requestedCorrectionResponse.min(by: {
    abs($0.frequencyHz - 300) < abs($1.frequencyHz - 300)
})!.magnitudeDB
require(lowerEdgeCorrection < 0.5 && interiorCorrection > 3.9,
        "minimum-phase correction-band transition was not reflected in requested response")

do {
    _ = try MinimumPhaseDRCSolver.design(
        measuredResponse: Array(drcResponse { _ in 0 }.reversed()),
        configuration: flatDRCConfiguration
    )
    require(false, "minimum-phase solver accepted unsorted measured response")
} catch {
    require(error.localizedDescription.contains("嚴格遞增"),
            "minimum-phase solver rejection did not explain invalid frequency order")
}

var admittedDRCConfiguration = MinimumPhaseDRCConfiguration(
    sampleRate: pilotSession.sampleRate,
    tapCount: 2_048,
    lowerCorrectionFrequencyHz: 30,
    upperCorrectionFrequencyHz: 18_000,
    maximumBoostDB: 4,
    maximumCutDB: 10,
    targetCurve: .flat
)
admittedDRCConfiguration.regularization = .init()
let admittedDRCResult = try MinimumPhaseDRCSolver.design(
    measuredResponse: pilotReanalysis.repeatabilityFrequencyResponse,
    configuration: admittedDRCConfiguration
)
let admittedSpeaker = PhysicalSpeaker(
    id: pilotSession.physicalSpeakerID,
    name: "Pilot Fixture Speaker",
    endpointBinding: pilotSession.endpointBinding,
    role: .frontLeft
)
let admittedPlan = try MinimumPhaseFIRAdmission.validate(
    session: pilotSession,
    speaker: admittedSpeaker,
    exitGateReport: exitGatePass,
    reanalysisReport: pilotReanalysis,
    configuration: admittedDRCConfiguration,
    result: admittedDRCResult
)
require(admittedPlan.coefficients == admittedDRCResult.coefficients,
        "minimum-phase FIR admission changed coefficients")
require(admittedPlan.designProvenance.sourceResponseChecksum
            == admittedDRCResult.sourceResponseChecksum
            && admittedPlan.designProvenance.configurationChecksum
                == admittedDRCResult.configurationChecksum,
        "minimum-phase FIR admission lost deterministic solver bindings")
require(admittedPlan.designProvenance.requiredInputTrimDB
            == admittedDRCResult.requiredInputTrimDB,
        "minimum-phase FIR admission lost required headroom")

let admittedStoredCoefficient = try coefficientStore.writeFIRCoefficientAsset(
    coefficients: admittedPlan.coefficients,
    sampleRate: admittedPlan.sampleRate,
    displayName: "Admitted Minimum Phase",
    endpointID: "fixture-device#1"
)
let admittedReload = try FIRCoefficientAssetCodec.load(
    from: coefficientStore.assetsDirectoryURL
        .appendingPathComponent(admittedStoredCoefficient.metadata.storedFilename),
    expectedChecksum: admittedStoredCoefficient.asset.checksum,
    expectedSampleRate: admittedPlan.sampleRate,
    expectedTapCount: admittedPlan.coefficients.count
)
require(admittedReload.coefficients == admittedPlan.coefficients,
        "admitted minimum-phase FIR did not survive binary re-encode/decode")
let admittedFilter = FIRFilterProvenance(
    id: .init(rawValue: "admitted-minimum-phase"),
    physicalSpeakerID: admittedPlan.physicalSpeakerID,
    endpointBinding: admittedPlan.endpointBinding,
    sampleRate: admittedPlan.sampleRate,
    measurementSessionID: admittedPlan.measurementSessionID,
    microphoneCalibrationAssetID: admittedPlan.microphoneCalibrationAssetID,
    solverVersion: MinimumPhaseFIRAdmission.solverVersion,
    coefficientAssetID: admittedStoredCoefficient.metadata.id,
    coefficientChecksum: admittedStoredCoefficient.asset.checksum,
    tapCount: admittedStoredCoefficient.asset.tapCount,
    minimumPhaseDesign: admittedPlan.designProvenance,
    createdAt: provenanceDate.addingTimeInterval(120)
)
var isolatedBase = FIRBankPlanner.makePlan(speakers: [admittedSpeaker], filters: [admittedFilter],
    availableCoefficientAssetIDs: [admittedFilter.coefficientAssetID],
    sampleRate: admittedFilter.sampleRate)
var extraLane = isolatedBase.lanes[0]
extraLane.speakerID = .init(rawValue: "not-selected-speaker")
extraLane.endpointBinding.channel += 1
extraLane.filterID = .init(rawValue: "unrelated-old-filter")
isolatedBase.lanes.append(extraLane)
let isolatedPlan = SingleSpeakerDRCPlaybackPlanner.makePlan(base: isolatedBase,
    filter: admittedFilter, assetValidated: true, sourceEligible: true)
let admittedPlaybackTrim = min(
    admittedPlan.designProvenance.requiredInputTrimDB,
    -max(0, max(admittedPlan.designProvenance.maximumDesignedBoostDB,
                admittedPlan.designProvenance.maximumRealizedBoostDB))
)
require(isolatedPlan.canLoad && isolatedPlan.correctionLaneCount == 1
            && isolatedPlan.lanes[1].mode == .latencyMatchedDelta
            && isolatedPlan.lanes[1].filterID == nil && isolatedPlan.lanes[1].headroomTrimDB == 0
            && isolatedPlan.lanes[0].headroomTrimDB == admittedPlaybackTrim,
        "single-speaker verification leaked another filter or changed its receipt trim")
require(!SingleSpeakerDRCPlaybackPlanner.makePlan(base: isolatedBase, filter: admittedFilter,
    assetValidated: false, sourceEligible: true).canLoad,
    "single-speaker verification accepted an unvalidated asset")
require(!SingleSpeakerDRCPlaybackPlanner.makePlan(base: isolatedBase, filter: admittedFilter,
    assetValidated: true, sourceEligible: false).canLoad,
    "single-speaker verification bypassed raw source evidence")
var wrongRateIsolatedBase = isolatedBase
wrongRateIsolatedBase.sampleRate = admittedFilter.sampleRate / 2
require(!SingleSpeakerDRCPlaybackPlanner.makePlan(base: wrongRateIsolatedBase, filter: admittedFilter,
    assetValidated: true, sourceEligible: true).canLoad,
    "single-speaker verification accepted an incompatible sample rate")
var blockedIsolatedBase = isolatedBase
blockedIsolatedBase.issues.append(.init(id: "duplicate-endpoint", message: "fixture", isBlocking: true))
require(!SingleSpeakerDRCPlaybackPlanner.makePlan(base: blockedIsolatedBase, filter: admittedFilter,
    assetValidated: true, sourceEligible: true).canLoad,
    "single-speaker selection must not discard existing topology failures")
var pairOlder = pilotSession
pairOlder.id = .init(rawValue: "older")
pairOlder.createdAt = provenanceDate
var pairMiddle = pilotSession
pairMiddle.id = .init(rawValue: "middle")
pairMiddle.createdAt = provenanceDate.addingTimeInterval(1)
var pairNewest = pilotSession
pairNewest.id = .init(rawValue: "newest-failed-take")
pairNewest.createdAt = provenanceDate.addingTimeInterval(2)
require(ESSRepeatabilityAnalyzer.latestPair(in: [pairNewest, pairOlder, pairMiddle]).map(\.id)
            == [pairNewest.id, pairMiddle.id],
        "repeatability retry policy must retain newest take without looking at pass status")
let admittedWorkspace = CalibrationWorkspace(
    profiles: [CalibrationProfile(assets: [admittedStoredCoefficient.metadata])],
    physicalSpeakers: [admittedSpeaker],
    measurementPositions: [MeasurementPosition(
        id: pilotSession.measurementPositionID,
        name: "Pilot Position"
    )],
    measurementSessions: [pilotSession],
    firFilters: [admittedFilter]
)
let admittedWorkspaceRoundTrip = try CalibrationConfigurationStore.decoder.decode(
    CalibrationWorkspace.self,
    from: CalibrationConfigurationStore.encoder.encode(admittedWorkspace)
)
require(admittedWorkspaceRoundTrip.schemaVersion == 8
            && admittedWorkspaceRoundTrip.firFilters.first?.minimumPhaseDesign
                == admittedPlan.designProvenance,
        "schema 7 minimum-phase design provenance did not round trip")

do {
    _ = try MinimumPhaseFIRAdmission.validate(
        session: pilotSession,
        speaker: admittedSpeaker,
        exitGateReport: exitGateMissingReport,
        reanalysisReport: pilotReanalysis,
        configuration: admittedDRCConfiguration,
        result: admittedDRCResult
    )
    require(false, "minimum-phase FIR admission accepted a failed exit gate")
} catch let error as MinimumPhaseFIRAdmissionError {
    require(error == .exitGateNotPassed,
            "failed exit gate was rejected for the wrong reason")
}
var reboundSpeaker = admittedSpeaker
reboundSpeaker.endpointBinding = .init(deviceUID: "replacement-device", channel: 1)
do {
    _ = try MinimumPhaseFIRAdmission.validate(
        session: pilotSession,
        speaker: reboundSpeaker,
        exitGateReport: exitGatePass,
        reanalysisReport: pilotReanalysis,
        configuration: admittedDRCConfiguration,
        result: admittedDRCResult
    )
    require(false, "minimum-phase FIR admission accepted an endpoint changed after measurement")
} catch let error as MinimumPhaseFIRAdmissionError {
    require(error == .endpointBindingChanged,
            "changed endpoint was rejected for the wrong reason")
}
var changedResponseReport = pilotReanalysis
changedResponseReport.frequencyResponse[0].magnitudeDB += 0.25
if var correction = changedResponseReport.clockDriftCorrection {
    correction.correctedFrequencyResponse[0].magnitudeDB += 0.25
    changedResponseReport.clockDriftCorrection = correction
}
do {
    _ = try MinimumPhaseFIRAdmission.validate(
        session: pilotSession,
        speaker: admittedSpeaker,
        exitGateReport: exitGatePass,
        reanalysisReport: changedResponseReport,
        configuration: admittedDRCConfiguration,
        result: admittedDRCResult
    )
    require(false, "minimum-phase FIR admission accepted a stale source response")
} catch let error as MinimumPhaseFIRAdmissionError {
    require(error == .staleSourceResponse,
            "stale source response was rejected for the wrong reason")
}
var changedDRCConfiguration = admittedDRCConfiguration
changedDRCConfiguration.maximumCutDB += 0.5
do {
    _ = try MinimumPhaseFIRAdmission.validate(
        session: pilotSession,
        speaker: admittedSpeaker,
        exitGateReport: exitGatePass,
        reanalysisReport: pilotReanalysis,
        configuration: changedDRCConfiguration,
        result: admittedDRCResult
    )
    require(false, "minimum-phase FIR admission accepted stale solver settings")
} catch let error as MinimumPhaseFIRAdmissionError {
    require(error == .staleConfiguration,
            "stale solver settings were rejected for the wrong reason")
}
var nonFiniteDRCResult = admittedDRCResult
nonFiniteDRCResult.coefficients[0] = .nan
do {
    _ = try MinimumPhaseFIRAdmission.validate(
        session: pilotSession,
        speaker: admittedSpeaker,
        exitGateReport: exitGatePass,
        reanalysisReport: pilotReanalysis,
        configuration: admittedDRCConfiguration,
        result: nonFiniteDRCResult
    )
    require(false, "minimum-phase FIR admission accepted NaN coefficients")
} catch let error as MinimumPhaseFIRAdmissionError {
    require(error == .invalidCoefficients,
            "NaN coefficients were rejected for the wrong reason")
}
var unsafeTrimDRCResult = admittedDRCResult
unsafeTrimDRCResult.requiredInputTrimDB = 0
if max(unsafeTrimDRCResult.maximumDesignedBoostDB,
       unsafeTrimDRCResult.maximumRealizedBoostDB) <= 0.05 {
    unsafeTrimDRCResult.maximumRealizedBoostDB = 3
}
do {
    _ = try MinimumPhaseFIRAdmission.validate(
        session: pilotSession,
        speaker: admittedSpeaker,
        exitGateReport: exitGatePass,
        reanalysisReport: pilotReanalysis,
        configuration: admittedDRCConfiguration,
        result: unsafeTrimDRCResult
    )
    require(false, "minimum-phase FIR admission accepted insufficient headroom")
} catch let error as MinimumPhaseFIRAdmissionError {
    require(error == .unsafeHeadroom,
            "unsafe headroom was rejected for the wrong reason")
}
var inaccurateDRCResult = admittedDRCResult
inaccurateDRCResult.maximumPredictionErrorDB = 1.01
do {
    _ = try MinimumPhaseFIRAdmission.validate(
        session: pilotSession,
        speaker: admittedSpeaker,
        exitGateReport: exitGatePass,
        reanalysisReport: pilotReanalysis,
        configuration: admittedDRCConfiguration,
        result: inaccurateDRCResult
    )
    require(false, "minimum-phase FIR admission accepted prediction error above 1 dB")
} catch let error as MinimumPhaseFIRAdmissionError {
    require(error == .predictionToleranceExceeded,
            "prediction tolerance was rejected for the wrong reason")
}

let admittedAssetValidation = FIRCoefficientAssetCatalog.validate(
    filters: [admittedFilter],
    calibrationAssets: [admittedStoredCoefficient.metadata],
    assetsDirectoryURL: coefficientStore.assetsDirectoryURL
)
require(admittedAssetValidation.first?.isValid == true,
        "admitted minimum-phase asset failed catalog checksum validation")
let oldAdmittedFilter = FIRFilterProvenance(
    id: .init(rawValue: "older-minimum-phase"),
    physicalSpeakerID: admittedFilter.physicalSpeakerID,
    endpointBinding: admittedFilter.endpointBinding,
    sampleRate: admittedFilter.sampleRate,
    measurementSessionID: admittedFilter.measurementSessionID,
    microphoneCalibrationAssetID: admittedFilter.microphoneCalibrationAssetID,
    solverVersion: admittedFilter.solverVersion,
    coefficientAssetID: admittedFilter.coefficientAssetID,
    coefficientChecksum: admittedFilter.coefficientChecksum,
    tapCount: admittedFilter.tapCount,
    minimumPhaseDesign: admittedFilter.minimumPhaseDesign,
    createdAt: admittedFilter.createdAt.addingTimeInterval(-60)
)
let newestCorrectionPlan = FIRBankPlanner.makePlan(
    speakers: [admittedSpeaker],
    filters: [oldAdmittedFilter, admittedFilter],
    availableCoefficientAssetIDs: [admittedStoredCoefficient.metadata.id],
    sampleRate: admittedFilter.sampleRate,
    headroomPolicy: .init(
        inputTrimDB: admittedPlan.designProvenance.requiredInputTrimDB,
        maximumDesignedBoostDB: admittedPlan.designProvenance.maximumRealizedBoostDB
    )
)
require(newestCorrectionPlan.lanes.first?.filterID == admittedFilter.id,
        "FIR bank did not select the newest compatible solver filter")
guard let admittedValidatedAsset = admittedAssetValidation.first?.validatedAsset else {
    fatalError("missing validated FIR asset for common pre-trim test")
}
guard let commonPreTrim = FIRCommonPreTrimPlanner.recommend(
    plan: newestCorrectionPlan,
    validatedAssets: [admittedFilter.id: admittedValidatedAsset],
    safetyMarginDB: 1
) else {
    fatalError("common FIR pre-trim recommendation was not produced")
}
let commonTrimPlan = FIRCommonPreTrimPlanner.applying(commonPreTrim, to: newestCorrectionPlan)
require(commonPreTrim.inputTrimDB
            <= -(commonPreTrim.maximumFIRPeakBoostDB + 1) + 0.000_1
            && commonPreTrim.limitingFilterID == admittedFilter.id
            && commonTrimPlan.lanes.allSatisfy {
                abs($0.headroomTrimDB - commonPreTrim.inputTrimDB) < 0.000_1
            }
            && commonTrimPlan.headroomPolicy.hasNominalBoostCoverage,
        "common pre-trim did not cover the validated FIR peak plus safety margin")
let admittedVerificationDeployment = FIRPlaybackDeployment(
    sampleRate: admittedFilter.sampleRate,
    bufferFrames: 256,
    outputDeviceUIDs: [admittedFilter.endpointBinding.deviceUID],
    maximumTapCount: admittedFilter.tapCount,
    partitionSize: 256,
    headroomGain: Float(pow(
        10,
        admittedPlan.designProvenance.requiredInputTrimDB / 20
    )),
    evidenceID: UUID(),
    evidenceChecksum: String(repeating: "b", count: 64),
    lanes: [FIRPlaybackLaneDeployment(
        logicalOutputIndex: 0,
        lane: newestCorrectionPlan.lanes[0],
        coefficients: admittedPlan.coefficients
    )]
)
let stagingContext = try FIRVerificationStagingValidator.validate(
    filter: admittedFilter,
    sourceSession: pilotSession,
    deployment: admittedVerificationDeployment
)
require(stagingContext.logicalOutputIndex == 0
            && stagingContext.coefficientChecksum == admittedFilter.coefficientChecksum
            && abs(stagingContext.inputTrimDB
                - admittedPlan.designProvenance.requiredInputTrimDB) < 0.001,
        "valid staged FIR did not pass before/after staging admission")
var wrongCoefficientDeployment = admittedVerificationDeployment
wrongCoefficientDeployment.lanes[0].coefficients[0] += 0.001
do {
    _ = try FIRVerificationStagingValidator.validate(
        filter: admittedFilter,
        sourceSession: pilotSession,
        deployment: wrongCoefficientDeployment
    )
    require(false, "FIR verification accepted staged coefficient bytes with the wrong checksum")
} catch let error as FIRVerificationStagingError {
    require(error == .coefficientMismatch,
            "staged coefficient mismatch was rejected for the wrong reason")
}
var unsafeVerificationDeployment = admittedVerificationDeployment
unsafeVerificationDeployment.lanes[0].lane.headroomTrimDB = 0
if admittedPlan.designProvenance.requiredInputTrimDB < -0.02 {
    do {
        _ = try FIRVerificationStagingValidator.validate(
            filter: admittedFilter,
            sourceSession: pilotSession,
            deployment: unsafeVerificationDeployment
        )
        require(false, "FIR verification accepted insufficient staged headroom")
    } catch let error as FIRVerificationStagingError {
        require(error == .unsafeHeadroom,
                "insufficient staged headroom was rejected for the wrong reason")
    }
}
var missingLaneDeployment = admittedVerificationDeployment
missingLaneDeployment.lanes = []
do {
    _ = try FIRVerificationStagingValidator.validate(
        filter: admittedFilter,
        sourceSession: pilotSession,
        deployment: missingLaneDeployment
    )
    require(false, "FIR verification accepted a deployment without its correction lane")
} catch let error as FIRVerificationStagingError {
    require(error == .correctionLaneMissing,
            "missing staged correction lane was rejected for the wrong reason")
}

var verifiedAfterSession = pilotSession
verifiedAfterSession.id = .init(rawValue: "minimum-phase-after")
verifiedAfterSession.rawAssetIDs = [UUID(), UUID(), UUID()]
verifiedAfterSession.appliedFIRFilterID = admittedFilter.id
verifiedAfterSession.appliedFIRCoefficientChecksum = admittedFilter.coefficientChecksum
verifiedAfterSession.appliedFIRWetMix = 1
verifiedAfterSession.appliedFIRInputTrimDB = admittedPlan.designProvenance.requiredInputTrimDB
verifiedAfterSession.verificationSourceSessionID = pilotSession.id
require(ESSRepeatabilityAnalyzer.groupID(for: verifiedAfterSession)
            != ESSRepeatabilityAnalyzer.groupID(for: pilotSession),
        "applied-FIR after session was grouped with uncorrected solver input")
var verifiedAfterReanalysis = pilotReanalysis
verifiedAfterReanalysis.sessionID = verifiedAfterSession.id
verifiedAfterReanalysis.quality.capturePeakDBFS = -6
verifiedAfterReanalysis.quality.clippedSampleCount = 0
verifiedAfterReanalysis.quality.signalToNoiseDB = 40
let verificationTrim = admittedPlan.designProvenance.requiredInputTrimDB
let sourceNormalizedResponse = pilotReanalysis.repeatabilityFrequencyResponse
let sourceAbsoluteResponse = pilotReanalysis.spatialMagnitudeResponse
let verifiedAbsoluteResponse = zip(
    zip(sourceAbsoluteResponse, admittedDRCResult.predictedResponse),
    sourceNormalizedResponse
).map { item in
    let sourceAbsolute = item.0.0
    let predicted = item.0.1
    let sourceNormalized = item.1
    return CalibrationFrequencyPoint(
        frequencyHz: sourceAbsolute.frequencyHz,
        magnitudeDB: sourceAbsolute.magnitudeDB
            + (predicted.magnitudeDB - sourceNormalized.magnitudeDB)
            + verificationTrim,
        phaseDegrees: predicted.phaseDegrees
    )
}
if var correction = verifiedAfterReanalysis.clockDriftCorrection {
    correction.correctedFrequencyResponse = admittedDRCResult.predictedResponse
    correction.unnormalizedFrequencyResponse = verifiedAbsoluteResponse
    verifiedAfterReanalysis.clockDriftCorrection = correction
} else {
    verifiedAfterReanalysis.frequencyResponse = admittedDRCResult.predictedResponse
    verifiedAfterReanalysis.unnormalizedFrequencyResponse = verifiedAbsoluteResponse
}
let beforeAfterPass = try BeforeAfterDRCVerifier.evaluate(
    filter: admittedFilter,
    sourceSession: pilotSession,
    sourceReanalysis: pilotReanalysis,
    sourceExitGate: exitGatePass,
    afterSession: verifiedAfterSession,
    afterReanalysis: verifiedAfterReanalysis
)
require(beforeAfterPass.passed,
        "synthetic acoustic after response matching the solver prediction failed verification")
require(beforeAfterPass.predictionAgreementRMSDB < 0.001
            && beforeAfterPass.levelShiftErrorDB < 0.001,
        "before/after verifier did not separate response shape from headroom level shift")
require(beforeAfterPass.actionableFrequencyPointCount >= 8
            && beforeAfterPass.actionableFrequencyPointCount
                <= beforeAfterPass.evaluatedFrequencyPointCount,
        "before/after verifier did not expose its actionable correction population")
require(beforeAfterPass.afterTargetErrorRMSDB
            < beforeAfterPass.beforeTargetErrorRMSDB,
        "before/after verifier did not measure movement toward target")

var verifiedAfterSession2 = verifiedAfterSession
verifiedAfterSession2.id = .init(rawValue: "minimum-phase-after-2")
verifiedAfterSession2.rawAssetIDs = [UUID(), UUID(), UUID()]
verifiedAfterSession2.createdAt = verifiedAfterSession.createdAt.addingTimeInterval(1)
var verifiedAfterReanalysis2 = verifiedAfterReanalysis
verifiedAfterReanalysis2.sessionID = verifiedAfterSession2.id
if var correction = verifiedAfterReanalysis2.clockDriftCorrection {
    correction.correctedArrivalMilliseconds += 0.04
    correction.correctedFrequencyResponse = correction.correctedFrequencyResponse.map {
        .init(
            frequencyHz: $0.frequencyHz,
            magnitudeDB: $0.magnitudeDB + 0.1,
            phaseDegrees: $0.phaseDegrees
        )
    }
    verifiedAfterReanalysis2.clockDriftCorrection = correction
} else {
    verifiedAfterReanalysis2.arrivalMilliseconds += 0.04
    verifiedAfterReanalysis2.frequencyResponse = verifiedAfterReanalysis2.frequencyResponse.map {
        .init(
            frequencyHz: $0.frequencyHz,
            magnitudeDB: $0.magnitudeDB + 0.1,
            phaseDegrees: $0.phaseDegrees
        )
    }
}
let singleSpeakerExitPass = SingleSpeakerDRCExitGateAnalyzer.evaluate(
    filter: admittedFilter,
    sourceSession: pilotSession,
    sourceReanalysis: pilotReanalysis,
    sourceExitGate: exitGatePass,
    afterSessions: [verifiedAfterSession, verifiedAfterSession2],
    afterReanalysisReports: [
        verifiedAfterSession.id: verifiedAfterReanalysis,
        verifiedAfterSession2.id: verifiedAfterReanalysis2
    ]
)
require(singleSpeakerExitPass.passed
            && singleSpeakerExitPass.individualReports.count == 2
            && singleSpeakerExitPass.repeatabilityReport?.passed == true,
        "two independent repeatable synthetic after captures did not close the 0.11 gate")
require(singleSpeakerExitPass.targetErrorRMSRangeDB != nil
            && singleSpeakerExitPass.observedLevelShiftRangeDB != nil,
        "0.11 gate did not expose cross-run stability metrics")
let singleSpeakerExitNeedsRepeat = SingleSpeakerDRCExitGateAnalyzer.evaluate(
    filter: admittedFilter,
    sourceSession: pilotSession,
    sourceReanalysis: pilotReanalysis,
    sourceExitGate: exitGatePass,
    afterSessions: [verifiedAfterSession],
    afterReanalysisReports: [verifiedAfterSession.id: verifiedAfterReanalysis]
)
require(!singleSpeakerExitNeedsRepeat.passed
            && singleSpeakerExitNeedsRepeat.failureReasons.contains(where: {
                $0.contains("需要最新 2 次")
            }),
        "0.11 exit gate accepted only one after capture")
var reusedAssetAfterSession = verifiedAfterSession2
reusedAssetAfterSession.rawAssetIDs = verifiedAfterSession.rawAssetIDs
let singleSpeakerExitReusedAsset = SingleSpeakerDRCExitGateAnalyzer.evaluate(
    filter: admittedFilter,
    sourceSession: pilotSession,
    sourceReanalysis: pilotReanalysis,
    sourceExitGate: exitGatePass,
    afterSessions: [verifiedAfterSession, reusedAssetAfterSession],
    afterReanalysisReports: [
        verifiedAfterSession.id: verifiedAfterReanalysis,
        reusedAssetAfterSession.id: verifiedAfterReanalysis2
    ]
)
require(!singleSpeakerExitReusedAsset.passed
            && singleSpeakerExitReusedAsset.failureReasons.contains(where: {
                $0.contains("重用了 raw capture asset")
            }),
        "0.11 exit gate accepted reused raw capture assets")
let singleSpeakerExitMissingReanalysis = SingleSpeakerDRCExitGateAnalyzer.evaluate(
    filter: admittedFilter,
    sourceSession: pilotSession,
    sourceReanalysis: pilotReanalysis,
    sourceExitGate: exitGatePass,
    afterSessions: [verifiedAfterSession, verifiedAfterSession2],
    afterReanalysisReports: [verifiedAfterSession.id: verifiedAfterReanalysis]
)
require(!singleSpeakerExitMissingReanalysis.passed
            && singleSpeakerExitMissingReanalysis.failureReasons.contains(where: {
                $0.contains("尚未完成 raw reanalysis")
            }),
        "0.11 exit gate accepted a missing after reanalysis")

var degradedAfterReanalysis = verifiedAfterReanalysis
let degradedResponse = pilotReanalysis.repeatabilityFrequencyResponse.enumerated().map {
    index, point in
    CalibrationFrequencyPoint(
        frequencyHz: point.frequencyHz,
        magnitudeDB: point.magnitudeDB + (index.isMultiple(of: 2) ? 8 : -8),
        phaseDegrees: point.phaseDegrees
    )
}
if var correction = degradedAfterReanalysis.clockDriftCorrection {
    correction.correctedFrequencyResponse = degradedResponse
    degradedAfterReanalysis.clockDriftCorrection = correction
} else {
    degradedAfterReanalysis.frequencyResponse = degradedResponse
}
let degradedAfterReport = try BeforeAfterDRCVerifier.evaluate(
    filter: admittedFilter,
    sourceSession: pilotSession,
    sourceReanalysis: pilotReanalysis,
    sourceExitGate: exitGatePass,
    afterSession: verifiedAfterSession,
    afterReanalysis: degradedAfterReanalysis
)
require(!degradedAfterReport.passed
            && degradedAfterReport.failureReasons.contains(where: {
                $0.contains("P95") || $0.contains("prediction")
            }),
        "before/after verifier accepted a grossly degraded acoustic response")
var newestDegradedAfterSession = verifiedAfterSession
newestDegradedAfterSession.id = .init(rawValue: "minimum-phase-after-newest-fail")
newestDegradedAfterSession.rawAssetIDs = [UUID(), UUID(), UUID()]
newestDegradedAfterSession.createdAt = verifiedAfterSession2.createdAt.addingTimeInterval(1)
degradedAfterReanalysis.sessionID = newestDegradedAfterSession.id
let newestFailureExitGate = SingleSpeakerDRCExitGateAnalyzer.evaluate(
    filter: admittedFilter,
    sourceSession: pilotSession,
    sourceReanalysis: pilotReanalysis,
    sourceExitGate: exitGatePass,
    afterSessions: [
        verifiedAfterSession,
        verifiedAfterSession2,
        newestDegradedAfterSession
    ],
    afterReanalysisReports: [
        verifiedAfterSession.id: verifiedAfterReanalysis,
        verifiedAfterSession2.id: verifiedAfterReanalysis2,
        newestDegradedAfterSession.id: degradedAfterReanalysis
    ]
)
require(!newestFailureExitGate.passed
            && newestFailureExitGate.selectedAfterSessionIDs.contains(
                newestDegradedAfterSession.id
            ),
        "0.11 exit gate cherry-picked an old pass over the newest failed capture")

var synchronousSpeaker2 = admittedSpeaker
synchronousSpeaker2.id = .init(rawValue: "sync-speaker-2")
synchronousSpeaker2.name = "Sync Right"
synchronousSpeaker2.role = .frontRight
synchronousSpeaker2.endpointBinding = .init(
    deviceUID: admittedFilter.endpointBinding.deviceUID,
    channel: admittedFilter.endpointBinding.channel + 1
)
var synchronousFilter2 = admittedFilter
synchronousFilter2.id = .init(rawValue: "sync-filter-2")
synchronousFilter2.physicalSpeakerID = synchronousSpeaker2.id
synchronousFilter2.endpointBinding = synchronousSpeaker2.endpointBinding!
synchronousFilter2.measurementSessionID = .init(rawValue: "sync-source-2")
synchronousFilter2.coefficientAssetID = UUID()
synchronousFilter2.createdAt = admittedFilter.createdAt.addingTimeInterval(1)
var synchronousEvidence2 = singleSpeakerExitPass
synchronousEvidence2.filterID = synchronousFilter2.id
synchronousEvidence2.sourceSessionID = synchronousFilter2.measurementSessionID
let synchronousAssets: Set<UUID> = [
    admittedFilter.coefficientAssetID,
    synchronousFilter2.coefficientAssetID
]
require(OutputCorrectionOwnershipContract.stages.map(\.title) == [
    "Matrix sum",
    "Output polarity",
    "Fractional delay",
    "All-pass",
    "FIR wet／delta bank",
    "Live output trim"
], "output correction stage order changed without an ownership migration")

let ownershipSpeakerID = PhysicalSpeakerID(rawValue: "ownership-fixture")
func ownershipInput(
    state: OutputCorrectionRuntimeState,
    hasFIR: Bool = true,
    liveTrim: Bool = false,
    legacyPEQ: Bool = false,
    firTiming: Bool = false,
    firLevel: Bool = false
) -> OutputCorrectionOwnershipInput {
    .init(
        speakerID: ownershipSpeakerID,
        speakerName: "Ownership Fixture",
        runtimeState: state,
        hasMinimumPhaseFIR: hasFIR,
        firRequiredInputTrimDB: -6,
        legacyDelayMilliseconds: 2.25,
        legacyInvertPolarity: true,
        legacyAllPassEnabled: true,
        requestedLevelTrimDB: -3,
        liveLevelTrimEnabled: liveTrim,
        legacyRealtimePEQEnabled: legacyPEQ,
        firClaimsTiming: firTiming,
        firIncludesLevelMatching: firLevel
    )
}

for state in OutputCorrectionRuntimeState.allCases {
    let plan = OutputCorrectionOwnershipContract.makePlan(ownershipInput(state: state))
    require(plan.passed, "approved \(state.rawValue) ownership combination was blocked")
    require(plan.owners(for: .matrixRouting) == [.matrixCrosspoint],
            "Matrix routing lost its unique owner in \(state.rawValue)")
    require(plan.owners(for: .arrivalTiming) == [.legacyOutputDelay]
                && plan.owners(for: .polarity) == [.legacyOutputPolarity]
                && plan.owners(for: .phaseAlignment) == [.legacyOutputAllPass],
            "legacy timing controls did not remain additive in \(state.rawValue)")
    require(plan.owners(for: .levelMatching).isEmpty,
            "saved-but-disconnected level trim was silently activated")
    if state == .wet {
        require(plan.owners(for: .magnitudeResponse) == [.minimumPhaseFIR]
                    && plan.owners(for: .headroom) == [.firVerifiedHeadroom]
                    && plan.owners(for: .commonFIRLatency) == [.firLatencyMatchedPath],
                "Wet FIR ownership table is incomplete")
    } else {
        require(plan.owners(for: .magnitudeResponse).isEmpty
                    && plan.owners(for: .headroom).isEmpty,
                "Dry／rollback state retained Wet-only FIR correction")
        require(plan.owners(for: .commonFIRLatency).isEmpty == (state == .unstaged),
                "FIR latency ownership does not match installed state")
    }
}

let duplicateMagnitudeOwnership = OutputCorrectionOwnershipContract.makePlan(
    ownershipInput(state: .wet, legacyPEQ: true)
)
require(!duplicateMagnitudeOwnership.passed
            && duplicateMagnitudeOwnership.issues.contains {
                $0.id == "duplicate-magnitudeResponse" && $0.isBlocking
            },
        "FIR + legacy PEQ double magnitude application did not fail closed")

let duplicateTimingOwnership = OutputCorrectionOwnershipContract.makePlan(
    ownershipInput(state: .wet, firTiming: true)
)
for domain in ["arrivalTiming", "polarity", "phaseAlignment"] {
    require(duplicateTimingOwnership.issues.contains {
        $0.id == "duplicate-\(domain)" && $0.isBlocking
    }, "timing-capable FIR + legacy \(domain) did not fail closed")
}

let duplicateLevelOwnership = OutputCorrectionOwnershipContract.makePlan(
    ownershipInput(state: .wet, liveTrim: true, firLevel: true)
)
require(!duplicateLevelOwnership.passed
            && duplicateLevelOwnership.issues.contains {
                $0.id == "duplicate-levelMatching" && $0.isBlocking
            },
        "FIR-contained level matching + live trim did not fail closed")

let additiveLiveTrimOwnership = OutputCorrectionOwnershipContract.makePlan(
    ownershipInput(state: .wet, liveTrim: true)
)
require(additiveLiveTrimOwnership.passed
            && additiveLiveTrimOwnership.owners(for: .levelMatching) == [.liveOutputTrim]
            && additiveLiveTrimOwnership.owners(for: .headroom) == [.firVerifiedHeadroom],
        "additive live trim was confused with FIR wet-only headroom")

require(abs((OutputLevelTrimPolicy.linearGain(decibels: 0) ?? 0) - 1) < 0.000_001,
        "0 dB output trim is not unity")
require(abs((OutputLevelTrimPolicy.linearGain(decibels: -6.020_599_913) ?? 0) - 0.5) < 0.000_01,
        "attenuation-only output trim conversion is incorrect")
require(OutputLevelTrimPolicy.linearGain(decibels: 0.001) == nil
            && OutputLevelTrimPolicy.linearGain(decibels: -48.001) == nil
            && OutputLevelTrimPolicy.linearGain(decibels: .nan) == nil
            && OutputLevelTrimPolicy.linearGain(decibels: .infinity) == nil,
        "invalid or positive output trim did not fail closed")
require(OutputLevelTrimPolicy.rampFrameCount(
            sampleRate: 48_000,
            bufferFrames: 256,
            requestedMilliseconds: 0
        ) == 256
            && OutputLevelTrimPolicy.rampFrameCount(
                sampleRate: 48_000,
                bufferFrames: 64,
                requestedMilliseconds: 20
        ) == 960,
        "output trim ramp did not preserve the one-buffer minimum")

func outputTrimDiagnostic(
    decibels: Double,
    generation: UInt64 = 7
) -> OutputLevelTrimRuntimeDiagnostics {
    .init(
        currentLinearGain: OutputLevelTrimPolicy.linearGain(decibels: decibels) ?? 0,
        targetLinearGain: OutputLevelTrimPolicy.linearGain(decibels: decibels) ?? 0,
        snapshotGeneration: generation
    )
}

let outputTrimContractPass = OutputTrimContractAuditor.audit(
    expectedDecibels: [-6, -12],
    runtimeDiagnostics: [
        outputTrimDiagnostic(decibels: -6),
        outputTrimDiagnostic(decibels: -12)
    ]
)
require(outputTrimContractPass.passed
            && outputTrimContractPass.issue == .none
            && outputTrimContractPass.snapshotGeneration == 7
            && outputTrimContractPass.maximumAbsoluteErrorDecibels < 0.0001,
        "matching complete output trim snapshot did not pass its runtime contract")

let outputTrimContractTolerancePass = OutputTrimContractAuditor.audit(
    expectedDecibels: [-6],
    runtimeDiagnostics: [outputTrimDiagnostic(decibels: -6.015)],
    toleranceDecibels: 0.02
)
require(outputTrimContractTolerancePass.passed
            && outputTrimContractTolerancePass.maximumAbsoluteErrorDecibels > 0.014,
        "output trim contract rejected bounded Float/dB conversion tolerance")

let outputTrimContractMismatch = OutputTrimContractAuditor.audit(
    expectedDecibels: [-6, -12],
    runtimeDiagnostics: [
        outputTrimDiagnostic(decibels: -5.7),
        outputTrimDiagnostic(decibels: -12)
    ]
)
require(outputTrimContractMismatch.state == .failed
            && outputTrimContractMismatch.issue == .targetMismatch
            && outputTrimContractMismatch.mismatches.map(\.outputIndex) == [0]
            && outputTrimContractMismatch.maximumAbsoluteErrorDecibels > 0.29,
        "output trim contract did not identify the changed realtime target")

let outputTrimContractCountMismatch = OutputTrimContractAuditor.audit(
    expectedDecibels: [-6, -12],
    runtimeDiagnostics: [outputTrimDiagnostic(decibels: -6)]
)
require(outputTrimContractCountMismatch.state == .failed
            && outputTrimContractCountMismatch.issue == .channelCountMismatch,
        "output trim contract did not fail closed on channel-count mismatch")

let outputTrimContractInvalidExpected = OutputTrimContractAuditor.audit(
    expectedDecibels: [1],
    runtimeDiagnostics: [outputTrimDiagnostic(decibels: 0)]
)
require(outputTrimContractInvalidExpected.issue == .invalidExpectedTarget
            && outputTrimContractInvalidExpected.invalidExpectedOutputIndices == [0],
        "output trim contract accepted a positive expected gain")

let outputTrimContractInvalidRuntime = OutputTrimContractAuditor.audit(
    expectedDecibels: [-6],
    runtimeDiagnostics: [.init(currentLinearGain: 0.5, targetLinearGain: 0)]
)
require(outputTrimContractInvalidRuntime.issue == .invalidRuntimeTarget
            && outputTrimContractInvalidRuntime.invalidRuntimeOutputIndices == [0],
        "output trim contract accepted a zero or non-finite realtime target")

let outputTrimContractGenerationMismatch = OutputTrimContractAuditor.audit(
    expectedDecibels: [-6, -12],
    runtimeDiagnostics: [
        outputTrimDiagnostic(decibels: -6, generation: 7),
        outputTrimDiagnostic(decibels: -12, generation: 8)
    ]
)
require(outputTrimContractGenerationMismatch.issue == .inconsistentGeneration,
        "output trim contract accepted a torn snapshot generation")

require(OutputTrimContractAuditor.audit(
            expectedDecibels: [-6],
            runtimeDiagnostics: []
        ).state == .waiting
            && OutputTrimContractAuditor.audit(
                expectedDecibels: nil,
                runtimeDiagnostics: []
            ).state == .inactive,
        "output trim contract waiting/inactive states are ambiguous")

let wetWithoutFIR = OutputCorrectionOwnershipContract.makePlan(
    ownershipInput(state: .wet, hasFIR: false)
)
require(!wetWithoutFIR.passed
            && wetWithoutFIR.issues.contains { $0.id == "wet-without-fir" },
        "Wet state without an admitted FIR did not fail closed")

let synchronousAdmissionPass = SynchronousDRCBankAdmissionPlanner.makePlan(
    speakers: [admittedSpeaker, synchronousSpeaker2],
    filters: [admittedFilter, synchronousFilter2],
    exitEvidenceByFilterID: [
        admittedFilter.id: singleSpeakerExitPass,
        synchronousFilter2.id: synchronousEvidence2
    ],
    availableCoefficientAssetIDs: synchronousAssets,
    sampleRate: admittedFilter.sampleRate,
    bufferFrames: 256
)
require(synchronousAdmissionPass.compatibilityPassed
            && synchronousAdmissionPass.lanes.count == 2
            && synchronousAdmissionPass.commonLatencySamples == 256,
        "two compatible 0.11-proven filters did not pass synchronous bank admission")
require(synchronousAdmissionPass.lanes.allSatisfy {
            abs($0.requiredLaneCompensationDB) <= 0.001
        },
        "identical verified headroom unexpectedly required per-lane compensation")

let synchronousMissingEvidence = SynchronousDRCBankAdmissionPlanner.makePlan(
    speakers: [admittedSpeaker, synchronousSpeaker2],
    filters: [admittedFilter, synchronousFilter2],
    exitEvidenceByFilterID: [admittedFilter.id: singleSpeakerExitPass],
    availableCoefficientAssetIDs: synchronousAssets,
    sampleRate: admittedFilter.sampleRate,
    bufferFrames: 256
)
require(!synchronousMissingEvidence.compatibilityPassed
            && synchronousMissingEvidence.issues.contains(where: {
                $0.id.contains("missing-exit-evidence") && $0.isBlocking
            }),
        "synchronous bank accepted a filter without 0.11 exit evidence")

var duplicateEndpointSpeaker = synchronousSpeaker2
duplicateEndpointSpeaker.endpointBinding = admittedSpeaker.endpointBinding
var duplicateEndpointFilter = synchronousFilter2
duplicateEndpointFilter.endpointBinding = admittedFilter.endpointBinding
let synchronousDuplicateEndpoint = SynchronousDRCBankAdmissionPlanner.makePlan(
    speakers: [admittedSpeaker, duplicateEndpointSpeaker],
    filters: [admittedFilter, duplicateEndpointFilter],
    exitEvidenceByFilterID: [
        admittedFilter.id: singleSpeakerExitPass,
        duplicateEndpointFilter.id: synchronousEvidence2
    ],
    availableCoefficientAssetIDs: synchronousAssets,
    sampleRate: admittedFilter.sampleRate,
    bufferFrames: 256
)
require(!synchronousDuplicateEndpoint.compatibilityPassed
            && synchronousDuplicateEndpoint.issues.contains(where: {
                $0.id.contains("duplicate-endpoint") && $0.isBlocking
            }),
        "synchronous bank accepted duplicate physical endpoints")

var spreadTrimFilter = synchronousFilter2
if var design = spreadTrimFilter.minimumPhaseDesign {
    // Exercise per-lane trim spread with additional attenuation. A positive
    // offset would itself be an unsafe hidden boost under the 0.12.14 gate.
    design.requiredInputTrimDB -= 2
    spreadTrimFilter.minimumPhaseDesign = design
}
let synchronousTrimSpread = SynchronousDRCBankAdmissionPlanner.makePlan(
    speakers: [admittedSpeaker, synchronousSpeaker2],
    filters: [admittedFilter, spreadTrimFilter],
    exitEvidenceByFilterID: [
        admittedFilter.id: singleSpeakerExitPass,
        spreadTrimFilter.id: synchronousEvidence2
    ],
    availableCoefficientAssetIDs: synchronousAssets,
    sampleRate: admittedFilter.sampleRate,
    bufferFrames: 256
)
require(!synchronousTrimSpread.compatibilityPassed
            && synchronousTrimSpread.issues.contains(where: {
                $0.id.contains("lane-trim") && $0.isBlocking
            }),
        "synchronous bank silently changed inter-speaker level for mismatched trims")
let synchronousTrimSpreadSupported = SynchronousDRCBankAdmissionPlanner.makePlan(
    speakers: [admittedSpeaker, synchronousSpeaker2],
    filters: [admittedFilter, spreadTrimFilter],
    exitEvidenceByFilterID: [
        admittedFilter.id: singleSpeakerExitPass,
        spreadTrimFilter.id: synchronousEvidence2
    ],
    availableCoefficientAssetIDs: synchronousAssets,
    sampleRate: admittedFilter.sampleRate,
    bufferFrames: 256,
    perLaneCompensationSupported: true
)
require(synchronousTrimSpreadSupported.compatibilityPassed
            && synchronousTrimSpreadSupported.usesPerLaneCompensation,
        "verified per-lane compensation did not admit a safe trim spread")
let synchronousRealtimePlan = try SynchronousDRCBankDeploymentPlanBuilder.makeFIRBankPlan(
    from: synchronousTrimSpreadSupported
)
require(synchronousRealtimePlan.canLoad
            && synchronousRealtimePlan.lanes.count == 2
            && synchronousRealtimePlan.lanes[0].headroomTrimDB
                == admittedFilter.minimumPhaseDesign?.requiredInputTrimDB
            && synchronousRealtimePlan.lanes[1].headroomTrimDB
                == spreadTrimFilter.minimumPhaseDesign?.requiredInputTrimDB,
        "synchronous FIR plan did not preserve each 0.11-verified effective trim")
require(synchronousRealtimePlan.lanes.allSatisfy {
            $0.linearCorrectionGain > 0 && $0.linearCorrectionGain <= 1
        },
        "synchronous FIR plan produced an invalid correction gain")
let synchronousValidatedAssets: [FIRFilterID: ValidatedFIRCoefficientAsset] = [
    admittedFilter.id: .init(
        calibrationAssetID: admittedFilter.coefficientAssetID,
        filterID: admittedFilter.id,
        fileURL: URL(fileURLWithPath: "/tmp/sync-left.amfir"),
        asset: admittedStoredCoefficient.asset
    ),
    spreadTrimFilter.id: .init(
        calibrationAssetID: spreadTrimFilter.coefficientAssetID,
        filterID: spreadTrimFilter.id,
        fileURL: URL(fileURLWithPath: "/tmp/sync-right.amfir"),
        asset: admittedStoredCoefficient.asset
    )
]
let synchronousPerLaneActivation = FIRBankActivationValidator.validate(
    plan: synchronousRealtimePlan,
    validatedAssets: synchronousValidatedAssets
)
require(synchronousPerLaneActivation?.passed == true
            && synchronousPerLaneActivation?.correctionLaneCount == 2,
        "per-lane correction gains failed callback-boundary activation validation")
require((synchronousPerLaneActivation?.maximumCorrectionGainResidual ?? 1) < 1e-6,
        "per-lane correction gain did not match its impulse reference")
let synchronousPlaybackCost = FIRBankRealtimeCostBenchmark.run(
    sampleRate: synchronousRealtimePlan.sampleRate,
    callbackFrames: 256,
    laneCount: synchronousRealtimePlan.lanes.count,
    simulatedDurationSeconds: 0.01,
    tapCount: synchronousRealtimePlan.maximumTapCount,
    partitionSize: synchronousRealtimePlan.partitionSize
)
let synchronousPlaybackAB = FIRComplexMACABBenchmark.run(
    sampleRate: synchronousRealtimePlan.sampleRate,
    callbackFrames: 256,
    simulatedDurationSeconds: 0.01,
    tapCount: synchronousRealtimePlan.maximumTapCount,
    partitionSize: synchronousRealtimePlan.partitionSize
)
require(synchronousPlaybackCost != nil
            && synchronousPlaybackAB?.numericalTolerancePassed == true,
        "synchronous stopped-only workload benchmark failed")
let synchronousShadow = FIRShadowIOProcProbeSnapshot(
    state: .complete,
    backend: .scalar,
    targetCallbackCount: 4,
    completedCallbackCount: 4,
    deadlineMissCount: 0,
    nonFiniteSampleCount: 0,
    frameCapacityExceededCount: 0,
    lastFrameCount: 256,
    sampleRate: synchronousRealtimePlan.sampleRate,
    probeDurationsNanoseconds: [10_000, 11_000, 12_000, 13_000],
    fullCallbackDurationsNanoseconds: [20_000, 21_000, 22_000, 23_000]
)
let synchronousAdmissionEvidence = try evidenceStore.makeAndSave(
    snapshot: synchronousShadow,
    appVersion: "sync-test",
    appBuild: "1",
    outputDeviceUIDs: [admittedFilter.endpointBinding.deviceUID],
    offlineAB: synchronousPlaybackAB,
    offlineBankCost: synchronousPlaybackCost
).evidence
require(synchronousAdmissionEvidence.admitted,
        "matching synchronous workload evidence was not admitted")
let synchronousOutputCount = max(
    admittedFilter.endpointBinding.channel,
    synchronousFilter2.endpointBinding.channel
)
var synchronousMatrixGains = Array(repeating: Float.zero, count: synchronousOutputCount)
synchronousMatrixGains[admittedFilter.endpointBinding.channel - 1] = 1
synchronousMatrixGains[synchronousFilter2.endpointBinding.channel - 1] = 1
let synchronousRouterConfiguration = RouterConfiguration(
    selectedInputDeviceUIDs: ["sync-input"],
    selectedOutputDeviceUIDs: [admittedFilter.endpointBinding.deviceUID],
    sampleRate: synchronousRealtimePlan.sampleRate,
    bufferFrameSize: 256,
    matrixInputCount: 1,
    matrixOutputCount: synchronousOutputCount,
    matrixGains: synchronousMatrixGains
)
let synchronousOutputDevice = AudioDeviceDescriptor(
    id: 99,
    uid: admittedFilter.endpointBinding.deviceUID,
    name: "Synchronous Test Output",
    manufacturer: "Tests",
    inputChannelCount: 0,
    outputChannelCount: synchronousOutputCount,
    nominalSampleRate: synchronousRealtimePlan.sampleRate,
    availableSampleRates: [.init(
        minimum: synchronousRealtimePlan.sampleRate,
        maximum: synchronousRealtimePlan.sampleRate
    )],
    isDefaultInput: false,
    isDefaultOutput: true
)
let synchronousDeployment = try FIRPlaybackDeploymentBuilder.build(
    plan: synchronousRealtimePlan,
    validatedAssets: synchronousValidatedAssets,
    evidence: synchronousAdmissionEvidence,
    configuration: synchronousRouterConfiguration,
    devices: [synchronousOutputDevice],
    evidenceStore: evidenceStore
)
require(synchronousDeployment.lanes.count == 2
            && synchronousDeployment.lanes.map(\.logicalOutputIndex).sorted()
                == [
                    admittedFilter.endpointBinding.channel - 1,
                    synchronousFilter2.endpointBinding.channel - 1
                ].sorted(),
        "synchronous stopped-only deployment lost an endpoint lane")
let synchronousStagingContext = try FIRVerificationStagingValidator.validate(
    filter: admittedFilter,
    sourceSession: pilotSession,
    deployment: synchronousDeployment
)
require(abs(synchronousStagingContext.inputTrimDB
            - (admittedFilter.minimumPhaseDesign?.requiredInputTrimDB ?? 0)) < 0.001,
        "staging verification read global trim instead of the actual lane trim")
do {
    _ = try SynchronousDRCBankDeploymentPlanBuilder.makeFIRBankPlan(
        from: synchronousTrimSpread
    )
    require(false, "blocked synchronous admission created a realtime FIR plan")
} catch let error as SynchronousDRCBankDeploymentPlanError {
    require(error == .admissionNotPassed,
            "blocked synchronous admission failed for the wrong reason")
}
var invalidSynchronousLaneGain = synchronousTrimSpreadSupported
invalidSynchronousLaneGain.lanes[0].requiredInputTrimDB = 1
do {
    _ = try SynchronousDRCBankDeploymentPlanBuilder.makeFIRBankPlan(
        from: invalidSynchronousLaneGain
    )
    require(false, "synchronous builder accepted a positive correction gain")
} catch let error as SynchronousDRCBankDeploymentPlanError {
    require(error == .invalidLaneHeadroom(admittedSpeaker.name),
            "invalid per-lane gain failed for the wrong reason")
}

var newerUnverifiedFilter = admittedFilter
newerUnverifiedFilter.id = .init(rawValue: "sync-newer-unverified")
newerUnverifiedFilter.coefficientAssetID = UUID()
newerUnverifiedFilter.createdAt = admittedFilter.createdAt.addingTimeInterval(60)
let synchronousNewestUnverified = SynchronousDRCBankAdmissionPlanner.makePlan(
    speakers: [admittedSpeaker, synchronousSpeaker2],
    filters: [admittedFilter, newerUnverifiedFilter, synchronousFilter2],
    exitEvidenceByFilterID: [
        admittedFilter.id: singleSpeakerExitPass,
        synchronousFilter2.id: synchronousEvidence2
    ],
    availableCoefficientAssetIDs: synchronousAssets.union([
        newerUnverifiedFilter.coefficientAssetID
    ]),
    sampleRate: admittedFilter.sampleRate,
    bufferFrames: 256
)
require(!synchronousNewestUnverified.compatibilityPassed
            && synchronousNewestUnverified.issues.contains(where: {
                $0.id.contains("missing-exit-evidence")
            }),
        "synchronous admission cherry-picked an older proven filter over a newer unverified one")
let synchronousMissingAsset = SynchronousDRCBankAdmissionPlanner.makePlan(
    speakers: [admittedSpeaker, synchronousSpeaker2],
    filters: [admittedFilter, synchronousFilter2],
    exitEvidenceByFilterID: [
        admittedFilter.id: singleSpeakerExitPass,
        synchronousFilter2.id: synchronousEvidence2
    ],
    availableCoefficientAssetIDs: [admittedFilter.coefficientAssetID],
    sampleRate: admittedFilter.sampleRate,
    bufferFrames: 256
)
require(!synchronousMissingAsset.compatibilityPassed
            && synchronousMissingAsset.issues.contains(where: {
                $0.id.contains("missing-asset") && $0.isBlocking
            }),
        "synchronous bank accepted an unavailable coefficient asset")
let synchronousWrongRate = SynchronousDRCBankAdmissionPlanner.makePlan(
    speakers: [admittedSpeaker, synchronousSpeaker2],
    filters: [admittedFilter, synchronousFilter2],
    exitEvidenceByFilterID: [
        admittedFilter.id: singleSpeakerExitPass,
        synchronousFilter2.id: synchronousEvidence2
    ],
    availableCoefficientAssetIDs: synchronousAssets,
    sampleRate: admittedFilter.sampleRate * 2,
    bufferFrames: 256
)
require(!synchronousWrongRate.compatibilityPassed
            && synchronousWrongRate.issues.filter({
                $0.id.contains("missing-filter") && $0.isBlocking
            }).count == 2,
        "synchronous bank reused filters designed for another sample rate")
let synchronousInvalidRealtimeShape = SynchronousDRCBankAdmissionPlanner.makePlan(
    speakers: [admittedSpeaker, synchronousSpeaker2],
    filters: [admittedFilter, synchronousFilter2],
    exitEvidenceByFilterID: [
        admittedFilter.id: singleSpeakerExitPass,
        synchronousFilter2.id: synchronousEvidence2
    ],
    availableCoefficientAssetIDs: synchronousAssets,
    sampleRate: admittedFilter.sampleRate,
    bufferFrames: 8,
    partitionSize: 255
)
require(!synchronousInvalidRealtimeShape.compatibilityPassed
            && synchronousInvalidRealtimeShape.issues.contains(where: {
                $0.id == "buffer-frames" && $0.isBlocking
            })
            && synchronousInvalidRealtimeShape.issues.contains(where: {
                $0.id == "partition-size" && $0.isBlocking
            }),
        "synchronous bank accepted invalid buffer or partition geometry")

var clippedAfterReanalysis = verifiedAfterReanalysis
clippedAfterReanalysis.quality.clippedSampleCount = 1
clippedAfterReanalysis.quality.capturePeakDBFS = 0
let clippedAfterReport = try BeforeAfterDRCVerifier.evaluate(
    filter: admittedFilter,
    sourceSession: pilotSession,
    sourceReanalysis: pilotReanalysis,
    sourceExitGate: exitGatePass,
    afterSession: verifiedAfterSession,
    afterReanalysis: clippedAfterReanalysis
)
require(!clippedAfterReport.passed
            && clippedAfterReport.failureReasons.contains(where: { $0.contains("clipping") }),
        "before/after verifier accepted a clipped after capture")

var wrongFilterAfterSession = verifiedAfterSession
wrongFilterAfterSession.appliedFIRCoefficientChecksum = String(repeating: "0", count: 64)
do {
    _ = try BeforeAfterDRCVerifier.evaluate(
        filter: admittedFilter,
        sourceSession: pilotSession,
        sourceReanalysis: pilotReanalysis,
        sourceExitGate: exitGatePass,
        afterSession: wrongFilterAfterSession,
        afterReanalysis: verifiedAfterReanalysis
    )
    require(false, "before/after verifier accepted the wrong FIR checksum")
} catch let error as BeforeAfterDRCVerificationError {
    require(error == .afterBindingMismatch,
            "wrong after FIR checksum was rejected for the wrong reason")
}
var wrongEndpointAfterSession = verifiedAfterSession
wrongEndpointAfterSession.endpointBinding = .init(deviceUID: "other-device", channel: 1)
do {
    _ = try BeforeAfterDRCVerifier.evaluate(
        filter: admittedFilter,
        sourceSession: pilotSession,
        sourceReanalysis: pilotReanalysis,
        sourceExitGate: exitGatePass,
        afterSession: wrongEndpointAfterSession,
        afterReanalysis: verifiedAfterReanalysis
    )
    require(false, "before/after verifier accepted a changed endpoint")
} catch let error as BeforeAfterDRCVerificationError {
    require(error == .afterBindingMismatch,
            "changed after endpoint was rejected for the wrong reason")
}
do {
    _ = try BeforeAfterDRCVerifier.evaluate(
        filter: admittedFilter,
        sourceSession: pilotSession,
        sourceReanalysis: pilotReanalysis,
        sourceExitGate: exitGateMissingReport,
        afterSession: verifiedAfterSession,
        afterReanalysis: verifiedAfterReanalysis
    )
    require(false, "before/after verifier accepted a source with an open exit gate")
} catch let error as BeforeAfterDRCVerificationError {
    require(error == .sourceExitGateNotPassed,
            "open source exit gate was rejected for the wrong reason")
}

// Build 215: Optional full-range Bank Pre-Trim level compensation for FIR After
require(
    abs(BeforeAfterDRCVerifier.effectiveAfterSweepLevelDBFS(
        sourceLevelDBFS: -25.0, appliedInputTrimDB: -9.1, isLowFrequency: false, compensatePreTrim: false
    ) - (-25.0)) < 1e-6,
    "Default FIR After sweep level must stay locked to Before level"
)
require(
    abs(BeforeAfterDRCVerifier.effectiveAfterSweepLevelDBFS(
        sourceLevelDBFS: -25.0, appliedInputTrimDB: -9.1, isLowFrequency: false, compensatePreTrim: true
    ) - (-18.0)) < 1e-6,
    "Compensated full-range FIR After must cap at -18 dBFS"
)
require(
    abs(BeforeAfterDRCVerifier.effectiveAfterSweepLevelDBFS(
        sourceLevelDBFS: -30.0, appliedInputTrimDB: -9.1, isLowFrequency: false, compensatePreTrim: true
    ) - (-20.9)) < 1e-6,
    "Compensated full-range FIR After below cap must match sourceLevel - appliedTrim"
)
require(
    abs(BeforeAfterDRCVerifier.effectiveAfterSweepLevelDBFS(
        sourceLevelDBFS: -43.0, appliedInputTrimDB: -9.1, isLowFrequency: true, compensatePreTrim: true
    ) - (-43.0)) < 1e-6,
    "LFE FIR After must never boost sweep level even when compensatePreTrim is true"
)
var compensatedAfterSession = verifiedAfterSession
compensatedAfterSession.sweepLevelDBFS = BeforeAfterDRCVerifier.effectiveAfterSweepLevelDBFS(
    sourceLevelDBFS: pilotSession.sweepLevelDBFS ?? -24.0,
    appliedInputTrimDB: verifiedAfterSession.appliedFIRInputTrimDB ?? 0,
    isLowFrequency: false,
    compensatePreTrim: true
)
if let srcLvl = pilotSession.sweepLevelDBFS, let compLvl = compensatedAfterSession.sweepLevelDBFS, compLvl > srcLvl + 0.05 {
    let compensatedReport = try BeforeAfterDRCVerifier.evaluate(
        filter: admittedFilter,
        sourceSession: pilotSession,
        sourceReanalysis: pilotReanalysis,
        sourceExitGate: exitGatePass,
        afterSession: compensatedAfterSession,
        afterReanalysis: verifiedAfterReanalysis
    )
    require(compensatedReport.passed && compensatedReport.levelShiftErrorDB < 0.001,
            "Bounded full-range Pre-Trim compensated FIR After should pass verification")
}
var overCeilingAfterSession = verifiedAfterSession
overCeilingAfterSession.sweepLevelDBFS = -12.0
do {
    _ = try BeforeAfterDRCVerifier.evaluate(
        filter: admittedFilter,
        sourceSession: pilotSession,
        sourceReanalysis: pilotReanalysis,
        sourceExitGate: exitGatePass,
        afterSession: overCeilingAfterSession,
        afterReanalysis: verifiedAfterReanalysis
    )
    require(false, "Over-ceiling (-12 dBFS) FIR After sweep level must be rejected")
} catch let error as BeforeAfterDRCVerificationError {
    require(error == .afterBindingMismatch,
            "Over-ceiling FIR After sweep level rejected for wrong reason")
}
var overTrimAfterSession = verifiedAfterSession
overTrimAfterSession.appliedFIRInputTrimDB = -1.0
overTrimAfterSession.sweepLevelDBFS = (pilotSession.sweepLevelDBFS ?? -24.0) + 3.0
do {
    _ = try BeforeAfterDRCVerifier.evaluate(
        filter: admittedFilter,
        sourceSession: pilotSession,
        sourceReanalysis: pilotReanalysis,
        sourceExitGate: exitGatePass,
        afterSession: overTrimAfterSession,
        afterReanalysis: verifiedAfterReanalysis
    )
    require(false, "FIR After sweep boost exceeding |appliedFIRInputTrimDB| must be rejected")
} catch let error as BeforeAfterDRCVerificationError {
    require(error == .afterBindingMismatch,
            "Over-trim FIR After sweep boost rejected for wrong reason")
}

let afterProvenanceWorkspace = CalibrationWorkspace(
    profiles: admittedWorkspace.profiles,
    physicalSpeakers: [admittedSpeaker],
    measurementPositions: admittedWorkspace.measurementPositions,
    measurementSessions: [pilotSession, verifiedAfterSession],
    firFilters: [admittedFilter]
)
let afterProvenanceRoundTrip = try CalibrationConfigurationStore.decoder.decode(
    CalibrationWorkspace.self,
    from: CalibrationConfigurationStore.encoder.encode(afterProvenanceWorkspace)
)
let afterRoundTrip = afterProvenanceRoundTrip.measurementSessions.first {
    $0.id == verifiedAfterSession.id
}
require(afterProvenanceRoundTrip.schemaVersion == 8
            && afterRoundTrip?.appliedFIRFilterID == admittedFilter.id
            && afterRoundTrip?.appliedFIRCoefficientChecksum
                == admittedFilter.coefficientChecksum
            && afterRoundTrip?.verificationSourceSessionID == pilotSession.id,
        "schema 7 applied-FIR verification provenance did not round trip")
try FileManager.default.removeItem(at: evidenceDirectory)

if ProcessInfo.processInfo.environment["AMR_LONG_FIR_TEST"] == "1" {
    let fullLengthValidation = FIRLongRunValidation.run(simulatedDurationSeconds: 1)
    require(fullLengthValidation?.passed == true,
            "full-size 32,768-tap callback-boundary validation failed")
}

require(OutputSafetyGainPolicy.composedDecibels(
    calibration: -13,
    master: -12,
    night: -6,
    lowFrequencySafety: -18,
    isLowFrequency: false
) == -31, "full-range master/safety attenuation composition changed")
require(OutputSafetyGainPolicy.composedDecibels(
    calibration: 0,
    master: -12,
    night: 0,
    lowFrequencySafety: -18,
    isLowFrequency: true
) == -30, "independent master/LFE safety attenuation was not composed")
require(OutputSafetyGainPolicy.composedDecibels(
    calibration: -30,
    night: -24,
    lowFrequencySafety: -18,
    isLowFrequency: true
) == -48, "combined safety attenuation did not respect its floor")
require(OutputSafetyGainPolicy.composedDecibels(
    calibration: 1,
    night: 0,
    lowFrequencySafety: -18,
    isLowFrequency: true
) == nil, "positive calibration gain reached the safety composer")
require(OutputSafetyGainPolicy.normalizedAttenuation(.nan) == nil,
        "non-finite safety attenuation was accepted")
require(OutputSafetyGainPolicy.composedDecibels(
    calibration: 0,
    master: 1,
    night: 0,
    lowFrequencySafety: -18,
    isLowFrequency: false
) == nil, "positive master gain reached the safety composer")

let neutralLoudnessPreview = EqualLoudnessPreviewModel.profile(
    referencePhon: 80,
    targetPhon: 80,
    maximumBassBoostDecibels: 10,
    maximumTrebleBoostDecibels: 3
)
require(neutralLoudnessPreview.allSatisfy {
    abs($0.compensationDecibels) < 0.000_001
}, "equal-loudness preview was not neutral at its reference level")
let quietLoudnessPreview = EqualLoudnessPreviewModel.profile(
    referencePhon: 80,
    targetPhon: 50,
    maximumBassBoostDecibels: 10,
    maximumTrebleBoostDecibels: 3
)
require(quietLoudnessPreview.allSatisfy { $0.compensationDecibels.isFinite },
        "equal-loudness preview produced a non-finite point")
require(quietLoudnessPreview.first?.compensationDecibels ?? 0 > 0,
        "quiet equal-loudness preview did not raise low-frequency compensation")
require(abs(quietLoudnessPreview.first {
    $0.frequencyHz == 1_000
}?.compensationDecibels ?? 1) < 0.000_001,
        "equal-loudness preview was not normalized at 1 kHz")
require(EqualLoudnessPreviewModel.safePreampDecibels(
    for: quietLoudnessPreview
) < 0, "equal-loudness preview did not reserve negative preamp headroom")
require(ISO2262023.parameters.count == 29
            && ISO2262023.preferredFrequenciesHz.count == 29,
        "ISO 226:2023 preferred-frequency table was incomplete")
require(abs((ISO2262023.soundPressureLevel(
    frequencyHz: 1_000,
    loudnessPhon: 80
) ?? .nan) - 80) < 0.000_001,
        "ISO 226:2023 Formula 1 did not preserve the 1 kHz phon anchor")
require((ISO2262023.relativeContourDifference(
    frequencyHz: 20,
    referencePhon: 80,
    targetPhon: 50
) ?? 0) > 10,
        "ISO 226:2023 relative shape did not produce low-frequency compensation")
require(abs(ISO2262023.relativeContourDifference(
    frequencyHz: 1_000,
    referencePhon: 80,
    targetPhon: 50
) ?? .nan) < 0.000_001,
        "ISO 226:2023 relative shape moved the 1 kHz anchor")

let incidentWAVURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("amr-incident-\(UUID().uuidString).wav")
try Float32WAVWriter.writeStereo(
    input: [0, 0.25, -0.25, 0.5],
    output: [0.5, -0.5, 0.125, -0.125],
    sampleRate: 48_000,
    to: incidentWAVURL
)
let incidentWAV = try Data(contentsOf: incidentWAVURL)
require(incidentWAV.count == 44 + 4 * 2 * MemoryLayout<Float>.size,
        "incident Float32 WAV byte count was wrong")
require(Array(incidentWAV.prefix(4)) == [0x52, 0x49, 0x46, 0x46],
        "incident WAV lacked RIFF header")
require(Array(incidentWAV[8..<12]) == [0x57, 0x41, 0x56, 0x45],
        "incident WAV lacked WAVE signature")
require(Array(incidentWAV[20..<24]) == [3, 0, 2, 0],
        "incident WAV was not stereo IEEE Float32")
try FileManager.default.removeItem(at: incidentWAVURL)

let scalarIncidentAnalysis = AudioIncidentCaptureAnalysis.analyze(
    input: [0, 0.25, -0.25, 0.5],
    output: [0, 0.125, -0.125, 0.25]
)
require(scalarIncidentAnalysis?.isNearPerfectScalarTransfer == true,
        "incident analyzer rejected an exact scalar transfer")
require(abs((scalarIncidentAnalysis?.fittedGainDecibels ?? 0) + 6.020_599_913) < 0.000_001,
        "incident analyzer fitted the wrong scalar gain")
let alteredIncidentAnalysis = AudioIncidentCaptureAnalysis.analyze(
    input: [0, 0.25, -0.25, 0.5],
    output: [0, 0.125, 0.4, 0.25]
)
require(alteredIncidentAnalysis?.isNearPerfectScalarTransfer == false,
        "incident analyzer accepted a non-scalar transfer")

let transparentIncidentContext = AudioIncidentCaptureProcessingContext(
    activeMatrixInputCount: 1,
    selectedMatrixGain: 1,
    outputTrimTargetDecibels: -12
)
let preservedIncidentClassification = AudioIncidentCaptureClassifier.classify(
    analysis: scalarIncidentAnalysis,
    context: transparentIncidentContext,
    processingContextStable: true
)
require(preservedIncidentClassification.verdict == .digitalPathPreserved
            && preservedIncidentClassification.ambiguities.isEmpty,
        "incident classifier did not preserve an exact scalar digital path")

let divergentIncidentClassification = AudioIncidentCaptureClassifier.classify(
    analysis: alteredIncidentAnalysis,
    context: transparentIncidentContext,
    processingContextStable: true
)
require(divergentIncidentClassification.verdict == .routerPathDivergence
            && divergentIncidentClassification.isActionableRouterDivergence,
        "transparent single-route residual was not marked as actionable")

var multiInputIncidentContext = transparentIncidentContext
multiInputIncidentContext.activeMatrixInputCount = 2
let multiInputIncidentClassification = AudioIncidentCaptureClassifier.classify(
    analysis: alteredIncidentAnalysis,
    context: multiInputIncidentContext,
    processingContextStable: true
)
require(multiInputIncidentClassification.verdict == .indeterminate
            && multiInputIncidentClassification.ambiguities == [.nonExclusiveMatrixPath],
        "multi-input Matrix sum was misreported as Router-generated noise")

var processedIncidentContext = transparentIncidentContext
processedIncidentContext.outputDelayMilliseconds = 1.25
processedIncidentContext.outputPhaseAlignmentEnabled = true
processedIncidentContext.playbackFIRInstalled = true
processedIncidentContext.realtimeLoudnessEnabled = true
let processedIncidentClassification = AudioIncidentCaptureClassifier.classify(
    analysis: alteredIncidentAnalysis,
    context: processedIncidentContext,
    processingContextStable: true
)
require(processedIncidentClassification.verdict == .indeterminate
            && Set(processedIncidentClassification.ambiguities) == Set([
                .outputDelayActive,
                .outputPhaseAlignmentActive,
                .playbackFIRInstalled,
                .realtimeLoudnessActive
            ]),
        "intentional delay/FIR/loudness processing was misreported as a fault")

let changedIncidentClassification = AudioIncidentCaptureClassifier.classify(
    analysis: alteredIncidentAnalysis,
    context: transparentIncidentContext,
    processingContextStable: false
)
require(changedIncidentClassification.verdict == .indeterminate
            && changedIncidentClassification.ambiguities
                .contains(.processingChangedDuringCapture),
        "capture-time processing change did not make the verdict indeterminate")

let silentIncidentAnalysis = AudioIncidentCaptureAnalysis.analyze(
    input: [0, 0, 0, 0],
    output: [0, 0, 0, 0]
)
require(AudioIncidentCaptureClassifier.classify(
            analysis: silentIncidentAnalysis,
            context: transparentIncidentContext,
            processingContextStable: true
        ).verdict == .insufficientSignal,
        "fully silent incident capture produced a false clean/fault verdict")

let outputOnlyIncidentAnalysis = AudioIncidentCaptureAnalysis.analyze(
    input: [0, 0, 0, 0],
    output: [0, 0.25, -0.25, 0]
)
require(AudioIncidentCaptureClassifier.classify(
            analysis: outputOnlyIncidentAnalysis,
            context: transparentIncidentContext,
            processingContextStable: true
        ).verdict == .routerPathDivergence,
        "output energy without input was not detected on a transparent route")

require(AudioIncidentCaptureClassifier.classify(
            analysis: alteredIncidentAnalysis,
            context: nil,
            processingContextStable: false
        ).ambiguities == [.processingContextUnavailable],
        "missing capture context was not reported as indeterminate")

let dualBankCrossfadeReport = FIRDualBankCrossfadeLaboratory.run()
require(dualBankCrossfadeReport.allPassed,
        "dual-bank crossfade laboratory did not pass every deterministic gate")
require(dualBankCrossfadeReport.transitionBankBMix.count
            == dualBankCrossfadeReport.transitionOutput.count,
        "dual-bank crossfade visualization did not preserve sample alignment")
require(dualBankCrossfadeReport.transitionBankBMix.first ?? 0 > 0,
        "dual-bank crossfade did not advance on its first rendered sample")
require(abs((dualBankCrossfadeReport.transitionBankBMix.last ?? 0) - 1) < 0.000_001,
        "dual-bank crossfade did not land exactly on Bank B")

let crossfadeA = FIRCrossfadeBankDescriptor(
    sampleRate: 48_000, channelCount: 2, latencySamples: 256)
let crossfadeB = FIRCrossfadeBankDescriptor(
    sampleRate: 48_000, channelCount: 2, latencySamples: 256)
var invalidCrossfadeCommand = FIRDualBankCrossfadeMachine(
    bankA: crossfadeA, bankB: crossfadeB)
require(!invalidCrossfadeCommand.requestSwap(to: .b, rampFrames: 0),
        "dual-bank crossfade accepted a zero-length transition")
require(!invalidCrossfadeCommand.cancel(rampFrames: 8),
        "dual-bank crossfade accepted cancel without a transaction")
require(!invalidCrossfadeCommand.rollback(rampFrames: 8),
        "dual-bank crossfade accepted rollback without a previous bank")

require(abs((FIRFrequencyPeakGainEstimator.maximumMagnitude(
    coefficients: [1]) ?? 0) - 1) < 0.000_001,
        "summed-headroom FFT changed unity delta gain")
require(abs((FIRFrequencyPeakGainEstimator.maximumMagnitude(
    coefficients: [2]) ?? 0) - 2) < 0.000_001,
        "summed-headroom FFT changed boosted delta gain")
require(FIRFrequencyPeakGainEstimator.maximumMagnitude(
    coefficients: [.nan]) == nil,
        "summed-headroom FFT accepted a non-finite coefficient")
require(FIRSummedHeadroomPlanner.complementaryCrossfadePeakBound(
    first: 0.8, second: 0.9) == 0.9,
        "complementary crossfade incorrectly added endpoint peak bounds")
require(FIRSummedHeadroomPlanner.complementaryCrossfadePeakBound(
    first: .nan, second: 1) == nil,
        "complementary crossfade accepted a non-finite endpoint")

let safeSummedHeadroom = FIRSummedHeadroomPlanner.evaluate(
    deployment: playbackDeployment,
    configuration: playbackConfiguration
)
require(safeSummedHeadroom.isSafe
            && safeSummedHeadroom.maximumEndToEndPeakBound <= 1.000_01,
        "identity sparse routing failed the summed-headroom gate")
let coherentSumConfiguration = RouterConfiguration(
    selectedInputDeviceUIDs: ["test-input"],
    selectedOutputDeviceUIDs: ["validation-device"],
    sampleRate: 48_000,
    bufferFrameSize: 32,
    matrixInputCount: 2,
    matrixOutputCount: 2,
    matrixGains: [0.6, 0.6, 1, 0],
    safeSumEnabled: false
)
let coherentSumHeadroom = FIRSummedHeadroomPlanner.evaluate(
    deployment: playbackDeployment,
    configuration: coherentSumConfiguration
)
require(!coherentSumHeadroom.isSafe
            && coherentSumHeadroom.unsafeOutputIndices == [0]
            && coherentSumHeadroom.lanes[0].activeMatrixInputCount == 2,
        "worst-phase coherent Matrix sum was not blocked")
let liveMatrixHeadroom = FIRSummedHeadroomPlanner.reevaluateMatrix(
    report: safeSummedHeadroom,
    configuration: coherentSumConfiguration
)
require(!liveMatrixHeadroom.isSafe
            && liveMatrixHeadroom.lanes[0].matrixAbsoluteGainSum > 1.19,
        "live Matrix-only headroom check failed to reuse offline FIR analysis")

var boostedHeadroomDeployment = playbackDeployment
boostedHeadroomDeployment.lanes[0].lane.mode = .correction
boostedHeadroomDeployment.lanes[0].lane.headroomTrimDB = 0
boostedHeadroomDeployment.lanes[0].coefficients = [2]
let boostedHeadroom = FIRSummedHeadroomPlanner.evaluate(
    deployment: boostedHeadroomDeployment,
    configuration: playbackConfiguration
)
require(!boostedHeadroom.isSafe
            && boostedHeadroom.lanes[0].wetFIRPeakGain > 1.99,
        "untrimmed correction boost was not blocked")
boostedHeadroomDeployment.lanes[0].lane.headroomTrimDB = -6.020_599_913
let attenuatedHeadroom = FIRSummedHeadroomPlanner.evaluate(
    deployment: boostedHeadroomDeployment,
    configuration: playbackConfiguration
)
require(attenuatedHeadroom.isSafe
            && attenuatedHeadroom.lanes[0].wetFIRPeakGain <= 1.000_01,
        "verified attenuation did not cover correction FIR peak gain")

func exitGateRoles(_ layout: SynchronousDRCStandardLayout) -> [CalibrationChannelRole] {
    var roles: [CalibrationChannelRole] = [
        .frontLeft, .frontRight, .center, .subwoofer
    ]
    if layout == .sevenOneFour {
        roles += [.surroundLeft, .surroundRight, .rearLeft, .rearRight]
    } else {
        // Verify compatibility with existing projects that label the single
        // surround pair Lrs/Rrs.
        roles += [.rearLeft, .rearRight]
    }
    roles += [.topFrontLeft, .topFrontRight, .topRearLeft, .topRearRight]
    return roles
}

func exitGateFixture(
    layout: SynchronousDRCStandardLayout,
    sampleRate: Double
) -> SynchronousDRCExitGateInput {
    let roles = exitGateRoles(layout)
    let deviceUID = "exit-\(layout.rawValue)-\(Int(sampleRate))"
    let lanes: [SynchronousDRCBankLaneAdmission] = roles.enumerated().map { index, role in
        .init(
            speakerID: .init(rawValue: "exit-speaker-\(index)"),
            speakerName: "Exit \(role.shortLabel)",
            role: role,
            endpointBinding: .init(deviceUID: deviceUID, channel: index + 1),
            filterID: .init(rawValue: "exit-filter-\(index)"),
            tapCount: 32_768,
            requiredInputTrimDB: -6,
            bankInputTrimDB: -6,
            requiredLaneCompensationDB: 0,
            evidenceAfterSessionIDs: [
                .init(rawValue: "exit-after-\(index)-a"),
                .init(rawValue: "exit-after-\(index)-b")
            ]
        )
    }
    let admission = SynchronousDRCBankAdmissionPlan(
        sampleRate: sampleRate,
        bufferFrames: 256,
        partitionSize: 256,
        correctionOwner: .firMagnitudeLegacyTimingTrim,
        assignedSpeakerCount: lanes.count,
        lanes: lanes,
        bankInputTrimDB: -6,
        maximumTapCount: 32_768,
        issues: []
    )
    let playbackLanes = lanes.map { lane in
        FIRBankLane(
            speakerID: lane.speakerID,
            speakerName: lane.speakerName,
            role: lane.role,
            endpointBinding: lane.endpointBinding,
            mode: .correction,
            filterID: lane.filterID,
            headroomTrimDB: -6
        )
    }
    let playback = FIRBankPlan(
        sampleRate: sampleRate,
        maximumChannelCount: lanes.count,
        maximumTapCount: 32_768,
        partitionSize: 256,
        headroomPolicy: .init(inputTrimDB: -6, maximumDesignedBoostDB: 6),
        lanes: playbackLanes,
        issues: []
    )
    let deploymentID = UUID()
    var admissionEvidence = synchronousAdmissionEvidence
    admissionEvidence.schemaVersion = 11
    admissionEvidence.sampleRate = sampleRate
    admissionEvidence.callbackFrames = 256
    admissionEvidence.outputDeviceUIDs = [deviceUID]
    admissionEvidence.qualifiedLaneCount = lanes.count
    admissionEvidence.qualifiedTapCount = 32_768
    admissionEvidence.qualifiedPartitionSize = 256
    admissionEvidence.admitted = true
    admissionEvidence.integritySHA256 = "exit-admission-checksum"
    let deployment = FIRPlaybackDeployment(
        id: deploymentID,
        sampleRate: sampleRate,
        bufferFrames: 256,
        outputDeviceUIDs: [deviceUID],
        maximumTapCount: 32_768,
        partitionSize: 256,
        headroomGain: 0.5,
        evidenceID: admissionEvidence.id,
        evidenceChecksum: admissionEvidence.integritySHA256,
        lanes: playbackLanes.enumerated().map { index, lane in
            .init(logicalOutputIndex: index, lane: lane, coefficients: [1])
        }
    )

    var soak = savedSoak.evidence
    soak.schemaVersion = 11
    soak.deploymentID = deploymentID
    soak.admissionEvidenceChecksum = admissionEvidence.integritySHA256
    soak.sampleRate = sampleRate
    soak.bufferFrames = 256
    soak.outputDeviceUIDs = [deviceUID]
    soak.laneCount = lanes.count
    soak.correctionLaneCount = lanes.count
    soak.requestedDurationSeconds = 1_800
    soak.observedDurationSeconds = 1_801
    soak.completedRequestedDuration = true
    soak.remainedInstalledAndWet = true
    soak.failureReason = nil
    soak.admitted = true

    let headroom = FIRSummedHeadroomReport(
        lanes: lanes.enumerated().map { index, lane in
            .init(
                logicalOutputIndex: index,
                speakerName: lane.speakerName,
                activeMatrixInputCount: 1,
                matrixAbsoluteGainSum: 1,
                untrimmedFIRPeakGain: 1,
                laneCorrectionGain: 0.5,
                wetFIRPeakGain: 0.5,
                complementaryCrossfadePeakGain: 1,
                endToEndPeakBound: 1,
                issues: []
            )
        },
        globalIssues: []
    )
    return .init(
        layout: layout,
        admissionPlan: admission,
        playbackPlan: playback,
        playbackDeployment: deployment,
        outputDeviceUIDs: [deviceUID],
        validatedFilterIDs: Set(lanes.map(\.filterID)),
        admissionEvidence: admissionEvidence,
        admissionEvidenceIntegrityPassed: true,
        soakEvidence: soak,
        soakEvidenceIntegrityPassed: true,
        summedHeadroomReport: headroom,
        deterministicTransitionLaboratoryPassed: true,
        transitionEvidence: .init(
            deploymentID: deploymentID,
            sampleRate: sampleRate,
            bufferFrames: 256,
            outputDeviceUIDs: [deviceUID],
            completedBankSwitchCount: 1,
            completedBypassRoundTripCount: 1,
            discontinuityCount: 0,
            nonFiniteSampleCount: 0,
            maximumResidual: 1.0e-7
        ),
        commonTimingEvidence: .init(
            deploymentID: deploymentID,
            sampleRate: sampleRate,
            speakerIDs: lanes.map(\.speakerID),
            maximumRelativeTimingDriftMilliseconds: 0.04
        )
    )
}

for layout in SynchronousDRCStandardLayout.allCases {
    for sampleRate in [48_000.0, 96_000.0] {
        let fixture = exitGateFixture(layout: layout, sampleRate: sampleRate)
        let report = SynchronousDRCExitGateAnalyzer.evaluate(fixture)
        require(report.passed && report.pendingManualChecks.isEmpty,
                "\(layout.title) \(sampleRate) Hz complete exit fixture did not pass")
        require(report.checks.count == 11,
                "synchronous exit gate lost a required checkpoint")

        var missingManual = fixture
        missingManual.transitionEvidence = nil
        missingManual.commonTimingEvidence = nil
        missingManual.soakEvidence = nil
        let pending = SynchronousDRCExitGateAnalyzer.evaluate(missingManual)
        require(pending.deterministicPassed
                    && pending.readyForManualEvidence
                    && !pending.passed
                    && Set(pending.pendingManualChecks.map(\.id))
                        == ["clean-soak", "hardware-transition", "common-timing"],
                "deterministic readiness did not stop at the explicit hardware breakpoint")

        var wrongRate = fixture
        wrongRate.admissionPlan.sampleRate = 44_100
        let rateFailure = SynchronousDRCExitGateAnalyzer.evaluate(wrongRate)
        require(!rateFailure.deterministicPassed
                    && rateFailure.checks.first(where: { $0.id == "sample-rate" })?.passed == false,
                "0.12 exit accepted a non-48/96 kHz engine clock")

        var missingAsset = fixture
        missingAsset.validatedFilterIDs.remove(
            fixture.admissionPlan.lanes[0].filterID
        )
        require(!SynchronousDRCExitGateAnalyzer.evaluate(missingAsset).deterministicPassed,
                "0.12 exit accepted a missing coefficient asset")

        var staleSoak = fixture
        staleSoak.soakEvidence?.deploymentID = UUID()
        let staleReport = SynchronousDRCExitGateAnalyzer.evaluate(staleSoak)
        require(!staleReport.passed
                    && staleReport.checks.first(where: { $0.id == "clean-soak" })?.passed == false,
                "0.12 exit accepted soak evidence from another deployment")

        var staleShadow = fixture
        staleShadow.admissionEvidence?.qualifiedLaneCount -= 1
        let shadowReport = SynchronousDRCExitGateAnalyzer.evaluate(staleShadow)
        require(!shadowReport.passed
                    && shadowReport.checks.first(where: { $0.id == "shadow-admission" })?.passed == false,
                "0.12 exit accepted Shadow Probe evidence for another workload")
    }
}

var mixedFiveOneFour = exitGateFixture(layout: .fiveOneFour, sampleRate: 48_000)
mixedFiveOneFour.admissionPlan.lanes[4].role = .surroundLeft
let mixedSurroundReport = SynchronousDRCExitGateAnalyzer.evaluate(mixedFiveOneFour)
require(!mixedSurroundReport.deterministicPassed
            && mixedSurroundReport.checks.first(where: { $0.id == "layout" })?.passed == false,
        "5.1.4 exit accepted a mixed Ls/Rrs surround naming pair")

let nullFixture = [
    (80.0, 0.0), (100, 0), (125, -4), (160, 0),
    (200, 0), (250, -10), (315, 0), (400, 0),
    (500, -4), (630, 0), (800, 0)
].map {
    CalibrationFrequencyPoint(
        frequencyHz: $0.0,
        magnitudeDB: $0.1,
        phaseDegrees: 0
    )
}
let nullReport = DRCNullClassifier.classify(
    response: nullFixture,
    targetCurve: .flat,
    spatialStandardDeviationsDB: [0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0]
)
require(nullReport.isValid
            && nullReport.recoverablePointCount > 0
            && nullReport.deepNullPointCount > 0
            && nullReport.spatiallyUnstablePointCount > 0
            && nullReport.points.first(where: { $0.frequencyHz == 250 })?.suppressesBoost == true,
        "null classification did not separate recoverable, deep, and spatially unstable dips")
let drcHeadroom = DRCHeadroomPlanner.evaluate(
    routerMasterAttenuationDB: -15,
    matrixAbsoluteGainSum: 2,
    reservedSafetyDB: 1,
    requestedMaximumBoostDB: 12
)
require(drcHeadroom != nil
            && abs((drcHeadroom?.availableBoostDB ?? 0) - 7.979_400_1) < 0.001
            && (drcHeadroom?.permittedMaximumBoostDB ?? 0) < 8,
        "DRC headroom budget did not cap boost from attenuation and Matrix sum")
let loudnessTarget = EqualLoudnessPreviewModel.targetCurve(
    base: .flat,
    configuration: .init(
        enabled: true,
        referencePhon: 80,
        targetPhon: 50,
        maximumBassBoostDB: 10,
        maximumTrebleBoostDB: 3
    )
)
require(abs(loudnessTarget.gainDB(at: 1_000)) < 0.000_001
            && loudnessTarget.gainDB(at: 20) > 0,
        "equal-loudness target did not preserve the 1 kHz anchor")
let abReference = FIRABLevelMatchPlanner.makeReport(
    coefficients: [0.5],
    sampleRate: 48_000,
    role: .fullRangeOther,
    headroomTrimDB: -6
)
require(
    FIRPlaybackABMode.fir.shortTitle == "A · 主要 FIR"
        && FIRPlaybackABMode.dry.shortTitle == "B · 無 FIR"
        && FIRPlaybackABMode.comparisonFIR.shortTitle == "B · 對照 FIR"
        && abReference != nil
        && abs((abReference?.dryReferenceGainDB ?? 0) - (-12.0206)) < 0.01
        && (abReference?.dryReferenceGain ?? 0) > 0
        && (abReference?.dryReferenceGain ?? 0) <= 1,
    "FIR A/B level reference did not remain attenuation-only and deterministic"
)
let autoFrequencies: [Double] = [
    20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250,
    315, 400, 500, 630, 800, 1_000, 1_250, 1_600, 2_000,
    2_500, 3_150, 4_000, 5_000, 6_300, 8_000, 10_000, 12_500,
    16_000, 20_000
]
let autoResponse = autoFrequencies.map { frequency in
    let logDistance = log2(frequency / 125)
    let dip = 10 * exp(-pow(logDistance / 0.22, 2))
    return CalibrationFrequencyPoint(
        frequencyHz: frequency,
        magnitudeDB: -dip,
        phaseDegrees: 0
    )
}
var autoConfiguration = MinimumPhaseDRCConfiguration(
    sampleRate: 48_000,
    tapCount: 2_048,
    lowerCorrectionFrequencyHz: 20,
    upperCorrectionFrequencyHz: 10_000,
    maximumBoostDB: 8,
    maximumCutDB: 10,
    deepNullDepthDB: 8,
    targetCurve: .flat
)
autoConfiguration.regularization = .init(
    lowFrequencyStrength: 1,
    highFrequencyStrength: 0.25
)
let autoBudget = DRCHeadroomPlanner.evaluate(
    routerMasterAttenuationDB: -15,
    matrixAbsoluteGainSum: 1,
    reservedSafetyDB: 1,
    requestedMaximumBoostDB: 8
)
let autoResult = try DRCAutoFIROptimizer.design(
    measuredResponse: autoResponse,
    baseConfiguration: autoConfiguration,
    headroom: autoBudget!
)
require(autoResult.configuration.maximumBoostDB <= 8
            && MinimumPhaseFIRAdmission.predictionPassed(autoResult.result)
            && autoResult.result.coefficients.allSatisfy { $0.isFinite }
            && autoResult.result.nullClassification.isValid
            && !autoResult.candidateSummaries.isEmpty
            && autoResult.selectedScoreDB.isFinite,
        "automatic minimum-phase optimizer did not return a bounded finite candidate")


let isoReferenceLevel = LoudnessMasterMeasurementMath.contourLevel(
    frequencyHz: 1_000,
    phon: 80
)
require(isoReferenceLevel != nil
            && abs(isoReferenceLevel! - 80) < 0.01,
        "ISO 226 1 kHz reference contour is not an 80 phon anchor")
let recoveredPhon = LoudnessMasterMeasurementMath.estimatedPhon(
    frequencyHz: 1_000,
    soundPressureLevelDB: isoReferenceLevel!
)
require(recoveredPhon != nil && abs(recoveredPhon! - 80) < 0.01,
        "ISO 226 contour inversion failed at the reference frequency")
let loudnessPointA = LoudnessMasterMeasurementPoint(
    id: 0,
    routerMasterDB: -30,
    microphoneLevelDBFS: -60,
    isoAdjustedLevelDBFS: -60,
    estimatedSPL: nil,
    estimatedPhon: nil,
    targetPhon: 50,
    isoCorrectionDB: 0,
    signalToNoiseDB: 30
)
let loudnessPointB = LoudnessMasterMeasurementPoint(
    id: 1,
    routerMasterDB: -6,
    microphoneLevelDBFS: -36,
    isoAdjustedLevelDBFS: -36,
    estimatedSPL: nil,
    estimatedPhon: nil,
    targetPhon: 74,
    isoCorrectionDB: 0,
    signalToNoiseDB: 30
)
let loudnessRegression = LoudnessMasterMeasurementMath.linearRegression(
    points: [loudnessPointA, loudnessPointB]
)
require(loudnessRegression != nil
            && abs(loudnessRegression!.slope - 1) < 1e-9
            && loudnessRegression!.rSquared > 0.999,
        "Router Master acoustic relation regression changed")

// Workbench migration, per-cell retakes, interruption and latest-failure policy.
let wbPosition = MeasurementPositionID(rawValue: "workbench-mlp")
var wbGroup = MeasurementWorkbenchGroup(name: "Test group", profileID: UUID())
var wbLeft = MeasurementWorkbenchAttempt(purpose: .before, positionID: wbPosition,
    channelID: "left", channelName: "L", contextSignature: "same")
wbLeft.outcome = .usable
var wbRight = MeasurementWorkbenchAttempt(purpose: .before, positionID: wbPosition,
    channelID: "right", channelName: "R", contextSignature: "same")
wbRight.outcome = .usable
wbGroup.attempts = [wbLeft, wbRight]
var wbRetake = MeasurementWorkbenchAttempt(purpose: .before, positionID: wbPosition,
    channelID: "right", channelName: "R", contextSignature: "same")
wbRetake.outcome = .failed
wbGroup.attempts.append(wbRetake)
require(wbGroup.latest(purpose: .before, position: wbPosition, channel: "left")?.id == wbLeft.id,
        "single output retake destroyed another output")
require(wbGroup.latest(purpose: .before, position: wbPosition, channel: "right")?.outcome == .failed,
        "old PASS hid latest failed retake")
require(wbGroup.latest(purpose: .firAfter, position: wbPosition, channel: "left") == nil,
        "Before evidence was reused as After")
require(wbGroup.latest(purpose: .before, position: .init(rawValue: "seat-b"), channel: "left") == nil,
        "position evidence crossed cells")
var wbPoint = MeasurementWorkbenchAttempt(purpose: .loudness, positionID: wbPosition,
    channelID: "left", channelName: "L", masterDB: -30, contextSignature: "same")
wbPoint.outcome = .usable; wbPoint.loudnessPoint = loudnessPointA
wbGroup.attempts.append(wbPoint)
require(MeasurementWorkbenchEvidence.loudnessPoints(group: wbGroup, position: wbPosition,
    channel: "left", context: "same").count == 1, "valid point missing")
var wbPointRetry = MeasurementWorkbenchAttempt(purpose: .loudness, positionID: wbPosition,
    channelID: "left", channelName: "L", masterDB: -30, contextSignature: "changed")
wbPointRetry.outcome = .failed
wbGroup.attempts.append(wbPointRetry)
require(MeasurementWorkbenchEvidence.loudnessPoints(group: wbGroup, position: wbPosition,
    channel: "left", context: "same").isEmpty, "previous-context point hid new failure")
let wbPending = MeasurementWorkbenchAttempt(purpose: .level, positionID: wbPosition,
    channelID: "sub", channelName: "SUB", contextSignature: "same")
wbGroup.attempts.append(wbPending)
var wbRoundTrip = try decoder.decode(MeasurementWorkbenchGroup.self, from: encoder.encode(wbGroup))
require(wbRoundTrip == wbGroup, "workbench persistence lost results/point evidence")
wbRoundTrip.recoverInterruptedRuns()
require(wbRoundTrip.attempts.last?.outcome == .interrupted
    && wbRoundTrip.attempts.first?.outcome == .usable, "restart recovery changed valid results or resumed capture")
var referenceSession = pilotSession
referenceSession.analyzerVersion = RawESSAnalyzerVersion.externalReferencePilot
referenceSession.acousticReferenceEndpoint = .init(deviceUID: "fixture-device", channel: 2)
referenceSession.acousticPilotLevelDBFS = -30
referenceSession.measurementConditionSignature = "workbench-test"
let referenceKey = ESSRepeatabilityAnalyzer.groupID(for: referenceSession)
referenceSession.acousticReferenceEndpoint?.channel = 3
require(referenceKey != ESSRepeatabilityAnalyzer.groupID(for: referenceSession), "different references shared repeatability key")
require(referenceKey != ESSRepeatabilityAnalyzer.groupID(for: pilotSession), "legacy and external-pilot evidence were mixed")
let refRoundTrip = try decoder.decode(MeasurementProvenance.self, from: encoder.encode(referenceSession))
require(refRoundTrip == referenceSession, "external reference receipt did not persist")
require(RawESSAnalyzerVersion.supportsTimingPhase(RawESSAnalyzerVersion.externalReferencePilot), "new protocol missing gate support")
print("Measurement workbench persistence and retake policy tests passed")
require(ESSRepeatabilityAnalyzer.groupID(for: pilotSession)?.rawValue.hasSuffix("|none") == true,
        "legacy repeatability keys changed and invalidate saved receipts")
// The reference is deliberately 120 ms earlier than the target. Searching
// pilots around the target arrival (old single-speaker logic) cannot work.
let wbProgram = try ESSClockSyncPilot.makeProgram(sweep: driftExcitation,
    sampleRate: qualityRate, guardDurationSeconds: 0.5, pilotLevelDBFS: -30)
let wbReferenceDelay = Int(qualityRate * 0.02)
let wbTargetDelay = Int(qualityRate * 0.14)
let wbPreflight = try wbProgram.referencePreflightProgram()
require(wbPreflight.samples[wbPreflight.sweepRange].allSatisfy { $0 == 0 }
    && wbPreflight.samples.count == wbProgram.samples.count
    && Array(wbPreflight.samples[wbPreflight.leadingPilotRange]) == wbProgram.pilot
    && Array(wbPreflight.samples[wbPreflight.trailingPilotRange]) == wbProgram.pilot
    && wbProgram.samples[wbProgram.sweepRange].contains(where: { $0 != 0 }),
    "Reference preflight changed pilots/windows, mutated source, or emitted target ESS")
var wbPreflightCapture = [Float](repeating: 0, count: qualityPreRoll + wbProgram.samples.count + wbTargetDelay + driftTailFrames)
for frame in wbPreflight.samples.indices { wbPreflightCapture[qualityPreRoll + frame + wbReferenceDelay] = wbPreflight.samples[frame] }
let wbPreflightEstimate = try ESSClockSyncPilot.estimateFixedReference(program: wbPreflight,
    capture: wbPreflightCapture, preRollFrames: qualityPreRoll)
require(wbPreflightEstimate.reliable, "Reference-only preflight could not acquire its actual main pilots")
let wbSilentEstimate = try? ESSClockSyncPilot.estimateFixedReference(program: wbPreflight,
    capture: [Float](repeating: 0, count: wbPreflightCapture.count), preRollFrames: qualityPreRoll)
require(wbSilentEstimate?.reliable != true, "Silent/missing reference passed preflight")
var wbBaseCapture = [Float](repeating: 0, count: qualityPreRoll + wbProgram.samples.count + wbTargetDelay + driftTailFrames)
for frame in wbProgram.samples.indices {
    let delay = wbProgram.sweepRange.contains(frame) ? wbTargetDelay : wbReferenceDelay
    wbBaseCapture[qualityPreRoll + frame + delay] += wbProgram.samples[frame]
}
for ppm in [0.0, 420.0] {
    let scale = 1 + ppm / 1_000_000
    var capture = [Float](repeating: 0, count: Int(Double(wbBaseCapture.count) * scale) + 2)
    for i in capture.indices {
        let p = Double(i) / scale
        let lower = Int(p)
        if lower + 1 < wbBaseCapture.count {
            let fraction = Float(p - Double(lower))
            capture[i] = wbBaseCapture[lower] * (1 - fraction) + wbBaseCapture[lower + 1] * fraction
        }
    }
    let analysis = try SweepMeasurementAnalyzer.analyze(excitation: driftExcitation, capture: capture,
        preRollFrames: qualityPreRoll + wbProgram.sweepRange.lowerBound, sampleRate: qualityRate,
        lowFrequencyRole: false, analysisFrequencyRange: 20...20_000,
        microphoneCalibration: [.init(frequencyHz: 10, magnitudeDB: 0, phaseDegrees: 0),
                               .init(frequencyHz: 24_000, magnitudeDB: 0, phaseDegrees: 0)],
        qualityPreRollFrames: qualityPreRoll, qualitySignalStartFrames: qualityPreRoll + wbProgram.sweepRange.lowerBound)
    let assets = try rawSessionStore.writeRawMeasurementAssets(excitation: wbProgram.samples, capture: capture,
        impulse: analysis.rawImpulseResponse, sampleRate: qualityRate, impulseSampleRate: analysis.rawImpulseSampleRate,
        displayStem: "workbench-reference-\(Int(ppm))", endpointID: "fixture-device#1@48000")
    var session = referenceSession
    session.id = .init(); session.rawAssetIDs = assets.map(\.id)
    session.analysisSweepStartFrame = wbProgram.sweepRange.lowerBound
    session.analysisSweepFrameCount = wbProgram.sweepRange.count
    session.clockSyncPilotFrameCount = wbProgram.pilot.count
    session.clockSyncLeadingPilotStartFrame = wbProgram.leadingPilotRange.lowerBound
    session.clockSyncTrailingPilotStartFrame = wbProgram.trailingPilotRange.lowerBound
    let report = try RawESSSessionReanalyzer.reanalyze(session: session, assets: assets,
        assetsDirectoryURL: rawSessionStore.assetsDirectoryURL,
        microphoneCalibration: [.init(frequencyHz: 10, magnitudeDB: 0, phaseDegrees: 0),
                               .init(frequencyHz: 24_000, magnitudeDB: 0, phaseDegrees: 0)], lowFrequencyRole: false)
    require(report.passed && report.pilotClockDriftEstimate?.reliable == true,
            "external reference raw fixture failed deterministic reproduction/acquisition")
    require(abs((report.pilotClockDriftEstimate?.estimatedPartsPerMillion ?? -9999) - ppm) < 5,
            "external reference acquired target instead of reference clock")
    if ppm != 0 { require(report.clockDriftCorrection?.passed == true, "external-reference residual correction failed") }
}
print("External-reference raw reanalysis and drift correction fixtures passed")
let bassMainEndpoint = CalibrationEndpointID(deviceUID: "bass-device", channel: 1, sampleRate: 96_000)
let bassSubEndpoint = CalibrationEndpointID(deviceUID: "bass-device", channel: 4, sampleRate: 96_000)
var bassPlayback = BassManagementPlaybackSettings()
bassPlayback.enabled = true; bassPlayback.subEndpoint = bassSubEndpoint
bassPlayback.mains = [.init(endpoint: bassMainEndpoint, crossoverHz: 73.5)]
let bassPlaybackPlan = try BassManagementPlaybackPlan(settings: bassPlayback, sampleRate: 96_000,
    outputEndpoints: [bassSubEndpoint, bassMainEndpoint], dolbyLFEGainDB: 10)
require(bassPlaybackPlan.subOutput == 0 && bassPlaybackPlan.mainOutputs == [1]
    && bassPlaybackPlan.crossoverHz == [73.5], "Bass endpoint reorder or custom Hz lost")
let bassBridgeDSP = try MatrixDSP()
try bassBridgeDSP.configure(inputCount: 2, outputCount: 2)
try bassBridgeDSP.configureBass(bassPlaybackPlan)
require(bassBridgeDSP.bassTrimDB(output: 0) < bassBridgeDSP.bassTrimDB(output: 1)
    && bassBridgeDSP.bassTrimDB(output: 1) < 0,
    "Swift Bass playback plan did not reach the corresponding C DSP outputs")
try bassBridgeDSP.configureBass(nil)
require(bassBridgeDSP.bassTrimDB(output: 0) == 0 && bassBridgeDSP.bassTrimDB(output: 1) == 0,
    "Disabling Bass retained a configured stage or stale trim receipt")
let bassPlaybackRoundtrip = try JSONDecoder().decode(BassManagementPlaybackSettings.self, from: JSONEncoder().encode(bassPlayback))
require(bassPlaybackRoundtrip == bassPlayback, "Bass playback settings did not persist")
var legacyBassJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(bassPlayback)) as! [String: Any]
legacyBassJSON.removeValue(forKey: "comparisonLevelMatch")
legacyBassJSON.removeValue(forKey: "integratedHeadroom")
let legacyBass = try JSONDecoder().decode(BassManagementPlaybackSettings.self,
    from: JSONSerialization.data(withJSONObject: legacyBassJSON))
require(!legacyBass.comparisonLevelMatch && legacyBass == bassPlayback, "Legacy Bass defaults changed")
var integratedBass = bassPlayback
integratedBass.integratedHeadroom = true
let integratedBassPlan = try BassManagementPlaybackPlan(settings: integratedBass, sampleRate: 96_000,
    outputEndpoints: [bassSubEndpoint, bassMainEndpoint], dolbyLFEGainDB: 10)
require(integratedBassPlan.signature != bassPlaybackPlan.signature, "Integrated Bass must invalidate old acoustic evidence")
try bassBridgeDSP.configureBass(integratedBassPlan)
require(bassBridgeDSP.bassTrimDB(output: 0) == 0
    && bassBridgeDSP.usesIntegratedBassHeadroom(output: 0)
    && (bassBridgeDSP.integratedBassPeakBound(output: 0, matrixRowBounds: [1, 1]) ?? 0) > 4,
    "Integrated Bass did not publish the combined routed peak allowance")
let integratedRoundTrip = try JSONDecoder().decode(BassManagementPlaybackSettings.self,
    from: JSONEncoder().encode(integratedBass))
require(integratedRoundTrip == integratedBass, "Integrated Bass preference did not persist")
let ordinaryLowLedger = OutputGainLedger(output: 0, masterDB: 0, calibrationDB: 0, nightDB: 0,
    subSafetyDB: 0, dolbyDB: 0, dolbyMode: .fullAlignment, finalOutputTrimDB: -34,
    matrixAbsoluteGainSum: 1, loudnessPeakBudgetDB: 2, lowFrequencyAlignmentDB: -34,
    integratedBassPeakBound: 10)
require(abs((ordinaryLowLedger.designBudget(requestedMaximumBoostDB: 12)?.availableBoostDB ?? 0) - 11) < 1e-6,
    "Integrated Bass budget must use the combined peak estimate and count the -34 dB alignment only once")
var comparisonBass = bassPlayback
comparisonBass.comparisonLevelMatch = true
let comparisonWet = try BassManagementPlaybackPlan(settings: comparisonBass, sampleRate: 96_000,
    outputEndpoints: [bassSubEndpoint, bassMainEndpoint], dolbyLFEGainDB: 10)
require(comparisonWet.signature == bassPlaybackPlan.signature, "A comparison preference invalidated unchanged wet evidence")
comparisonBass.enabled = false
let comparisonDry = try BassManagementPlaybackPlan(settings: comparisonBass, sampleRate: 96_000,
    outputEndpoints: [bassSubEndpoint, bassMainEndpoint], dolbyLFEGainDB: 10)
require(comparisonDry.signature != comparisonWet.signature && comparisonBass.requiresPlaybackStage,
    "Comparison dry must not impersonate wet evidence")
try bassBridgeDSP.configureBass(comparisonWet)
let comparisonWetTrims = (0..<2).map { bassBridgeDSP.bassTrimDB(output: $0) }
try bassBridgeDSP.configureBass(comparisonDry)
require(comparisonWetTrims == (0..<2).map { bassBridgeDSP.bassTrimDB(output: $0) },
    "Comparison dry lost or doubled wet reserves")
let comparisonRoundtrip = try JSONDecoder().decode(BassManagementPlaybackSettings.self, from: JSONEncoder().encode(comparisonBass))
require(comparisonRoundtrip == comparisonBass, "Comparison preference lost on restore")
comparisonBass.comparisonLevelMatch = false
require(!comparisonBass.requiresPlaybackStage, "Fully off must not retain comparison stage")
do {
    _ = try BassManagementPlaybackPlan(settings: comparisonBass, sampleRate: 96_000,
        outputEndpoints: [bassSubEndpoint, bassMainEndpoint], dolbyLFEGainDB: 10)
    fatalError("Fully off unexpectedly built a comparison plan")
} catch {}
try bassBridgeDSP.configureBass(nil)
require((0..<2).allSatisfy { bassBridgeDSP.bassTrimDB(output: $0) == 0 }, "Comparison reserves survived clear")
print("Bass comparison settings migration, gain receipts, signature isolation and restore passed")
var duplicateBass = bassPlayback; duplicateBass.mains.append(duplicateBass.mains[0])
do {
    _ = try BassManagementPlaybackPlan(settings: duplicateBass, sampleRate: 96_000,
        outputEndpoints: [bassSubEndpoint, bassMainEndpoint], dolbyLFEGainDB: 0)
    require(false, "Duplicate Bass mains accepted")
} catch {}
var badBassHz = bassPlayback; badBassHz.mains[0].crossoverHz = .nan
do {
    _ = try BassManagementPlaybackPlan(settings: badBassHz, sampleRate: 96_000,
        outputEndpoints: [bassSubEndpoint, bassMainEndpoint], dolbyLFEGainDB: 0)
    require(false, "Non-finite Bass crossover accepted")
} catch {}
require(BassManagementRouting.lfeRowIsExclusive(gains: [1,0,0,1], inputCount: 2, outputCount: 2, sub: 1),
        "Exclusive LFE row rejected")
require(!BassManagementRouting.lfeRowIsExclusive(gains: [1,0,1,1], inputCount: 2, outputCount: 2, sub: 1),
        "Duplicated main bass in LFE row accepted")
let bassIncidentContext = AudioIncidentCaptureProcessingContext(activeMatrixInputCount: 1,
    selectedMatrixGain: 1, outputTrimTargetDecibels: -15, bassManagementEnabled: true)
require(bassIncidentContext.scalarComparisonAmbiguities.contains(.bassManagementActive), "Bass processing was blamed as scalar divergence")
print("Bass playback persistence, custom crossover, endpoint and ownership tests passed")
let bassOffsetConfig = LoudnessRuntimeConfiguration(enabled: true, referencePhon: 80,
    targetPhon: 60, availableHeadroomDB: 24)
var bassOffsetReference = bassOffsetConfig; bassOffsetReference.targetPhon = 54
let bassOffsetFilters = LoudnessFilterDesigner.design(configuration: bassOffsetConfig,
    outputRoles: [.frontLeft, .frontRight], sampleRate: 96_000,
    availableHeadroomDBByOutput: [24, 24], fixedLevelOffsetDBByOutput: [-6, 0])
let bassOffsetExpected = LoudnessFilterDesigner.design(configuration: bassOffsetReference,
    outputRoles: [.frontLeft], sampleRate: 96_000, availableHeadroomDBByOutput: [24])
let bassUnchangedExpected = LoudnessFilterDesigner.design(configuration: bassOffsetConfig,
    outputRoles: [.frontRight], sampleRate: 96_000, availableHeadroomDBByOutput: [24])
require(bassOffsetFilters.firCoefficientsByChannel[0] == bassOffsetExpected.firCoefficientsByChannel[0]
    && bassOffsetFilters.sosCoefficientsByChannel[0] == bassOffsetExpected.sosCoefficientsByChannel[0]
    && bassOffsetFilters.firCoefficientsByChannel[1] == bassUnchangedExpected.firCoefficientsByChannel[0],
    "Bass fixed level offset contaminated another ISO lane or was not applied")

// Audit regressions (build210):
// 1. OutputTrimContractAuditor & AudioIncidentCaptureProcessingContext accept valid LFE alignments down to -114 dB.
let deep51Linear = Float(pow(10.0, -51.22 / 20.0))
let deep114Linear = Float(pow(10.0, -114.0 / 20.0))
let deepLFETargetAudit = OutputTrimContractAuditor.audit(
    expectedDecibels: [-51.22, -114.0],
    runtimeDiagnostics: [
        .init(currentLinearGain: deep51Linear, targetLinearGain: deep51Linear, snapshotGeneration: 7),
        .init(currentLinearGain: deep114Linear, targetLinearGain: deep114Linear, snapshotGeneration: 7)
    ]
)
require(deepLFETargetAudit.passed && deepLFETargetAudit.issue == .none,
        "OutputTrimContractAuditor rejected valid low-frequency alignment below -48 dB")
require(OutputTrimContractAuditor.audit(
    expectedDecibels: [-115.0],
    runtimeDiagnostics: [
        .init(
            currentLinearGain: Float(pow(10.0, -115.0 / 20.0)),
            targetLinearGain: Float(pow(10.0, -115.0 / 20.0)),
            snapshotGeneration: 7
        )
    ]
).issue == .invalidExpectedTarget,
        "OutputTrimContractAuditor accepted expected target below -114 dB")
let deepLFEIncidentContext = AudioIncidentCaptureProcessingContext(
    activeMatrixInputCount: 1,
    selectedMatrixGain: 1,
    outputTrimTargetDecibels: -51.22
)
require(!deepLFEIncidentContext.scalarComparisonAmbiguities.contains(.invalidOutputTrimTarget),
        "AudioIncidentCaptureProcessingContext rejected valid LFE alignment trim")
require(AudioIncidentCaptureProcessingContext(
    activeMatrixInputCount: 1,
    selectedMatrixGain: 1,
    outputTrimTargetDecibels: -115.0
).scalarComparisonAmbiguities.contains(.invalidOutputTrimTarget),
        "AudioIncidentCaptureProcessingContext accepted out-of-range trim below -114 dB")

// 2. MinimumPhaseDRCSolver lowest exact FFT bin must interpolate from points[0], not points.last.
let exactBinMeasured: [CalibrationFrequencyPoint] = [
    46.875, 55, 70, 90, 120, 160, 220, 300, 420, 600,
    850, 1_200, 1_800, 2_600, 3_800, 5_500, 7_500, 10_000
].enumerated().map { index, frequency in
    let t = Double(index) / 17.0
    return .init(frequencyHz: frequency, magnitudeDB: 6.0 - 12.0 * t, phaseDegrees: 0)
}
let exactBinDesign = try MinimumPhaseDRCSolver.design(
    measuredResponse: exactBinMeasured,
    configuration: .init(
        sampleRate: 48_000,
        tapCount: 4_096,
        lowerCorrectionFrequencyHz: 20,
        upperCorrectionFrequencyHz: 18_000,
        maximumBoostDB: 6,
        maximumCutDB: 10,
        deepNullDepthDB: 8,
        targetCurve: .flat
    )
)
let exactBinRequested = exactBinDesign.requestedCorrectionResponse.first { abs($0.frequencyHz - 46.875) < 0.001 }
let exactBinPredicted = exactBinDesign.predictedResponse.first { abs($0.frequencyHz - 46.875) < 0.001 }
require((exactBinRequested?.magnitudeDB ?? 0) < -4.0 && (exactBinPredicted?.magnitudeDB ?? 99) < 2.0,
        "MinimumPhaseDRCSolver applied top-end correction to exact lowest FFT bin")

// 3. FIRSummedHeadroomPlanner.reevaluateMatrix preserves static FIR failures and globalIssues.
let badStaticLane = FIRSummedHeadroomLaneReport(
    logicalOutputIndex: 0,
    speakerName: "L",
    activeMatrixInputCount: 1,
    matrixAbsoluteGainSum: 1.0,
    untrimmedFIRPeakGain: 2.0,
    laneCorrectionGain: 1.0,
    wetFIRPeakGain: 2.0,
    complementaryCrossfadePeakGain: 2.0,
    endToEndPeakBound: 2.0,
    issues: ["trim 後 FIR peak gain 2.0000（+6.02 dB）仍高於 unity。"]
)
let badStaticReport = FIRSummedHeadroomReport(
    lanes: [badStaticLane],
    globalIssues: ["FIR deployment 含重複 logical output。"]
)
var safeMatrixConfig = RouterConfiguration()
safeMatrixConfig.matrixInputCount = 1
safeMatrixConfig.matrixOutputCount = 1
safeMatrixConfig.matrixGains = [0.5]
let reevaluatedStatic = FIRSummedHeadroomPlanner.reevaluateMatrix(
    report: badStaticReport,
    configuration: safeMatrixConfig
)
require(!reevaluatedStatic.isSafe
            && reevaluatedStatic.globalIssues == badStaticReport.globalIssues
            && !reevaluatedStatic.lanes[0].issues.isEmpty,
        "reevaluateMatrix erased static FIR peak failure or globalIssues")

// 4. MatrixDSP preserves +12 dB direct-route gain when explicitly requested, while default Matrix clamps to +6 dB.
let directGainDSP = try MatrixDSP()
try directGainDSP.configure(inputCount: 1, outputCount: 1)
let plus12Linear = Float(pow(10.0, 12.0 / 20.0))
directGainDSP.setAllGains([plus12Linear], inputCount: 1, outputCount: 1)
require(abs(directGainDSP.gain(output: 0, input: 0) - 2.0) < 0.001,
        "Default Matrix setAllGains did not clamp to +6.02 dB")
directGainDSP.setAllGains([plus12Linear], inputCount: 1, outputCount: 1, maximumLinearGain: plus12Linear)
require(abs(directGainDSP.gain(output: 0, input: 0) - plus12Linear) < 0.01,
        "Direct-route setAllGains silently clamped +12 dB trim")

// 5. FIRAdmissionEvidenceStore.latestCompatible requires exact output device order matching deployment builder.
let orderTestDir = FileManager.default.temporaryDirectory.appendingPathComponent("amr-order-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: orderTestDir) }
let orderStore = FIRAdmissionEvidenceStore(directoryURL: orderTestDir)
let orderSaved = try orderStore.makeAndSave(
    snapshot: largerCallback, appVersion: "test", appBuild: "210",
    outputDeviceUIDs: ["dev-a", "dev-b"], offlineAB: largerCallbackAB,
    offlineBankCost: largerCallbackCost, requestedBufferFrames: 32
).evidence
require(orderStore.latestCompatible(
    sampleRate: 48_000, callbackFrames: 32, outputDeviceUIDs: ["dev-a", "dev-b"],
    laneCount: activationPlan.lanes.count, tapCount: activationPlan.maximumTapCount,
    partitionSize: activationPlan.partitionSize, observedCallbackFrames: 64
)?.evidence.id == orderSaved.id, "Exact-order admission lookup failed")
require(orderStore.latestCompatible(
    sampleRate: 48_000, callbackFrames: 32, outputDeviceUIDs: ["dev-b", "dev-a"],
    laneCount: activationPlan.lanes.count, tapCount: activationPlan.maximumTapCount,
    partitionSize: activationPlan.partitionSize, observedCallbackFrames: 64
) == nil, "Reordered output devices matched order-sensitive FIR admission cache")

// 6. Bilingual Localization (zh-Hant <-> en-US) defaults, scoped override, and zero CJK leaks in English mode.
require(AppLanguage.defaultLanguage == .zhHant, "Default app language must be zh-Hant")
require(AppLanguage.zhHant.htmlLang == "zh-Hant" && AppLanguage.enUS.htmlLang == "en-US", "htmlLang mismatch")
require(AppLanguage.zhHant.localeIdentifier == "zh_TW" && AppLanguage.enUS.localeIdentifier == "en_US", "localeIdentifier mismatch")
let initialLang = AppLocalization.current
func containsCJK(_ text: String) -> Bool {
    text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
}
AppLocalization.withLanguage(.enUS) {
    require(L("繁體", "English") == "English", "withLanguage(.enUS) did not select English")
    for role in CalibrationChannelRole.allCases {
        require(!containsCJK(role.title), "CJK leaked in en-US CalibrationChannelRole.title: \(role.title)")
    }
    for purpose in MeasurementPurpose.allCases {
        require(!containsCJK(purpose.title), "CJK leaked in en-US MeasurementPurpose.title: \(purpose.title)")
    }
    let routerErrors: [AudioRouterError] = [
        .noInputSelected, .noOutputSelected, .aggregateCreationFailed, .dspAllocationFailed,
        .tooManyChannels(direction: "Input", available: 128),
        .unsupportedSampleRate(device: "DAC", rate: 48000),
    ]
    for err in routerErrors {
        let desc = err.localizedDescription
        require(!containsCJK(desc), "CJK leaked in en-US AudioRouterError: \(desc)")
    }
    let quickStates: [LoudnessQuickControlState] = [
        .off, .disabling, .disableFailed, .waitingForRouter, .measurementBypass,
        .noRouting, .applying, .waitingForAudio, .active, .activeWithFailure, .failed,
    ]
    for q in quickStates {
        require(!containsCJK(q.label), "CJK leaked in en-US LoudnessQuickControlState: \(q.label)")
    }
}
require(AppLocalization.current == initialLang, "withLanguage(.enUS) did not restore prior language")
require(L("繁體", "English", language: .zhHant) == "繁體", "zh-Hant L(...) selection failed")

print("CoreModelOfflineTests: passed")
