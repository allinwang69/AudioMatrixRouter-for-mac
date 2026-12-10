import AudioMatrixCore
import Foundation

let configuration = SweepMeasurementConfiguration(
    sampleRate: 48_000,
    durationSeconds: 1,
    startFrequencyHz: 20,
    endFrequencyHz: 20_000,
    levelDBFS: -24,
    preRollSeconds: 0.25,
    tailSeconds: 0.5
)
let excitation = configuration.excitation()
let delayFrames = 240
var capture = Array(
    repeating: Float.zero,
    count: configuration.preRollFrames + excitation.count + configuration.tailFrames
)
for index in excitation.indices where configuration.preRollFrames + delayFrames + index < capture.count {
    capture[configuration.preRollFrames + delayFrames + index] = -excitation[index] * 0.25
}
let result = try SweepMeasurementAnalyzer.analyze(
    excitation: excitation,
    capture: capture,
    preRollFrames: configuration.preRollFrames,
    sampleRate: configuration.sampleRate,
    lowFrequencyRole: false
)
precondition(abs(result.arrivalMilliseconds - 5) < 0.1)
precondition(!result.impulsePositive)
precondition(result.timingConfidence > 0.5)
precondition(result.frequencyResponse.count > 100)
precondition(result.rawImpulseSampleRate == 48_000)
let passband = result.frequencyResponse.filter { (100...10_000).contains($0.frequencyHz) }
precondition(passband.map(\.magnitudeDB).max()! - passband.map(\.magnitudeDB).min()! < 1.5)

let lfeBand = CalibrationChannelRole.lfe.measurementSweepBand(sampleRate: 48_000)
let lfeConfiguration = SweepMeasurementConfiguration(
    sampleRate: 48_000,
    durationSeconds: 1,
    startFrequencyHz: lfeBand.startFrequencyHz,
    endFrequencyHz: lfeBand.endFrequencyHz,
    levelDBFS: -24,
    preRollSeconds: 0.1,
    tailSeconds: 0.1
)
let lfeExcitation = lfeConfiguration.excitation()
var lfeCapture = Array(
    repeating: Float.zero,
    count: lfeConfiguration.preRollFrames + lfeExcitation.count + lfeConfiguration.tailFrames
)
for index in lfeExcitation.indices {
    lfeCapture[lfeConfiguration.preRollFrames + index] = lfeExcitation[index]
}
let lfeResult = try SweepMeasurementAnalyzer.analyze(
    excitation: lfeExcitation,
    capture: lfeCapture,
    preRollFrames: lfeConfiguration.preRollFrames,
    sampleRate: lfeConfiguration.sampleRate,
    lowFrequencyRole: true,
    analysisFrequencyRange: lfeBand.startFrequencyHz...lfeBand.endFrequencyHz
)
precondition(!lfeResult.frequencyResponse.isEmpty)
precondition(lfeResult.frequencyResponse.allSatisfy {
    $0.frequencyHz >= 20 && $0.frequencyHz <= 120
})

let highRateConfiguration = SweepMeasurementConfiguration(
    sampleRate: 192_000,
    durationSeconds: 0.5,
    startFrequencyHz: 20,
    endFrequencyHz: 20_000,
    levelDBFS: -24,
    preRollSeconds: 0.05,
    tailSeconds: 0.05
)
let highRateExcitation = highRateConfiguration.excitation()
var highRateCapture = Array(
    repeating: Float.zero,
    count: highRateConfiguration.preRollFrames
        + highRateExcitation.count
        + highRateConfiguration.tailFrames
)
for index in highRateExcitation.indices {
    highRateCapture[highRateConfiguration.preRollFrames + index] = highRateExcitation[index]
}
let highRateResult = try SweepMeasurementAnalyzer.analyze(
    excitation: highRateExcitation,
    capture: highRateCapture,
    preRollFrames: highRateConfiguration.preRollFrames,
    sampleRate: highRateConfiguration.sampleRate,
    lowFrequencyRole: false
)
precondition(highRateResult.rawImpulseSampleRate == 96_000)
// Continuous fixed-speaker reference capture. Unknown HAL offset changes
// between takes must cancel, but target-vs-reference acoustic delay must not.
let commonConfiguration = SweepMeasurementConfiguration(sampleRate: 48_000,
    durationSeconds: 2, startFrequencyHz: 50, endFrequencyHz: 18_000,
    levelDBFS: -24, preRollSeconds: 0.5, tailSeconds: 0.5)
let commonProgram = try ESSClockSyncPilot.makeProgram(sweep: commonConfiguration.excitation(),
    sampleRate: 48_000, guardDurationSeconds: 0.5, pilotLevelDBFS: -24)
