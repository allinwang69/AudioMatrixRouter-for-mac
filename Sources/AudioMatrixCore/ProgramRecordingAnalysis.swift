import Accelerate
import Darwin
import Foundation

public enum ProgramHostClock {
    public static var secondsPerTick: Double {
        var info = mach_timebase_info_data_t(); mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }
}
public struct ProgramClockFit: Codable, Equatable, Sendable {
    public let deviceTimeMarks: Int
    public let missingDeviceTimeMarks: Int
    public let firstHostSeconds: Double?
    public let observedSampleRate: Double?
    public let apparentDriftPPM: Double?
    public let discontinuityCount: Int
    public let maximumIntervalErrorMS: Double?
    public var usableForTimeWindow: Bool {
        deviceTimeMarks >= 2 && missingDeviceTimeMarks == 0 && discontinuityCount == 0
            && firstHostSeconds != nil && observedSampleRate != nil
            && abs(apparentDriftPPM ?? .infinity) < 5_000
    }
    public static func fit(marks: [ProgramRecordingTimeMark], nominalRate: Double,
                           secondsPerTick: Double = ProgramHostClock.secondsPerTick) -> ProgramClockFit {
        let valid = marks.filter { $0.hasDeviceHostTime && $0.hostTime > 0 }
        guard nominalRate.isFinite, nominalRate > 0, secondsPerTick.isFinite, secondsPerTick > 0,
              valid.count >= 2, let first = valid.first else {
            return .init(deviceTimeMarks: valid.count, missingDeviceTimeMarks: marks.count - valid.count,
                firstHostSeconds: nil, observedSampleRate: nil, apparentDriftPPM: nil,
                discontinuityCount: 0, maximumIntervalErrorMS: nil)
        }
        let baseHost = Double(first.hostTime) * secondsPerTick
        func seconds(_ mark: ProgramRecordingTimeMark) -> Double {
            let delta = mark.hostTime >= first.hostTime ? Double(mark.hostTime - first.hostTime)
                : -Double(first.hostTime - mark.hostTime)
            return delta * secondsPerTick
        }
        let xs = valid.map { Double($0.frameIndex) }
        let ys = valid.map(seconds)
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        var xx = 0.0, xy = 0.0, maximumError = 0.0, gaps = 0
        for i in xs.indices {
            xx += (xs[i] - mx) * (xs[i] - mx); xy += (xs[i] - mx) * (ys[i] - my)
            if i > 0 {
                let expected = (xs[i] - xs[i - 1]) / nominalRate
                let error = abs((ys[i] - ys[i - 1]) - expected)
                maximumError = max(maximumError, error)
                if expected <= 0 || error > max(0.0005, abs(expected) * 0.005) { gaps += 1 }
            }
        }
        let slope = xx > 0 ? xy / xx : 0
        let rate = slope > 0 ? 1 / slope : nil
        return .init(deviceTimeMarks: valid.count, missingDeviceTimeMarks: marks.count - valid.count,
            firstHostSeconds: rate != nil ? baseHost + my - slope * mx : nil,
            observedSampleRate: rate, apparentDriftPPM: rate.map { ($0 / nominalRate - 1) * 1_000_000 },
            discontinuityCount: gaps, maximumIntervalErrorMS: maximumError * 1000)
    }
}
public struct ProgramSpectrumBand: Codable, Equatable, Identifiable, Sendable {
    public var id: Double { frequencyHz }
    public let frequencyHz: Double
    public let rmsDBFS: Double?
    public let normalizedDB: Double?
}
public struct ProgramTrackAnalysis: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: String
    public let logicalOutput: Int?
    public let sampleRate: Double
    public let analyzedStartFrame: Int
    public let analyzedFrameCount: Int
    public let totalFrameCount: Int
    public let nonFiniteSamples: Int
    public let clippedSamples: Int
    public let peakDBFS: Double?
    public let rmsDBFS: Double?
    public let fftSize: Int
    public let windowCount: Int
    public let bands: [ProgramSpectrumBand]
}
public struct ProgramRecordingAnalysis: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let clockSecondsPerTick: Double
    public let outputClock: ProgramClockFit
    public let microphoneClock: ProgramClockFit
    public let commonTimeWindowSeconds: Double?
    public let usedCommonTimeWindow: Bool
    public let normalizationBandHz: [Double]
    public let method: String
    public let tracks: [ProgramTrackAnalysis]
    public let warnings: [String]
    public let acousticCalibrationPassed: Bool
}

