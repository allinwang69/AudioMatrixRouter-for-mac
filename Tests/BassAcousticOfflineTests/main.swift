import AudioMatrixCore
import Foundation

func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}

let position = MeasurementPositionID(rawValue: "bass-room")
let frequencies = (0...55).map { 20*pow(2,Double($0)/12) }.filter { $0 <= 400 }
func response(db: Double, phase: Double = 0) -> [CalibrationFrequencyPoint] {
    frequencies.map { .init(frequencyHz:$0, magnitudeDB:db,phaseDegrees:phase) }
}
func take(_ points: [CalibrationFrequencyPoint]) -> BassAcousticTake {
    .init(response:points,signalToNoiseDB:40,referenceLatencyMS:80,residualDriftPPM:0,rawAssetIDs:[UUID(),UUID()])
}
func attempt(_ component: BassAcousticComponent, _ points: [CalibrationFrequencyPoint]) -> MeasurementWorkbenchAttempt {
    var value = MeasurementWorkbenchAttempt(purpose:.bassAfter, positionID:position,
        channelID:"main-L",channelName:"L",contextSignature:"same")
    value.outcome = .usable; value.bassComponent = component; value.bassTakes = [take(points),take(points)]
    value.bassPlaybackReceipt = "FIR pre-trim is owned by bank; final=-23 dB; dynamic Loudness bypassed"
    return value
}
var group = MeasurementWorkbenchGroup(name:"Bass fixture",profileID:UUID())
group.attempts = [attempt(.main,response(db:-6.020599913)),attempt(.sub,response(db:-6.020599913)),attempt(.sum,response(db:0))]
func report(_ group: MeasurementWorkbenchGroup, context: String = "same") -> BassAcousticReport {
    BassAcousticMeasurement.report(group:group,position:position,channelID:"main-L",context:context,crossoverHz:80)
}
require(report(group).passed,"coherent equal-gain sum was rejected")
require(!report(group,context:"changed-bank").passed,"mismatched playback accepted")
var failed = group
var replacement = attempt(.sub,response(db:-6)); replacement.outcome = .failed
failed.attempts.append(replacement)
require(!report(failed).passed,"new failure was masked by older PASS")
failed.attempts.append(attempt(.sub,response(db:-6.020599913)))
require(report(failed).passed,"single-component retake did not preserve other usable cells")
var duplicate = group
let repeatedIDs = duplicate.attempts[1].bassTakes?[0].rawAssetIDs ?? []
duplicate.attempts[1].bassTakes?[1].rawAssetIDs = repeatedIDs
require(!report(duplicate).passed,"same Raw was accepted as two independent recordings")
duplicate = group; duplicate.attempts[1].bassTakes?[0].rawAssetIDs = [UUID()]
require(!report(duplicate).passed,"incomplete Raw receipt accepted")
var badRepeat = group
badRepeat.attempts[1].bassTakes?[1].response = response(db:-3)
require(!report(badRepeat).passed,"magnitude repeatability not enforced")
badRepeat = group; badRepeat.attempts[1].bassTakes?[1].response = response(db:-6.020599913,phase:35)
require(!report(badRepeat).passed,"phase repeatability not enforced")
var badPrediction = group; badPrediction.attempts[2] = attempt(.sum,response(db:5))
require(!report(badPrediction).passed,"sum prediction disagreement accepted")
var flippedSum = group; flippedSum.attempts[2] = attempt(.sum,response(db:0,phase:180))
require(!report(flippedSum).passed,"same-magnitude phase-inverted measured sum accepted")
var badGrid = group; badGrid.attempts[2].bassTakes?[0].response[2].frequencyHz += 0.1
require(!report(badGrid).passed,"different frequency grids accepted")
var cancel = group
cancel.attempts[0] = attempt(.main,response(db:-6.020599913,phase:-85))
cancel.attempts[1] = attempt(.sub,response(db:-6.020599913,phase:85))
cancel.attempts[2] = attempt(.sum,response(db:20*log10(cos(85 * .pi/180))))
require(!report(cancel).passed && (report(cancel).cancellationDB ?? 0) > 10,"severe cancellation not reported")
let roundtrip = try JSONDecoder().decode(MeasurementWorkbenchGroup.self,from:JSONEncoder().encode(group))
require(roundtrip == group && report(roundtrip).passed,"Bass receipts did not survive persistence")
var interrupted = group; interrupted.attempts[2].outcome = .running; interrupted.recoverInterruptedRuns()
require(!report(interrupted).passed,"interrupted capture retained PASS")
var legacy = MeasurementWorkbenchAttempt(purpose:.before,positionID:position,channelID:"L",channelName:"L",contextSignature:"old")
legacy.outcome = .usable
let legacyDecoded = try JSONDecoder().decode(MeasurementWorkbenchAttempt.self,from:JSONEncoder().encode(legacy))
require(legacyDecoded.bassComponent == nil && legacyDecoded.bassTakes == nil,"legacy attempt migration failed")

