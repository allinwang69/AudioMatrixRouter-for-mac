import Accelerate
import Foundation

public enum BassAcousticComponent: String, Codable, CaseIterable, Identifiable, Sendable {
    case main, sub, sum
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .main: return L("主聲道高通", "Main High-Pass")
        case .sub: return L("轉送 SUB", "Redirected SUB")
        case .sum: return L("主聲道＋SUB 合流", "Main + SUB Sum")
        }
    }
    public var dspValue: UInt32 {
        switch self { case .main: return 1; case .sub: return 2; case .sum: return 3 }
    }
}

/// Optional manual-measurement exclusion for single-bin AC mains hum (50 or 60 Hz).
/// Defaults to `.none` so standard and automatic calibration remain strictly unexcluded.
public enum MainsHumFrequencyExclusion: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, hz50, hz60
    public var id: String { rawValue }
    public static let halfWidthHz: Double = 1.5
    public var targetFrequencyHz: Double? {
        switch self {
        case .none: return nil
        case .hz50: return 50
        case .hz60: return 60
        }
    }
    public func excludes(_ frequencyHz: Double) -> Bool {
        guard let target = targetFrequencyHz, frequencyHz.isFinite else { return false }
        return abs(frequencyHz - target) <= Self.halfWidthHz
    }
    public var title: String {
        switch self {
        case .none: return L("不排除（預設）", "Do Not Exclude (Default)")
        case .hz50: return L("排除 50 Hz 市電單頻（±1.5 Hz）", "Exclude 50 Hz Mains Hum (±1.5 Hz)")
        case .hz60: return L("排除 60 Hz 市電單頻（±1.5 Hz）", "Exclude 60 Hz Mains Hum (±1.5 Hz)")
        }
    }
    public var shortNote: String? {
        switch self {
        case .none: return nil
        case .hz50: return L("手動排除 50 Hz ±1.5 Hz 市電頻點", "Manually excluding 50 Hz ±1.5 Hz mains hum")
        case .hz60: return L("手動排除 60 Hz ±1.5 Hz 市電頻點", "Manually excluding 60 Hz ±1.5 Hz mains hum")
        }
    }
}

/// Already crossed over, time/phase corrected and FIR processed. This is
/// NOT an individual-speaker DRC Before and must never enter the FIR solver.
public struct BassAcousticTake: Codable, Equatable, Sendable {
    public var response: [CalibrationFrequencyPoint]
    public var signalToNoiseDB: Double
    public var referenceLatencyMS: Double
    public var residualDriftPPM: Double
    public var rawAssetIDs: [UUID]
    public init(response: [CalibrationFrequencyPoint], signalToNoiseDB: Double,
                referenceLatencyMS: Double, residualDriftPPM: Double, rawAssetIDs: [UUID]) {
        self.response = response; self.signalToNoiseDB = signalToNoiseDB
        self.referenceLatencyMS = referenceLatencyMS; self.residualDriftPPM = residualDriftPPM
        self.rawAssetIDs = rawAssetIDs
    }
}

public struct BassAcousticReport: Equatable, Sendable {
    public var passed: Bool
    public var detail: String
    public var main: [CalibrationFrequencyPoint] = []
    public var sub: [CalibrationFrequencyPoint] = []
    public var predicted: [CalibrationFrequencyPoint] = []
    public var measured: [CalibrationFrequencyPoint] = []
    public var residualRMSDB: Double?
    public var cancellationDB: Double?
    public var residualPhaseRMSDegrees: Double?
}

public enum BassAcousticMeasurement {
    public static let protocolVersion = "bass-sum-v1"