public enum ProgramRecordingAnalyzer {
    public static let bandCenters: [Double] = [20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160,
        200, 250, 315, 400, 500, 630, 800, 1000, 1250, 1600, 2000, 2500, 3150, 4000,
        5000, 6300, 8000, 10000, 12500, 16000, 20000]

    public static func analyze(_ snapshot: ProgramRecordingSnapshot, microphone: MicrophoneCalibrationCurve?,
                               secondsPerTick: Double = ProgramHostClock.secondsPerTick) throws -> ProgramRecordingAnalysis {
        let plan = snapshot.plan
        guard snapshot.outputSamples.count == plan.outputs.count,
              snapshot.outputSamples.allSatisfy({ $0.count == snapshot.diagnostics.outputFrames }),
              snapshot.microphoneSamples.count == snapshot.diagnostics.microphoneFrames else {
            throw ProgramRecordingError(L("錄音聲道數或 frame 數不一致。", "Recorded channel count or frame count mismatch."))
        }
        let outClock = ProgramClockFit.fit(marks: snapshot.outputTimeMarks,
            nominalRate: plan.outputSampleRate, secondsPerTick: secondsPerTick)
        let micClock = ProgramClockFit.fit(marks: snapshot.microphoneTimeMarks,
            nominalRate: plan.microphoneSampleRate, secondsPerTick: secondsPerTick)
        var outputRange = 0..<snapshot.diagnostics.outputFrames
        var micRange = 0..<snapshot.diagnostics.microphoneFrames
        var commonSeconds: Double?
        var warnings: [String] = []
        if snapshot.diagnostics.timeMarkOverflows == 0, outClock.usableForTimeWindow, micClock.usableForTimeWindow,
           let os = outClock.firstHostSeconds, let ms = micClock.firstHostSeconds,
           let or = outClock.observedSampleRate, let mr = micClock.observedSampleRate {
            let start = max(os, ms), end = min(os + Double(outputRange.count) / or, ms + Double(micRange.count) / mr)
            if end > start {
                let a = min(outputRange.upperBound, max(0, Int(ceil((start - os) * or))))
                let b = min(outputRange.upperBound, max(0, Int(floor((end - os) * or))))
                let c = min(micRange.upperBound, max(0, Int(ceil((start - ms) * mr))))
                let d = min(micRange.upperBound, max(0, Int(floor((end - ms) * mr))))
                if b > a && d > c {
                    outputRange = a..<b; micRange = c..<d; commonSeconds = end - start
                } else {
                    warnings.append(L("共同時間範圍不足一個完整 sample，使用各自錄音範圍。", "Common time window is shorter than one full sample; using each track's full recording range."))
                }
            } else {
                warnings.append(L("兩路裝置時戳沒有共同時間範圍，頻譜使用各自錄音範圍。", "Device timestamps have no overlapping time window; spectra use each track's own recording range."))
            }
        } else {
            warnings.append(L("裝置時戳不足、不連續或時鐘估計異常；頻譜使用各自範圍，不能據此判定時間／相位對齊。", "Device timestamps are insufficient, discontinuous, or yield an anomalous clock fit; spectra use individual ranges and cannot determine time/phase alignment."))
        }
        var tracks: [ProgramTrackAnalysis] = []
        for (index, samples) in snapshot.outputSamples.enumerated() {
            tracks.append(try analyzeTrack(samples, range: outputRange, sampleRate: plan.outputSampleRate,
                id: "output-\(plan.outputs[index] + 1)", kind: "amr-output", output: plan.outputs[index], microphone: nil))
        }
        tracks.append(try analyzeTrack(snapshot.microphoneSamples, range: micRange, sampleRate: plan.microphoneSampleRate,
            id: "microphone-raw", kind: "microphone-raw", output: nil, microphone: nil))
        if let microphone {
            tracks.append(try analyzeTrack(snapshot.microphoneSamples, range: micRange, sampleRate: plan.microphoneSampleRate,
                id: "microphone-corrected", kind: "microphone-frequency-corrected", output: nil, microphone: microphone))
        } else {
            warnings.append(L("沒有麥克風校正檔，本次只提供原始麥克風頻譜。", "No microphone calibration file loaded; only the raw microphone spectrum is provided."))
        }
        let d = snapshot.diagnostics
        if d.missingBuffers > 0 || d.renderErrors > 0 || d.oversizeCallbacks > 0 || d.timeMarkOverflows > 0 {
            warnings.append(L("錄音有缺少 buffer、輸入錯誤、過大 callback 或時間戳遺漏，請查看 manifest 的診斷計數。", "Recording had missing buffers, input errors, oversize callbacks, or dropped timestamps; inspect the diagnostic counts in manifest.json."))
        }
        if tracks.contains(where: { $0.nonFiniteSamples > 0 || $0.clippedSamples > 0 }) {
            warnings.append(L("錄音含超界或非有限樣本；原始 WAV 保留，頻譜以非有限值為零計算，不能視為校準驗收。", "Recording contains clipped or non-finite samples; raw WAV files are preserved, non-finite values are zeroed for spectrum calculation, and this cannot be treated as calibration verification."))
        }
        if tracks.contains(where: { $0.rmsDBFS == nil || $0.windowCount == 0 }) {
            warnings.append(L("至少一軌靜音、太短或沒有可分析頻譜；空白頻帶不是 0 dB，也不能證明播放正常。", "At least one track is silent, too short, or has no analyzable spectrum; empty bands are not 0 dB and do not verify normal playback."))
        }
        if d.outputFrames < d.outputCapacity || d.microphoneFrames < d.microphoneCapacity {
            warnings.append(L("本次提早停止或有短軌，已保留實際錄到的長度；兩個 WAV 不一定等長。", "Recording stopped early or contains a shorter track; actual captured lengths are preserved and the two WAV files may differ in duration."))
        }
        warnings.append(L("數位輸出與麥克風 dBFS 使用不同增益鏈。形狀對照各自以 50–1000 Hz 能量正規化，不是絕對 SPL 或房間傳遞函數。", "Digital output and microphone dBFS use different gain chains. Shape comparisons are independently normalized to 50–1000 Hz energy and do not represent absolute SPL or a room transfer function."))
        warnings.append(L("多聲道同時播放的麥克風包含全部喇叭與房間；不能把它當成所選單一輸出的獨立頻響。聲傳播延遲沒有移除。", "When multiple channels play simultaneously, the microphone captures all speakers and the room combined; do not treat it as the isolated response of a single selected output. Acoustic propagation delay is not removed."))
        return .init(schemaVersion: 1, clockSecondsPerTick: secondsPerTick, outputClock: outClock,
            microphoneClock: micClock, commonTimeWindowSeconds: commonSeconds,
            usedCommonTimeWindow: commonSeconds != nil, normalizationBandHz: [50, 1000],
            method: "Welch PSD; Hann window; ~0.5 s FFT; up to 72 evenly spaced 50%-overlap candidate windows; third-octave integrated RMS; no acoustic PASS",
            tracks: tracks, warnings: warnings, acousticCalibrationPassed: false)
    }