let commonTarget = LevelCalibrationTarget(channelID: "synthetic-target", displayName: "Synthetic",
    outputIndex: 1, role: .frontRight)
for transport in [200, 900, 5_760, 12_000] {
    var fixedReferenceCapture = Array(repeating: Float.zero,
        count: commonConfiguration.preRollFrames + commonProgram.samples.count + commonConfiguration.tailFrames)
    for frame in commonProgram.samples.indices {
        let isTarget = commonProgram.sweepRange.contains(frame)
        let index = commonConfiguration.preRollFrames + frame + transport + (isTarget ? 144 : 48)
        if fixedReferenceCapture.indices.contains(index) {
            fixedReferenceCapture[index] += commonProgram.samples[frame]
        }
    }
    let measured = try CommonTimingAlignment.analyze(target: commonTarget, program: commonProgram,
        capture: fixedReferenceCapture, configuration: commonConfiguration, microphoneCalibration: [])
    precondition(abs(measured.take.relativeArrivalMS - 2) < 0.06,
        "fixed reference normalization removed acoustic delay or retained restart latency")
}
// The fixed reference can arrive >100ms after recording starts, while target
// ESS analysis picks a spurious early onset. Pilot acquisition must not use
// that target arrival as its search hint (build182 Ltf After regression).
var delayedReferenceCapture = Array(repeating: Float.zero,
    count: commonConfiguration.preRollFrames + commonProgram.samples.count + commonConfiguration.tailFrames)
let referenceTransport = 5_760
for frame in commonProgram.samples.indices {
    let index = commonConfiguration.preRollFrames + frame + referenceTransport
    if delayedReferenceCapture.indices.contains(index) { delayedReferenceCapture[index] = commonProgram.samples[frame] }
}
let wrongHintPilot = try ESSClockSyncPilot.estimate(program: commonProgram, capture: delayedReferenceCapture,
    preRollFrames: commonConfiguration.preRollFrames, approximateArrivalMilliseconds: 2, searchMilliseconds: 100)
precondition(!wrongHintPilot.reliable || wrongHintPilot.leadingAbsoluteCorrelation < 0.2,
    "fixture failed to reproduce target-seeded pilot miss")
let independentlyLocatedPilot = try ESSClockSyncPilot.estimateFixedReference(program: commonProgram,
    capture: delayedReferenceCapture, preRollFrames: commonConfiguration.preRollFrames)
precondition(independentlyLocatedPilot.reliable && independentlyLocatedPilot.leadingAbsoluteCorrelation > 0.99
    && independentlyLocatedPilot.trailingAbsoluteCorrelation > 0.99
    && abs(independentlyLocatedPilot.leadingPilotPositionFrames
        - Double(commonConfiguration.preRollFrames + referenceTransport)) < 0.1,
    "independent reference acquisition did not recover delayed pilot")
var missingLeadingPilot = delayedReferenceCapture
for frame in commonProgram.leadingPilotRange {
    missingLeadingPilot[commonConfiguration.preRollFrames + referenceTransport + frame] = 0
}
do {
    _ = try ESSClockSyncPilot.estimateFixedReference(program: commonProgram, capture: missingLeadingPilot,
        preRollFrames: commonConfiguration.preRollFrames)
    preconditionFailure("missing leading pilot acquired target ESS/trailing pilot")
} catch { }
print("Independent fixed-reference pilot regression tests passed")
// The pilot remains clean, but a low-level target plus steady background must
// expose a specifically retryable SNR failure with numeric diagnostics.
var noisyCommonCapture = Array(repeating: Float.zero,
    count: commonConfiguration.preRollFrames + commonProgram.samples.count + commonConfiguration.tailFrames)