    /// A long quiet window isolates the ESS tail from the reference pilots,
    /// including long DRC FIRs. Do not change legacy Before/After protocols.
    public static func program(sweep: [Float], sampleRate: Double,
                               guardSeconds: Double, levelDBFS: Double) throws -> ESSClockSynchronizedProgram {
        guard guardSeconds.isFinite, (1...6).contains(guardSeconds) else { throw failure(L("Bass 量測靜音隔離視窗無效。", "Invalid quiet guard window for bass measurement.")) }
        let base = try ESSClockSyncPilot.makeProgram(sweep: sweep, sampleRate: sampleRate,
            guardDurationSeconds: 0.5, pilotLevelDBFS: min(-24, levelDBFS))
        let count = Int(ceil(guardSeconds * sampleRate))
        let start = base.pilot.count + count
        let trailing = start + sweep.count + count
        return .init(samples: base.pilot + Array(repeating: 0, count: count) + sweep
            + Array(repeating: 0, count: count) + base.pilot,
            sweepRange: start..<(start+sweep.count), leadingPilotRange: 0..<base.pilot.count,
            trailingPilotRange: trailing..<(trailing+base.pilot.count), pilot: base.pilot, sampleRate: sampleRate)
    }

    /// Returns the component's active frequency passband within the Bass ESS
    /// sweep so stopband silence (e.g. > fc on SUB) does not depress SNR.
    public static func activeBandRange(
        for component: BassAcousticComponent?,
        crossoverHz: Double?,
        sweepRange: ClosedRange<Double>
    ) -> ClosedRange<Double> {
        let low = max(10, sweepRange.lowerBound)
        let high = max(low * 1.05, sweepRange.upperBound)
        guard let component, let fc = crossoverHz, fc.isFinite, (30...200).contains(fc) else {
            return low...high
        }
        switch component {
        case .sub:
            let upper = min(high, max(low * 1.25, fc * sqrt(2.0)))
            return low...upper
        case .main:
            let lower = min(high / 1.25, max(low, fc / sqrt(2.0)))
            return lower...high
        case .sum:
            return low...high
        }
    }