    public static func analyzeTrack(_ samples: [Float], range: Range<Int>, sampleRate: Double,
        id: String, kind: String, output: Int?, microphone: MicrophoneCalibrationCurve?) throws -> ProgramTrackAnalysis {
        guard sampleRate.isFinite, (8000...384000).contains(sampleRate), range.lowerBound >= 0,
              range.upperBound <= samples.count else {
            throw ProgramRecordingError(L("頻譜取樣率或分析範圍無效。", "Invalid spectrum sample rate or analysis range."))
        }
        var peak = 0.0, energy = 0.0, invalid = 0, clipped = 0
        for value in samples {
            guard value.isFinite else { invalid += 1; continue }
            let x = Double(value); peak = max(peak, abs(x)); energy += x * x
            if abs(x) >= 0.999 { clipped += 1 }
        }
        var size = 1024
        while size < Int(sampleRate * 0.5) && size < 262144 { size *= 2 }
        while size > range.count && size > 1024 { size /= 2 }
        var powers = Array(repeating: 0.0, count: bandCenters.count)
        var windows = 0
        if range.count >= size, energy > 1e-24 {
            let fft = try vDSP.DiscreteFourierTransform<Float>(previous: nil, count: size,
                direction: .forward, transformType: .complexComplex, ofType: Float.self)
            let window = (0..<size).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(size - 1))) }
            let sumWindowSquared = window.reduce(0.0) { $0 + Double($1) * Double($1) }
            let resolution = sampleRate / Double(size)
            let correction = (0...size / 2).map { bin in
                microphone.map { pow(10, -$0.correctionDB(at: max(1, Double(bin) * resolution)) / 10) } ?? 1
            }
            let ranges = bandCenters.indices.map { index -> Range<Int> in
                let low = 1000 * pow(10, (Double(index - 17) - 0.5) / 10)
                let high = 1000 * pow(10, (Double(index - 17) + 0.5) / 10)
                let first = min(size / 2 + 1, max(1, Int(ceil(low / resolution))))
                return first..<max(first, min(size / 2 + 1, Int(ceil(high / resolution))))
            }
            let available = 1 + (range.count - size) / (size / 2)
            windows = min(72, available)
            for w in 0..<windows {
                let position = windows == 1 ? range.lowerBound : range.lowerBound
                    + Int((Double(w) * Double(available - 1) / Double(windows - 1)).rounded()) * (size / 2)
                var real = Array(repeating: Float.zero, count: size)
                var mean = 0.0
                for i in 0..<size { let x = samples[position + i]; mean += x.isFinite ? Double(x) : 0 }
                mean /= Double(size)
                for i in 0..<size {
                    let x = samples[position + i]
                    real[i] = Float((x.isFinite ? Double(x) : 0) - mean) * window[i]
                }
                let spectrum = fft.transform(real: real, imaginary: Array(repeating: 0, count: size))
                let scale = 2 / (Double(size) * sumWindowSquared * Double(windows))
                for band in powers.indices {
                    for bin in ranges[band] {
                        let a = Double(spectrum.real[bin]), b = Double(spectrum.imaginary[bin])
                        powers[band] += (a * a + b * b) * correction[bin] * scale * (bin == size / 2 ? 0.5 : 1)
                    }
                }
            }
        }
        let referencePower = zip(bandCenters, powers).filter { (50...1000).contains($0.0) }.reduce(0.0) { $0 + $1.1 }
        let bands = zip(bandCenters, powers).map { hz, power in
            ProgramSpectrumBand(frequencyHz: hz, rmsDBFS: power > 1e-20 ? 10 * log10(power) : nil,
                normalizedDB: power > 1e-20 && referencePower > 1e-20 ? 10 * log10(power / referencePower) : nil)
        }
        return .init(id: id, kind: kind, logicalOutput: output, sampleRate: sampleRate,
            analyzedStartFrame: range.lowerBound, analyzedFrameCount: range.count, totalFrameCount: samples.count,
            nonFiniteSamples: invalid, clippedSamples: clipped, peakDBFS: peak > 0 ? 20 * log10(peak) : nil,
            rmsDBFS: energy > 0 && samples.count > invalid ? 10 * log10(energy / Double(samples.count - invalid)) : nil,
            fftSize: size, windowCount: windows, bands: bands)
    }
}