let config = SweepMeasurementConfiguration(sampleRate:48_000,durationSeconds:4,startFrequencyHz:20,endFrequencyHz:400,
    levelDBFS:-24,preRollSeconds:0.5,tailSeconds:1)
let sweep = config.excitation()
let program = try BassAcousticMeasurement.program(sweep:sweep,sampleRate:config.sampleRate,guardSeconds:1.2,levelDBFS:-24)
let longProgram = try BassAcousticMeasurement.program(sweep:config.excitation(),sampleRate:48_000,guardSeconds:5.5,levelDBFS:-24)
require(longProgram.samples.count > CalibrationMeasurementBufferSizing.capacityFrameCount(sampleRate:48_000)
    && longProgram.samples.count+config.preRollFrames+config.tailFrames <= CalibrationMeasurementBufferSizing.maximumFrameCount,
    "long FIR tail must use explicitly larger bounded measurement capacity")
let preflight = try program.referencePreflightProgram()
require(preflight.samples[preflight.sweepRange].allSatisfy { $0 == 0 },"preflight emitted bass")
require(Array(preflight.samples[program.leadingPilotRange]) == program.pilot,"preflight changed reference")
var acoustic = MeasurementWorkbenchGroup(name:"synthetic acoustic sum",profileID:UUID())
for component in BassAcousticComponent.allCases {
    var cell = attempt(component,[]); cell.bassTakes = []
    for transport in [4_000,4_700] {
        var capture = (0..<(config.preRollFrames+program.samples.count+config.tailFrames)).map {
            Float(0.000002*sin(Double($0)*0.137))
        }
        for i in program.samples.indices {
            let start = config.preRollFrames+i+transport
            if program.sweepRange.contains(i) {
                if component != .sub { capture[start+96] += 0.35*program.samples[i] }
                if component != .main { capture[start+192] += 0.25*program.samples[i] }
            } else { capture[start] += 0.5*program.samples[i] }
        }
        let recorded: [Float]
        if transport == 4_700 {
            // Independent microphone clock at +420 ppm, not only a shifted
            // callback origin. No target-peak alignment is allowed.
            recorded = capture.indices.map { i in
                let source = Double(i)/1.00042
                let lo = Int(source), fraction = Float(source-Double(lo))
                guard lo+1 < capture.count else { return Float.zero }
                return capture[lo]*(1-fraction)+capture[lo+1]*fraction
            }
        } else { recorded = capture }
        let result = try BassAcousticMeasurement.analyze(program:program,capture:recorded,configuration:config,
            microphoneCalibration:[],rawAssetIDs:[UUID(),UUID()])
        require(result.signalToNoiseDB >= 20 && abs(result.residualDriftPPM) <= 5,"synthetic quality failed")
        cell.bassTakes?.append(result)
    }
    acoustic.attempts.append(cell)
}
let acousticReport = report(acoustic)
require(acousticReport.passed,"reference-normalized measured sum failed: \(acousticReport.detail)")
require((acousticReport.residualRMSDB ?? 9) < 0.1,"coherent prediction error too large")
var clipped = Array(repeating:Float.zero,count:config.preRollFrames+program.samples.count+config.tailFrames)
clipped[100] = 1
do {
    _ = try BassAcousticMeasurement.analyze(program:program,capture:clipped,configuration:config,
        microphoneCalibration:[],rawAssetIDs:[UUID(),UUID()])
    fatalError("clipping accepted")
} catch {}