    /// All captures share a fixed acoustic reference. Correct both clock
    /// scale and reference latency before complex summation; never align
    /// each target's own peak (that would erase the crossover cancellation).
    public static func analyze(program: ESSClockSynchronizedProgram, capture: [Float],
        configuration: SweepMeasurementConfiguration, microphoneCalibration: [CalibrationFrequencyPoint],
        rawAssetIDs: [UUID], component: BassAcousticComponent? = nil, crossoverHz: Double? = nil) throws -> BassAcousticTake {
        guard !capture.isEmpty, capture.allSatisfy(\.isFinite),
              capture.allSatisfy({ abs($0) < 0.98 }) else { throw failure(L("錄音 clipping／非有限值；請降低測試音後手動補量。", "Capture clipped or contains non-finite values; lower the test signal and manually retake.")) }
        let pilot = try ESSClockSyncPilot.estimateFixedReference(program: program, capture: capture,
            preRollFrames: configuration.preRollFrames)
        guard pilot.reliable else { throw failure(L("固定主聲道參考不可靠；不採用這次低頻證據。", "Fixed main-channel reference is unreliable; rejecting this low-frequency evidence.")) }
        let corrected = try ESSClockDriftCorrector.correctedCapture(capture,
            anchorFrame: pilot.leadingPilotPositionFrames, partsPerMillion: pilot.estimatedPartsPerMillion, reliable: true)
        let latency = pilot.leadingPilotPositionFrames - Double(configuration.preRollFrames)
        let residual = try ESSClockSyncPilot.estimate(program: program, capture: corrected,
            preRollFrames: configuration.preRollFrames, approximateArrivalMilliseconds: latency*1000/configuration.sampleRate,
            searchMilliseconds: 100)
        guard residual.reliable, abs(residual.estimatedPartsPerMillion) <= 5 else { throw failure(L("時鐘校正殘差超過 ±5 ppm；未驗收合流。", "Clock-drift correction residual exceeds ±5 ppm; summation not accepted.")) }
        let latencyFrames = residual.leadingPilotPositionFrames - Double(configuration.preRollFrames)
        let start = configuration.preRollFrames + program.sweepRange.lowerBound
        // Keep the entire target decay, but remove both pilots. The same
        // absolute window is used for main, SUB and sum, with ample guard.
        let lower = max(0, start + Int(floor(latencyFrames)) - Int(0.15*configuration.sampleRate))
        let upper = min(corrected.count, configuration.preRollFrames + program.trailingPilotRange.lowerBound
            + Int(floor(latencyFrames)) - Int(0.15*configuration.sampleRate))
        guard lower < upper else { throw failure(L("Bass ESS 擷取視窗失效。", "Invalid Bass ESS extraction window.")) }
        var isolated = corrected
        for i in isolated.indices where i < lower || i >= upper { isolated[i] = 0 }
        let result = try SweepMeasurementAnalyzer.analyze(excitation: Array(program.samples[program.sweepRange]),
            capture: isolated, preRollFrames: start, sampleRate: configuration.sampleRate,
            lowFrequencyRole: true, analysisFrequencyRange: configuration.startFrequencyHz...configuration.endFrequencyHz,
            microphoneCalibration: microphoneCalibration, qualityPreRollFrames: configuration.preRollFrames,
            qualitySignalStartFrames: start)
        // Evaluate SNR strictly inside the component's active passband and
        // active log-sweep time span using the unzeroed quiet pre-roll.
        let peakAmplitude = corrected.reduce(0.0) { max($0, abs(Double($1))) }
        let peakDBFS = 20 * log10(max(1.0e-12, peakAmplitude))
        let clippedCount = corrected.reduce(into: 0) { count, sample in
            if abs(sample) >= 0.98 { count += 1 }
        }
        let sweepBand = configuration.startFrequencyHz...configuration.endFrequencyHz
        let activeBand = activeBandRange(for: component, crossoverHz: crossoverHz, sweepRange: sweepBand)
        let activeSNR = try activeBandSNRDB(
            capture: corrected,
            sampleRate: configuration.sampleRate,
            preRollFrames: configuration.preRollFrames,
            sweepStartFrames: start,
            sweepFrameCount: program.sweepRange.count,
            latencyFrames: latencyFrames,
            upperLimitFrame: upper,
            sweepRange: sweepBand,
            activeBand: activeBand
        )
        guard clippedCount == 0, peakDBFS <= -0.1, activeSNR.isFinite, activeSNR >= 20 else {
            throw failure(String(
                format: L(
                    "Bass 錄音品質未通過（%.0f–%.0f Hz 有效頻帶）：SNR %.1f dB（需 ≥20），peak %.1f dBFS。",
                    "Bass capture quality failed (%.0f–%.0f Hz active band): SNR %.1f dB (requires ≥20), peak %.1f dBFS."
                ),
                activeBand.lowerBound, activeBand.upperBound, activeSNR, peakDBFS
            ))
        }
        let referenceMS = latencyFrames*1000/configuration.sampleRate
        let response = result.coherentFrequencyResponse.map { point in
            CalibrationFrequencyPoint(frequencyHz: point.frequencyHz, magnitudeDB: point.magnitudeDB,
                phaseDegrees: SweepMeasurementAnalyzer.wrappedDegrees(point.phaseDegrees + 360*point.frequencyHz*referenceMS/1000))
        }
        return .init(response: response, signalToNoiseDB: activeSNR,
            referenceLatencyMS: referenceMS, residualDriftPPM: residual.estimatedPartsPerMillion, rawAssetIDs: rawAssetIDs)
    }