for frame in noisyCommonCapture.indices {
    noisyCommonCapture[frame] = Float(0.001 * sin(2 * Double.pi * 1234 * Double(frame) / 48_000))
}
for frame in commonProgram.samples.indices {
    let target = commonProgram.sweepRange.contains(frame)
    let destination = commonConfiguration.preRollFrames + frame + (target ? 144 : 48) + 200
    if noisyCommonCapture.indices.contains(destination) {
        noisyCommonCapture[destination] += commonProgram.samples[frame] * (target ? 0.01 : 1)
    }
}
do {
    _ = try CommonTimingAlignment.analyze(target: commonTarget, program: commonProgram,
        capture: noisyCommonCapture, configuration: commonConfiguration, microphoneCalibration: [])
    preconditionFailure("low-SNR shared timing silently passed")
} catch let failure as CommonTimingAnalysisFailure {
    precondition(failure.retryable && failure.message.contains("SNR")
        && (failure.metrics["snrDB"] ?? 100) < 20)
}
var clippedCommonCapture = noisyCommonCapture
clippedCommonCapture[0] = 1
do {
    _ = try CommonTimingAlignment.analyze(target: commonTarget, program: commonProgram,
        capture: clippedCommonCapture, configuration: commonConfiguration, microphoneCalibration: [])
    preconditionFailure("clipping silently passed")
} catch let failure as CommonTimingAnalysisFailure {
    precondition(!failure.retryable && failure.metrics["clippedSamples"] == 1)
}
// Timing-only locator: out-of-band noise must not become an early onset;
// genuine direct sound must not be replaced by a stronger late reflection.
let timingRate = 48_000.0
let timingCount = 32_768
var timingRandom: UInt64 = 0x182
func timingNoise() -> Float {
    timingRandom = timingRandom &* 6364136223846793005 &+ 1
    return Float(Double((timingRandom >> 32) & 0xffff) / 65535 - 0.5)
}
var pollutedImpulse = (0..<timingCount).map { frame in
    timingNoise() * 0.02 + Float(0.3 * sin(2 * Double.pi * 15000 * Double(frame) / Double(timingCount)))
}
pollutedImpulse[4800] += 1
let locatedFull = try CommonTimingArrivalLocator.locate(impulse: pollutedImpulse,
    sampleRate: timingRate, measuredBand: 20...20_000, lowFrequency: false,
    referenceLatencyMilliseconds: 90)
precondition(abs(locatedFull.arrivalMilliseconds - 100) < 0.06,
    "out-of-band interference was mistaken for an early arrival")
precondition(locatedFull.evidence.thresholdToNoiseRatio >= 6)
var reflectionImpulse = Array(repeating: Float.zero, count: timingCount)
reflectionImpulse[2400] = -0.4
reflectionImpulse[4800] = 1
let direct = try CommonTimingArrivalLocator.locate(impulse: reflectionImpulse,
    sampleRate: timingRate, measuredBand: 20...20_000, lowFrequency: false,
    referenceLatencyMilliseconds: 45)
precondition(abs(direct.arrivalMilliseconds - 50) < 0.06,
    "stronger late reflection replaced genuine direct sound")
precondition(direct.timingImpulse[2400] < 0, "band limiting lost direct-sound polarity")
// LF is an envelope anchor, not a broadband peak or cycle-dependent polarity.
for sign: Float in [1, -1] {
    var lowImpulse = Array(repeating: Float.zero, count: timingCount)
    lowImpulse[4800] = sign
    let locatedLow = try CommonTimingArrivalLocator.locate(impulse: lowImpulse,
        sampleRate: timingRate, measuredBand: 20...120, lowFrequency: true,
        referenceLatencyMilliseconds: 90)
    precondition(abs(locatedLow.arrivalMilliseconds - 100) < 0.1)
    precondition(locatedLow.evidence.method == "band-limited-envelope")
}
let noiseOnly = (0..<timingCount).map { _ in timingNoise() }
do {
    _ = try CommonTimingArrivalLocator.locate(impulse: noiseOnly, sampleRate: timingRate,
        measuredBand: 20...20_000, lowFrequency: false, referenceLatencyMilliseconds: 90)
    preconditionFailure("noise-only IR admitted as a credible Timing peak")
} catch is CommonTimingAnalysisFailure {}
let continuousLowTone = (0..<timingCount).map { frame in
    Float(sin(2 * Double.pi * 55 * Double(frame) / Double(timingCount)))
}
do {
    _ = try CommonTimingArrivalLocator.locate(impulse: continuousLowTone, sampleRate: timingRate,
        measuredBand: 20...120, lowFrequency: true, referenceLatencyMilliseconds: 90)
    preconditionFailure("continuous LF tone admitted as a localized arrival")
} catch is CommonTimingAnalysisFailure {}
var lateOnly = Array(repeating: Float.zero, count: timingCount)
lateOnly[14400] = 1 // 300 ms, outside the 90 +/- 100 ms reference window.
do {
    _ = try CommonTimingArrivalLocator.locate(impulse: lateOnly, sampleRate: timingRate,
        measuredBand: 20...20_000, lowFrequency: false, referenceLatencyMilliseconds: 90)
    preconditionFailure("out-of-window peak was clamped into a valid Timing result")
} catch is CommonTimingAnalysisFailure {}
var invalidImpulse = reflectionImpulse
invalidImpulse[10] = .nan
do {
    _ = try CommonTimingArrivalLocator.locate(impulse: invalidImpulse, sampleRate: timingRate,
        measuredBand: 20...20_000, lowFrequency: false, referenceLatencyMilliseconds: 90)
    preconditionFailure("non-finite IR silently sanitized")
} catch let failure as CommonTimingAnalysisFailure {
    precondition(!failure.retryable)
}
print("SweepAnalyzerOfflineTests: passed")