// MARK: - Build 212: Active-Passband SNR for Bass After (.sub stopband + broadband noise)
do {
    // Construct a realistic SUB capture: 20-400 Hz sweep attenuated above 80 Hz (2nd-order LPF),
    // mixed with broadband white-like noise so naive 0-24 kHz SNR is < 15 dB while 20-113 Hz active SNR >= 20 dB.
    let subTotal = config.preRollFrames + program.samples.count + config.tailFrames
    var subCapture = Array(repeating: Float.zero, count: subTotal)
    var rng: UInt64 = 0x1234_5678_9ABC_DEF0
    func nextNoise() -> Float {
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        let u = Double((rng >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2.0 - 1.0
        return Float(u * 0.0025)
    }
    for i in 0..<subTotal { subCapture[i] = nextNoise() }
    // Apply simple 2-pole low-pass at 80 Hz to the sweep segment only.
    let rc = 1.0 / (2.0 * Double.pi * 80.0)
    let alpha = (1.0 / config.sampleRate) / (rc + 1.0 / config.sampleRate)
    var lp1 = 0.0, lp2 = 0.0
    let transport = 4_000
    for i in program.samples.indices {
        let idx = config.preRollFrames + i + transport
        guard idx < subTotal else { break }
        if program.sweepRange.contains(i) {
            let x = Double(program.samples[i]) * 0.65
            lp1 += alpha * (x - lp1)
            lp2 += alpha * (lp1 - lp2)
            subCapture[idx] += Float(lp2)
        } else {
            subCapture[idx] += 0.55 * program.samples[i]
        }
    }
    let subTake = try BassAcousticMeasurement.analyze(
        program: program, capture: subCapture, configuration: config,
        microphoneCalibration: [], rawAssetIDs: [UUID(), UUID()],
        component: .sub, crossoverHz: 80
    )
    require(subTake.signalToNoiseDB >= 20, "Active-passband SUB SNR should pass: got \(subTake.signalToNoiseDB)")

    // Pure noise + pilots (no sweep) must still be strictly rejected!
    var noiseOnly = Array(repeating: Float.zero, count: subTotal)
    for i in 0..<subTotal { noiseOnly[i] = nextNoise() }
    for i in program.samples.indices where !program.sweepRange.contains(i) {
        let idx = config.preRollFrames + i + transport
        if idx < subTotal { noiseOnly[idx] += 0.55 * program.samples[i] }
    }
    do {
        _ = try BassAcousticMeasurement.analyze(
            program: program, capture: noiseOnly, configuration: config,
            microphoneCalibration: [], rawAssetIDs: [UUID(), UUID()],
            component: .sub, crossoverHz: 80
        )
        fatalError("Noise-only SUB capture should have been rejected")
    } catch {}
}

// MARK: - Build 212: BandLimitedLevelCalibration (500–2000 Hz & 40–80 Hz pink noise + ESS broadband trims)
do {
    let sr = 48_000.0
    let micCurve = try MicrophoneCalibrationCurve(contents: "20 0\n500 2.0\n2000 2.0\n20000 0\n")
    let flatMicCurve = try MicrophoneCalibrationCurve(contents: "20 0\n20000 0\n")
    let pink = try BandLimitedLevelCalibration.pinkNoise(
        sampleRate: sr, bandHz: BandLimitedLevelCalibration.fullRangeBandHz, rmsDBFS: -25.0
    )
    let preRoll = Int((BandLimitedLevelCalibration.preRollSeconds * sr).rounded())
    let tail = Int((BandLimitedLevelCalibration.tailSeconds * sr).rounded())
    var cap = Array(repeating: Float.zero, count: preRoll + pink.count + tail)
    var rng: UInt64 = 0xCAFE_BABE_1234_5678
    for i in cap.indices {
        rng = rng &* 6364136223846793005 &+ 1
        let n = Float((Double((rng >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2.0 - 1.0) * 1e-5)
        cap[i] = n
    }
    let gain = Float(pow(10.0, -6.0 / 20.0)) // -6 dB room path
    for i in pink.indices { cap[preRoll + i] += pink[i] * gain }
    let res = try BandLimitedLevelCalibration.analyze(
        capture: cap, sampleRate: sr, bandHz: BandLimitedLevelCalibration.fullRangeBandHz, microphone: micCurve
    )
    // Expected corrected level: -25 dBFS - 6 dB path - 2 dB mic cal = -33.0 dBFS
    require(abs(res.levelDBFS - (-33.0)) < 0.35, "Pink noise level recovery off: \(res.levelDBFS)")
    require(res.signalToNoiseDB > 40, "Expected high in-band SNR: \(res.signalToNoiseDB)")

    // Low-frequency 40–80 Hz pink noise works identically.
    let lfPink = try BandLimitedLevelCalibration.pinkNoise(
        sampleRate: sr, bandHz: BandLimitedLevelCalibration.lowFrequencyBandHz, rmsDBFS: -35.0
    )
    var lfCap = Array(repeating: Float.zero, count: preRoll + lfPink.count + tail)
    for i in lfPink.indices { lfCap[preRoll + i] = lfPink[i] }
    let lfRes = try BandLimitedLevelCalibration.analyze(
        capture: lfCap, sampleRate: sr, bandHz: BandLimitedLevelCalibration.lowFrequencyBandHz,
        microphone: flatMicCurve
    )
    require(abs(lfRes.levelDBFS - (-35.0)) < 0.40, "LF pink noise level recovery off: \(lfRes.levelDBFS)")

    // Clipping rejection
    var badClip = cap
    badClip[preRoll + 100] = 0.95
    do {
        _ = try BandLimitedLevelCalibration.analyze(
            capture: badClip, sampleRate: sr, bandHz: BandLimitedLevelCalibration.fullRangeBandHz, microphone: micCurve
        )
        fatalError("Clipped pink noise capture accepted")
    } catch {}

    // Low-SNR rejection (genuinely noise-only buffer with no pink noise signal)
    var silentNoiseOnly = Array(repeating: Float.zero, count: preRoll + pink.count + tail)
    for i in silentNoiseOnly.indices {
        rng = rng &* 6364136223846793005 &+ 1
        silentNoiseOnly[i] = Float((Double((rng >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2.0 - 1.0) * 1e-5)
    }
    do {
        _ = try BandLimitedLevelCalibration.analyze(
            capture: silentNoiseOnly, sampleRate: sr, bandHz: BandLimitedLevelCalibration.fullRangeBandHz, microphone: micCurve
        )
        fatalError("Noise-only pink noise capture accepted")
    } catch {}

    // Build 215: Transient immunity (median overlapping Hann sub-windows)
    // Inject a brief 80 ms +18 dB in-band knock into pre-roll; must NOT poison noise floor or drop reading!
    let burstFrames = Int(0.08 * sr)
    var preRollBurstCap = cap
    let burstStartPre = Int(0.25 * sr)
    for k in 0..<burstFrames where (burstStartPre + k) < preRoll {
        preRollBurstCap[burstStartPre + k] += Float(0.20 * sin(2.0 * Double.pi * 1000.0 * Double(k) / sr))
    }
    let preBurstRes = try BandLimitedLevelCalibration.analyze(
        capture: preRollBurstCap, sampleRate: sr, bandHz: BandLimitedLevelCalibration.fullRangeBandHz, microphone: micCurve
    )
    require(abs(preBurstRes.levelDBFS - res.levelDBFS) < 0.45,
            "Pre-roll transient poisoned pink level: \(preBurstRes.levelDBFS) vs \(res.levelDBFS)")
    require(preBurstRes.signalToNoiseDB > 30,
            "Pre-roll transient collapsed SNR: \(preBurstRes.signalToNoiseDB)")

    // Inject a brief 80 ms +18 dB in-band knock into steady-state; must NOT spike reading!
    var steadyBurstCap = cap
    let burstStartSteady = preRoll + Int(1.0 * sr)
    for k in 0..<burstFrames where (burstStartSteady + k) < steadyBurstCap.count {
        steadyBurstCap[burstStartSteady + k] += Float(0.20 * sin(2.0 * Double.pi * 1000.0 * Double(k) / sr))
    }
    let steadyBurstRes = try BandLimitedLevelCalibration.analyze(
        capture: steadyBurstCap, sampleRate: sr, bandHz: BandLimitedLevelCalibration.fullRangeBandHz, microphone: micCurve
    )
    require(abs(steadyBurstRes.levelDBFS - res.levelDBFS) < 0.45,
            "Steady-state transient poisoned pink level: \(steadyBurstRes.levelDBFS) vs \(res.levelDBFS)")

    // Offline ESS 500–2,000 Hz broadband match trims (pre-FIR vs post-FIR)
    let essCfg = SweepMeasurementConfiguration(
        sampleRate: sr, durationSeconds: 2, startFrequencyHz: 20, endFrequencyHz: 20_000,
        levelDBFS: -25, preRollSeconds: 0.25, tailSeconds: 0.25
    )
    let essExc = essCfg.excitation()
    func makeESSCapture(gainDB: Double) -> [Float] {
        let g = Float(pow(10.0, gainDB / 20.0))
        return Array(repeating: Float.zero, count: essCfg.preRollFrames)
            + essExc.map { $0 * g }
            + Array(repeating: Float.zero, count: essCfg.tailFrames)
    }
    let firBoost3dB: [Float] = [Float(pow(10.0, 3.0 / 20.0))] + Array(repeating: 0, count: 63)
    let firUnity: [Float] = [1.0] + Array(repeating: 0, count: 63)
    let essInputs: [BandLimitedLevelCalibration.BroadbandESSInput] = [
        .init(channelID: "L", channelName: "Out 1", role: .frontLeft, sessionID: "sL", currentTrimDB: -2,
              sampleRate: sr, excitation: essExc, capture: makeESSCapture(gainDB: -10),
              preRollFrames: essCfg.preRollFrames, sweepStartFrame: 0, sweepFrameCount: essExc.count,
              tailFrames: essCfg.tailFrames, firCoefficients: firUnity, firFilterID: "fL"),
        .init(channelID: "R", channelName: "Out 2", role: .frontRight, sessionID: "sR", currentTrimDB: -2,
              sampleRate: sr, excitation: essExc, capture: makeESSCapture(gainDB: -14),
              preRollFrames: essCfg.preRollFrames, sweepStartFrame: 0, sweepFrameCount: essExc.count,
              tailFrames: essCfg.tailFrames, firCoefficients: firBoost3dB, firFilterID: "fR"),
        .init(channelID: "S", channelName: "Out 17", role: .rearLeft, sessionID: "sS", currentTrimDB: 0,
              sampleRate: sr, excitation: essExc, capture: makeESSCapture(gainDB: -18),
              preRollFrames: essCfg.preRollFrames, sweepStartFrame: 0, sweepFrameCount: essExc.count,
              tailFrames: essCfg.tailFrames, firCoefficients: firUnity, firFilterID: "fS"),
    ]
    let preReport = try BandLimitedLevelCalibration.estimateBroadbandMatchTrims(inputs: essInputs, includeActiveFIR: false)
    let postReport = try BandLimitedLevelCalibration.estimateBroadbandMatchTrims(inputs: essInputs, includeActiveFIR: true)
    // Pre-FIR: L=-10, R=-14, S=-18 -> trims L=-8, R=-4, S=0
    require(abs(preReport.channels[0].recommendedTrimDB - (-8.0)) < 0.15, "Pre-FIR L trim mismatch: \(preReport.channels[0].recommendedTrimDB)")
    require(abs(preReport.channels[1].recommendedTrimDB - (-4.0)) < 0.15, "Pre-FIR R trim mismatch: \(preReport.channels[1].recommendedTrimDB)")
    require(abs(preReport.channels[2].recommendedTrimDB - 0.0) < 0.05, "Pre-FIR S trim mismatch")
    // Post-FIR: R gets +3 dB FIR -> post R=-11 -> trim R=-7
    require(abs(postReport.channels[1].recommendedTrimDB - (-7.0)) < 0.15, "Post-FIR R trim mismatch: \(postReport.channels[1].recommendedTrimDB)")
}

// MARK: - Build 212: CrossoverPhaseOptimizer (Direct, Sum-Minus-Main, and Joint Multi-Main)
do {
    let fc = 80.0
    // Create realistic LR4-like magnitude slopes around 80 Hz, with SUB currently too early by 10.50 ms and inverted!
    // At 80 Hz, +360*80*0.0105 + 180 = 482.4 deg (122.4 deg phase error), causing heavy crossover cancellation.
    // Adding +10.50 ms delay to SUB (3.00 -> 13.50 ms) AND flipping polarity (false -> true) restores 0 deg phase lock!
    let trueDeltaMS = 10.50
    let mainPoints = frequencies.map { f -> CalibrationFrequencyPoint in
        let r = f / fc
        let mag = 1.0 / sqrt(1.0 + pow(1.0 / max(1e-4, r), 8.0)) // HPF-like magnitude
        return CalibrationFrequencyPoint(frequencyHz: f, magnitudeDB: 20 * log10(max(1e-6, mag)), phaseDegrees: 0)
    }
    let subPointsMisaligned = frequencies.map { f -> CalibrationFrequencyPoint in
        let r = f / fc
        let mag = 1.0 / sqrt(1.0 + pow(r, 8.0)) // LPF-like magnitude
        // Currently SUB leads by trueDeltaMS (+phase) and is polarity-inverted (+180 deg).
        let phase = SweepMeasurementAnalyzer.wrappedDegrees(+360.0 * f * (trueDeltaMS / 1000.0) + 180.0)
        return CalibrationFrequencyPoint(frequencyHz: f, magnitudeDB: 20 * log10(max(1e-6, mag)), phaseDegrees: phase)
    }
    let sumPointsMisaligned = zip(mainPoints, subPointsMisaligned).map { m, s -> CalibrationFrequencyPoint in
        let am = pow(10.0, m.magnitudeDB / 20.0), pm = m.phaseDegrees * .pi / 180.0
        let asub = pow(10.0, s.magnitudeDB / 20.0), psub = s.phaseDegrees * .pi / 180.0
        let re = am * cos(pm) + asub * cos(psub), im = am * sin(pm) + asub * sin(psub)
        return CalibrationFrequencyPoint(
            frequencyHz: m.frequencyHz,
            magnitudeDB: 20 * log10(max(1e-15, hypot(re, im))),
            phaseDegrees: atan2(im, re) * 180.0 / .pi
        )
    }

    let directOpt = try CrossoverPhaseOptimizer.optimize(
        inputs: [.init(channelID: "L", channelName: "L", crossoverHz: fc, main: mainPoints, sub: subPointsMisaligned, subSource: .measuredDirect)],
        currentSubDelayMS: 3.0, currentSubInvertPolarity: false
    )
    require(directOpt.recommended.invertPolarity == true, "Optimizer failed to detect polarity flip")
    require(abs(directOpt.recommended.delayMS - 13.50) <= 0.05, "Optimizer delay off: \(directOpt.recommended.delayMS)")
    require(directOpt.current.maxCancellationDB > 3.0, "Baseline cancellation unexpectedly small: \(directOpt.current.maxCancellationDB)")
    require(directOpt.recommended.maxCancellationDB < 0.25, "Optimized cancellation too high: \(directOpt.recommended.maxCancellationDB)")
    require(directOpt.recommended.gainImprovementDB > 1.5, "Expected significant gain improvement: \(directOpt.recommended.gainImprovementDB)")

    // Derived Sum - Main mode recovers identical solution!
    let derivedSub = try CrossoverPhaseOptimizer.deriveSubFromSumMinusMain(main: mainPoints, sum: sumPointsMisaligned)
    let derivedOpt = try CrossoverPhaseOptimizer.optimize(
        inputs: [.init(channelID: "L", channelName: "L", crossoverHz: fc, main: mainPoints, sub: derivedSub, subSource: .derivedFromSumMinusMain)],
        currentSubDelayMS: 3.0, currentSubInvertPolarity: false
    )
    require(derivedOpt.subSource == .derivedFromSumMinusMain, "Expected derived sub source badge")
    require(derivedOpt.recommended.invertPolarity == true && abs(derivedOpt.recommended.delayMS - 13.50) <= 0.05,
            "Derived optimizer mismatch: \(derivedOpt.recommended.delayMS) pol=\(derivedOpt.recommended.invertPolarity)")

    // Multi-main joint optimization (L and R sharing one SUB)
    let jointOpt = try CrossoverPhaseOptimizer.optimize(
        inputs: [
            .init(channelID: "L", channelName: "L", crossoverHz: fc, main: mainPoints, sub: subPointsMisaligned, subSource: .measuredDirect),
            .init(channelID: "R", channelName: "R", crossoverHz: fc, main: mainPoints, sub: subPointsMisaligned, subSource: .measuredDirect),
        ],
        currentSubDelayMS: 3.0, currentSubInvertPolarity: false
    )
    require(jointOpt.channelIDs == ["L", "R"] && jointOpt.recommended.invertPolarity == true && abs(jointOpt.recommended.delayMS - 13.50) <= 0.05,
            "Joint optimizer failed")

    // MARK: - Build 213: Optional Manual Mains-Hum Single-Bin Exclusion (50 / 60 Hz)
    var humGroup = group
    if let idx60 = frequencies.firstIndex(where: { abs($0 - 60.0) <= 1.5 }) {
        humGroup.attempts[0].bassTakes?[1].response[idx60].magnitudeDB += 9.5
        humGroup.attempts[0].bassTakes?[1].response[idx60].phaseDegrees = 170
        humGroup.attempts[2].bassTakes?[0].response[idx60].magnitudeDB -= 6.0
        humGroup.attempts[2].bassTakes?[1].response[idx60].magnitudeDB -= 6.0
        // Default (.none) and wrong mains frequency (.hz50) must strictly reject the 60 Hz glitch.
        let strictReport = BassAcousticMeasurement.report(
            group: humGroup, position: position, channelID: "main-L", context: "same",
            crossoverHz: 80, mainsHumExclusion: .none
        )
        require(!strictReport.passed, "Strict default should reject 60 Hz single-bin glitch")
        let wrong50Report = BassAcousticMeasurement.report(
            group: humGroup, position: position, channelID: "main-L", context: "same",
            crossoverHz: 80, mainsHumExclusion: .hz50
        )
        require(!wrong50Report.passed, "50 Hz exclusion must not mask a 60 Hz glitch")
        // Explicit manual 60 Hz exclusion passes and transparently stamps the report detail.
        let excluded60Report = BassAcousticMeasurement.report(
            group: humGroup, position: position, channelID: "main-L", context: "same",
            crossoverHz: 80, mainsHumExclusion: .hz60
        )
        require(excluded60Report.passed, "Manual 60 Hz exclusion should pass: \(excluded60Report.detail)")
        require(excluded60Report.detail.contains("60 Hz"), "Excluded 60 Hz report must explicitly disclose exclusion")

        var corruptedMain = mainPoints
        corruptedMain[idx60].magnitudeDB += 12
        corruptedMain[idx60].phaseDegrees = 180
        let optWith60Excl = try CrossoverPhaseOptimizer.optimize(
            inputs: [.init(channelID: "L", channelName: "L", crossoverHz: fc, main: corruptedMain, sub: subPointsMisaligned, subSource: .measuredDirect)],
            currentSubDelayMS: 3.0, currentSubInvertPolarity: false, mainsHumExclusion: .hz60
        )
        require(optWith60Excl.recommended.invertPolarity == true && abs(optWith60Excl.recommended.delayMS - 13.50) <= 0.05,
                "Optimizer with 60 Hz exclusion failed")
        require(optWith60Excl.advisoryNote.contains("60 Hz"), "Optimizer advisory must note 60 Hz exclusion")

        // Build 213: Receipt-based matching for MCP crossover_optimize (without signalDBFS/referenceID)
        // must discover matching live-receipt attempts while strictly rejecting cross-context mixing!
        var receiptGroup = MeasurementWorkbenchGroup(name: "MCP receipt match", profileID: UUID())
        var mAtt = attempt(.main, mainPoints); mAtt.contextSignature = "live-minus18-refC"
        var sAtt = attempt(.sub, subPointsMisaligned); sAtt.contextSignature = "live-minus18-refC"
        receiptGroup.attempts = [mAtt, sAtt]
        let specDefaultCtx = CrossoverPhaseOptimizer.TargetChannelSpec(
            channelID: "main-L", channelName: "L", crossoverHz: fc, expectedContextSignature: "default-minus30-noref"
        )
        let exactOnly = try CrossoverPhaseOptimizer.selectMatchingInputs(
            group: receiptGroup, position: position, targets: [specDefaultCtx],
            livePlaybackReceipt: mAtt.bassPlaybackReceipt ?? "", matchCurrentPlaybackReceipt: false
        )
        require(exactOnly.isEmpty, "Exact-context mode must not fall back to different context")
        let receiptMatched = try CrossoverPhaseOptimizer.selectMatchingInputs(
            group: receiptGroup, position: position, targets: [specDefaultCtx],
            livePlaybackReceipt: mAtt.bassPlaybackReceipt ?? "", matchCurrentPlaybackReceipt: true
        )
        require(receiptMatched.count == 1 && receiptMatched[0].subSource == .measuredDirect,
                "Receipt-fallback mode failed to match live playback receipt")
        // Stale playback receipt must be rejected!
        let staleReceipt = try CrossoverPhaseOptimizer.selectMatchingInputs(
            group: receiptGroup, position: position, targets: [specDefaultCtx],
            livePlaybackReceipt: "changed-fir-bank-receipt", matchCurrentPlaybackReceipt: true
        )
        require(staleReceipt.isEmpty, "Stale playback receipt was mistakenly accepted")
        // Cross-context mixing (sub has different contextSignature) must be strictly rejected!
        receiptGroup.attempts[1].contextSignature = "other-context"
        let mixedCtx = try CrossoverPhaseOptimizer.selectMatchingInputs(
            group: receiptGroup, position: position, targets: [specDefaultCtx],
            livePlaybackReceipt: mAtt.bassPlaybackReceipt ?? "", matchCurrentPlaybackReceipt: true
        )
        require(mixedCtx.isEmpty, "Cross-context main+sub pair was mistakenly mixed")
    } else {
        fatalError("Fixture grid missing ~60 Hz bin")
    }

    // MARK: - Build 215: CalibrationSpectrumReportBuilder (Empty + Dynamic Multi-Crossover Snapshot)
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("amr-spectrum-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let emptyProfile = CalibrationProfile(name: "Empty Profile")
    let emptyWorkspace = CalibrationWorkspace(activeProfileID: emptyProfile.id, profiles: [emptyProfile])
    let emptySnap = CalibrationSpectrumReportBuilder.Snapshot(
        workspace: emptyWorkspace,
        activeProfile: emptyProfile,
        stagedBank: nil,
        bassSettings: BassManagementPlaybackSettings(),
        assetsDirectoryURL: tmpDir,
        microphoneCurve: nil
    )
    let emptyPayload = CalibrationSpectrumReportBuilder.buildPayload(from: emptySnap)
    require(emptyPayload.xover == nil && emptyPayload.lfe == nil && emptyPayload.inband == nil,
            "Empty profile should omit unmeasured tabs")
    require(emptyPayload.bank.ch.isEmpty && emptyPayload.meta.kpis.count == 4,
            "Empty profile meta KPI strip mismatch")
    let emptyJSON = try CalibrationSpectrumReportBuilder.buildJSON(from: emptySnap)
    require(emptyJSON.contains("\"Empty Profile\""), "Empty JSON missing profile name")

    let epL = CalibrationEndpointID(deviceUID: "dev-1", channel: 1, sampleRate: 96_000)
    let epLtf = CalibrationEndpointID(deviceUID: "dev-1", channel: 21, sampleRate: 96_000)
    let epLFE = CalibrationEndpointID(deviceUID: "dev-1", channel: 4, sampleRate: 96_000)
    var chL = CalibrationChannel(endpoint: epL, deviceName: "Test", channelName: "Out 1", role: .frontLeft)
    chL.levelTrimDB = -10.32
    var chLtf = CalibrationChannel(endpoint: epLtf, deviceName: "Test", channelName: "Out 21", role: .topFrontLeft)
    chLtf.levelTrimDB = -1.36
    var chLFE = CalibrationChannel(endpoint: epLFE, deviceName: "Test", channelName: "Out 4", role: .lfe)
    chLFE.delayMilliseconds = 14.14
    chLFE.invertPolarity = true
    let inbandJSON = """
    {"referenceChannelID":"\(chL.id)","lowChannelID":"\(chLFE.id)","probeRMSDBFS":-25,"referenceTrimDB":-10.32,"trialTrimDB":-28.79,"usedInstalledFIR":true,"wetFIR":true,"alignmentBandCenters":[50,63,80],"bands":[{"frequencyHz":50,"referenceMicDBFS":-66.1,"lowMicDBFS":-66.0,"minimumSNRDB":26.3,"repeatSpreadDB":0.1,"referenceMinimumSNRDB":33.1,"lowMinimumSNRDB":26.3},{"frequencyHz":63,"referenceMicDBFS":-64.1,"lowMicDBFS":-64.0,"minimumSNRDB":26.6,"repeatSpreadDB":0.09,"referenceMinimumSNRDB":32.9,"lowMinimumSNRDB":26.6},{"frequencyHz":80,"referenceMicDBFS":-65.4,"lowMicDBFS":-65.3,"minimumSNRDB":25.9,"repeatSpreadDB":0.06,"referenceMinimumSNRDB":30.4,"lowMinimumSNRDB":25.9}]}
    """
    chLFE.lfeInBandAlignment = try JSONDecoder().decode(LFEInBandCalibration.Report.self, from: Data(inbandJSON.utf8))
    let popProfile = CalibrationProfile(name: "5.1.4 Live", channels: [chL, chLtf, chLFE])
    var wbGroup = MeasurementWorkbenchGroup(name: "Live Group", profileID: popProfile.id)
    var lvlL = MeasurementWorkbenchAttempt(purpose: .level, positionID: position, channelID: chL.id, channelName: "Out 1", contextSignature: "lvl")
    lvlL.outcome = .usable; lvlL.levelDBFS = -45.0
    var lvlLtfFirst = MeasurementWorkbenchAttempt(purpose: .level, positionID: position, channelID: chLtf.id, channelName: "Out 21", contextSignature: "lvl")
    lvlLtfFirst.outcome = .usable; lvlLtfFirst.levelDBFS = -59.0
    var lvlLtfRetake = MeasurementWorkbenchAttempt(purpose: .level, positionID: position, channelID: chLtf.id, channelName: "Out 21", contextSignature: "lvl")
    lvlLtfRetake.outcome = .usable; lvlLtfRetake.levelDBFS = -53.4
    var mL = attempt(.main, mainPoints); mL.channelID = chL.id
    var sL = attempt(.sub, subPointsMisaligned); sL.channelID = chL.id
    var uL = attempt(.sum, sumPointsMisaligned); uL.channelID = chL.id
    var mLtf = attempt(.main, mainPoints); mLtf.channelID = chLtf.id
    var uLtf = attempt(.sum, sumPointsMisaligned); uLtf.channelID = chLtf.id
    wbGroup.attempts = [lvlL, lvlLtfFirst, lvlLtfRetake, mL, sL, uL, mLtf, uLtf]
    let popWorkspace = CalibrationWorkspace(
        activeProfileID: popProfile.id, profiles: [popProfile], measurementWorkbenchGroups: [wbGroup]
    )
    var popBass = BassManagementPlaybackSettings()
    popBass.enabled = true
    popBass.mains = [
        BassManagedMain(endpoint: epL, crossoverHz: 80),
        BassManagedMain(endpoint: epLtf, crossoverHz: 120),
    ]
    let popPayload = CalibrationSpectrumReportBuilder.buildPayload(from: .init(
        workspace: popWorkspace, activeProfile: popProfile, stagedBank: nil,
        bassSettings: popBass, assetsDirectoryURL: tmpDir, microphoneCurve: nil
    ))
    require(popPayload.xover?.channels.count == 2, "Expected both 80 Hz L and 120 Hz Ltf in dynamic xover")
    require(popPayload.xover?.channels[0].fc == 80 && popPayload.xover?.channels[1].fc == 120,
            "Dynamic crossover frequencies not preserved")
    require(popPayload.zoom.pink.count == 2 && abs(popPayload.zoom.pink[1].pinkDBFS - (-53.4)) < 0.01,
            "Latest pink-noise retake must win over earlier poisoned reading")
    require(popPayload.inband?.bands.count == 3, "In-band payload missing bands")
    require(popPayload.meta.lang == "zh-Hant", "Default Spectrum Explorer lang must be zh-Hant")

    let popPayloadEn = CalibrationSpectrumReportBuilder.buildPayload(from: .init(
        workspace: popWorkspace, activeProfile: popProfile, stagedBank: nil,
        bassSettings: popBass, assetsDirectoryURL: tmpDir, microphoneCurve: nil,
        language: .enUS
    ))
    func hasCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
    }
    require(popPayloadEn.meta.lang == "en-US", "English Spectrum Explorer lang must be en-US")
    require(popPayloadEn.meta.kpis.count == 4, "Expected 4 KPI cards in English payload")
    for kpi in popPayloadEn.meta.kpis {
        require(!kpi.title.isEmpty && !kpi.titleZh.isEmpty && !kpi.titleEn.isEmpty, "KPI bilingual titles missing")
        require(!kpi.value.isEmpty && !kpi.valueZh.isEmpty && !kpi.valueEn.isEmpty, "KPI bilingual values missing")
        require(kpi.title == kpi.titleEn && kpi.value == kpi.valueEn, "en-US payload did not select English KPI strings")
        require(!hasCJK(kpi.title) && !hasCJK(kpi.value), "CJK leaked in en-US KPI: \(kpi.title) = \(kpi.value)")
    }
    require(!hasCJK(popPayloadEn.meta.subSummary), "CJK leaked in en-US subSummary: \(popPayloadEn.meta.subSummary)")
    require(!hasCJK(popPayloadEn.meta.bankID), "CJK leaked in en-US bankID: \(popPayloadEn.meta.bankID)")
    for ch in popPayloadEn.xover?.channels ?? [] {
        require(!hasCJK(ch.src), "CJK leaked in en-US xover channel src: \(ch.src)")
    }
}

print("BassAcousticOfflineTests: passed (receipts, retake isolation, complex sum and phase gates, variable transport, +420 ppm, long FIR, clipping, active-passband SUB SNR, 500–2000 Hz pink noise transient immunity & ESS trims, crossover phase optimizer, manual 50/60 Hz mains-hum exclusion, dynamic spectrum report builder)")