    public static func report(group: MeasurementWorkbenchGroup, position: MeasurementPositionID,
        channelID: String, context: String, crossoverHz: Double,
        mainsHumExclusion: MainsHumFrequencyExclusion = .none) -> BassAcousticReport {
        var averaged: [BassAcousticComponent: [CalibrationFrequencyPoint]] = [:]
        guard crossoverHz.isFinite, (30...200).contains(crossoverHz) else { return .init(passed: false, detail: L("分頻點無效。", "Invalid crossover frequency.")) }
        for component in BassAcousticComponent.allCases {
            guard let attempt = group.attempts.last(where: { $0.purpose == .bassAfter && $0.positionID == position
                && $0.channelID == channelID && $0.bassComponent == component }),
                attempt.outcome == .usable, attempt.contextSignature == context,
                let takes = attempt.bassTakes, takes.count == 2 else {
                return .init(passed: false, detail: L("\(component.title) 需要同組、同條件的兩次可用錄音；可只補此項目。", "\(component.title) requires two usable captures from the same group under matching conditions; you may retake only this component."))
            }
            if let reason = componentRejection(takes: takes, crossoverHz: crossoverHz, mainsHumExclusion: mainsHumExclusion) {
                return .init(passed: false, detail: L("\(component.title)：\(reason)", "\(component.title): \(reason)"))
            }
            let a = takes[0].response, b = takes[1].response
            averaged[component] = zip(a,b).map { x,y in point(x.frequencyHz, add(complex(x),complex(y), scale: 0.5)) }
        }
        let main = averaged[.main]!, sub = averaged[.sub]!, sum = averaged[.sum]!
        guard main.count == sub.count, main.count == sum.count,
              zip(main,sub).allSatisfy({ $0.frequencyHz == $1.frequencyHz }),
              zip(main,sum).allSatisfy({ $0.frequencyHz == $1.frequencyHz }) else { return .init(passed: false, detail: L("主聲道／SUB／合流網格不符。", "Frequency grids for Main, SUB, and Sum do not match.")) }
        let prediction = zip(main,sub).map { point($0.frequencyHz, add(complex($0),complex($1))) }
        let indices = main.indices.filter {
            let f = main[$0].frequencyHz
            return f >= crossoverHz/sqrt(2) && f <= crossoverHz*sqrt(2) && !mainsHumExclusion.excludes(f)
        }
        guard indices.count >= 6 else { return .init(passed: false, detail: L("交越區有效頻點不足。", "Insufficient valid frequency points in the crossover region.")) }
        let residuals = indices.map { abs(prediction[$0].magnitudeDB-sum[$0].magnitudeDB) }
        let rms = sqrt(residuals.reduce(0) { $0+$1*$1 } / Double(indices.count))
        let phaseRMS = sqrt(indices.reduce(0.0) { value, i in
            value + pow(SweepMeasurementAnalyzer.wrappedDegrees(prediction[i].phaseDegrees-sum[i].phaseDegrees),2)
        } / Double(indices.count))
        let cancellation = indices.map { max(main[$0].magnitudeDB,sub[$0].magnitudeDB)-sum[$0].magnitudeDB }.max() ?? 0
        let linear = rms <= 1.5 && (residuals.max() ?? .infinity) <= 4 && phaseRMS <= 20
        let passed = linear && cancellation <= 6
        let exclusionSuffix = mainsHumExclusion.shortNote.map { L("（\($0)）", " (\($0))") } ?? ""
        return .init(passed: passed, detail: String(
            format: L(
                "%@%@ · 合流預測殘差 %.2f RMS / %.2f max dB（上限 1.5／4）、相位 %.1f°（上限 20°）；交越最大抵消 %.2f dB（上限 6）。不代表全頻 DRC／LFE 格式音壓 PASS。",
                "%@%@ · Predicted sum residual %.2f RMS / %.2f max dB (limit 1.5 / 4), phase %.1f° (limit 20°); max crossover cancellation %.2f dB (limit 6). Does not imply full-range DRC or LFE format SPL PASS."
            ),
            passed ? L("交越合流驗證通過", "Crossover summation verified") : L("交越合流待修正", "Crossover summation needs adjustment"),
            exclusionSuffix, rms, residuals.max() ?? 0, phaseRMS, cancellation),
            main: main, sub: sub, predicted: prediction, measured: sum, residualRMSDB: rms,
            cancellationDB: cancellation, residualPhaseRMSDegrees: phaseRMS)
    }

    public static func componentRejection(takes: [BassAcousticTake], crossoverHz: Double,
                                          mainsHumExclusion: MainsHumFrequencyExclusion = .none) -> String? {
        guard takes.count == 2, crossoverHz.isFinite, (30...200).contains(crossoverHz) else { return L("需兩次有效錄音與有效分頻點。", "Requires two valid captures and a valid crossover frequency.") }
        let a = takes[0].response, b = takes[1].response
        guard a.count >= 6, a.count == b.count,
              zip(a,b).allSatisfy({ $0.frequencyHz == $1.frequencyHz && valid($0) && valid($1) }),
              zip(a,a.dropFirst()).allSatisfy({ $0.frequencyHz < $1.frequencyHz }),
              takes.allSatisfy({ $0.signalToNoiseDB.isFinite && $0.signalToNoiseDB >= 20
                  && $0.referenceLatencyMS.isFinite && $0.residualDriftPPM.isFinite
                  && abs($0.residualDriftPPM) <= 5 && $0.rawAssetIDs.count >= 2
                  && Set($0.rawAssetIDs).count == $0.rawAssetIDs.count }) else { return L("品質／頻率網格／Raw 證據不相容。", "Incompatible quality metrics, frequency grid, or raw asset provenance.") }
        guard Set(takes[0].rawAssetIDs).isDisjoint(with: Set(takes[1].rawAssetIDs)) else {
            return L("兩次錄音引用相同 Raw，不能視為獨立測次；請補量此項。", "Both takes reference the same raw capture and cannot count as independent measurements; retake this component.")
        }
        let lower = crossoverHz/sqrt(2), upper = crossoverHz*sqrt(2)
        let band = Array(zip(a,b)).filter {
            $0.0.frequencyHz >= lower && $0.0.frequencyHz <= upper && !mainsHumExclusion.excludes($0.0.frequencyHz)
        }
        guard band.count >= 6 else { return L("交越區有效頻點不足。", "Insufficient valid frequency points in the crossover region.") }
        var magnitudeEnergy = 0.0, phaseEnergy = 0.0
        for (x,y) in band {
            magnitudeEnergy += pow(x.magnitudeDB-y.magnitudeDB,2)
            phaseEnergy += pow(SweepMeasurementAnalyzer.wrappedDegrees(x.phaseDegrees-y.phaseDegrees),2)
        }
        let spread = sqrt(magnitudeEnergy/Double(band.count)), phaseSpread = sqrt(phaseEnergy/Double(band.count))
        guard spread <= 1, phaseSpread <= 15 else {
            return String(
                format: L("重複性未過：幅頻 %.2f / 1 dB、相位 %.1f / 15°；只需補此項目。", "Repeatability failed: magnitude %.2f / 1 dB, phase %.1f / 15°; retake only this component."),
                spread, phaseSpread
            )
        }
        return nil
    }
    private static func activeBandSNRDB(
        capture: [Float],
        sampleRate: Double,
        preRollFrames: Int,
        sweepStartFrames: Int,
        sweepFrameCount: Int,
        latencyFrames: Double,
        upperLimitFrame: Int,
        sweepRange: ClosedRange<Double>,
        activeBand: ClosedRange<Double>
    ) throws -> Double {
        let noiseEnd = min(capture.count, max(0, preRollFrames))
        guard noiseEnd >= 256 else { throw failure(L("靜音前導長度不足，無法評估背景底噪。", "Quiet pre-roll is too short to estimate the background noise floor.")) }
        let f0 = max(10, sweepRange.lowerBound)
        let f1 = max(f0 * 1.05, sweepRange.upperBound)
        let logSpan = log(f1 / f0)
        let fracStart = max(0.0, min(1.0, log(max(f0, activeBand.lowerBound) / f0) / logSpan))
        let fracEnd = max(fracStart, min(1.0, log(min(f1, activeBand.upperBound) / f0) / logSpan))
        let baseStart = sweepStartFrames + max(0, Int(floor(latencyFrames)))
        let rawActiveStart = baseStart + Int(floor(Double(sweepFrameCount) * fracStart))
        let rawActiveEnd = baseStart + Int(ceil(Double(sweepFrameCount) * fracEnd))
        let safeUpper = min(capture.count, max(noiseEnd, upperLimitFrame))
        let activeStart = min(safeUpper, max(noiseEnd, rawActiveStart))
        let activeEnd = min(safeUpper, max(activeStart, rawActiveEnd))
        guard activeEnd - activeStart >= 256 else {
            throw failure(L("Bass 有效頻帶擷取區段過短。", "Active bass passband capture segment is too short."))
        }
        let noisePower = try hannBandPower(capture[0..<noiseEnd], sampleRate: sampleRate, bandHz: activeBand)
        let activePower = try hannBandPower(capture[activeStart..<activeEnd], sampleRate: sampleRate, bandHz: activeBand)
        let netPower = activePower - noisePower
        guard netPower.isFinite, noisePower.isFinite, netPower > 0 else { return -200 }
        return 10 * log10(netPower / max(1e-20, noisePower))
    }

    private static func hannBandPower(
        _ samples: ArraySlice<Float>,
        sampleRate: Double,
        bandHz: ClosedRange<Double>
    ) throws -> Double {
        let count = samples.count > 1 ? (1 << (Int.bitWidth - (samples.count - 1).leadingZeroBitCount)) : 2
        var real = Array(repeating: Float.zero, count: count)
        let mean = samples.reduce(0, +) / Float(samples.count)
        var sumSquaredWindow = 0.0
        for (index, sample) in samples.enumerated() {
            let window = 0.5 - 0.5 * cos(2 * .pi * Double(index) / Double(max(1, samples.count - 1)))
            real[index] = (sample - mean) * Float(window)
            sumSquaredWindow += window * window
        }
        let forward = try vDSP.DiscreteFourierTransform<Float>(
            previous: nil,
            count: count,
            direction: .forward,
            transformType: .complexComplex,
            ofType: Float.self
        )
        let spectrum = forward.transform(real: real, imaginary: Array(repeating: Float.zero, count: count))
        let resolution = sampleRate / Double(count)
        let powerScale = 2 / (Double(count) * max(1e-20, sumSquaredWindow))
        let firstBin = max(1, Int(ceil(bandHz.lowerBound / resolution)))
        let lastBin = min(count / 2 - 1, Int(floor(bandHz.upperBound / resolution)))
        guard firstBin <= lastBin else { return 0 }
        var total = 0.0
        for bin in firstBin...lastBin {
            let re = Double(spectrum.real[bin]), im = Double(spectrum.imaginary[bin])
            total += (re * re + im * im) * powerScale
        }
        return total
    }

    private static func valid(_ p: CalibrationFrequencyPoint) -> Bool {
        p.frequencyHz.isFinite && p.frequencyHz > 0 && p.magnitudeDB.isFinite && abs(p.magnitudeDB) <= 300 && p.phaseDegrees.isFinite
    }
    private static func complex(_ p: CalibrationFrequencyPoint) -> (Double,Double) {
        let a = pow(10,p.magnitudeDB/20), phase = p.phaseDegrees * .pi/180
        return (a*cos(phase),a*sin(phase))
    }
    private static func add(_ a: (Double,Double), _ b: (Double,Double), scale: Double = 1) -> (Double,Double) {
        ((a.0+b.0)*scale,(a.1+b.1)*scale)
    }
    private static func point(_ f: Double, _ c: (Double,Double)) -> CalibrationFrequencyPoint {
        .init(frequencyHz: f, magnitudeDB: 20*log10(max(1e-15,hypot(c.0,c.1))), phaseDegrees: atan2(c.1,c.0)*180 / .pi)
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "BassAcousticMeasurement", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
