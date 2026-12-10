import Accelerate
import Foundation

/// Band-limited pink-noise level calibration (Dolby/ITU 500–2,000 Hz for
/// full-range speakers; 40–80 Hz for dedicated low-frequency outputs) plus
/// offline broadband 500–2,000 Hz trim estimation from saved raw ESS captures.
public enum BandLimitedLevelCalibration {
    public static let fullRangeBandHz: ClosedRange<Double> = 500 ... 2_000
    public static let lowFrequencyBandHz: ClosedRange<Double> = 40 ... 80
    public static let preRollSeconds: Double = 1.0
    public static let signalSeconds: Double = 3.0
    public static let settleSeconds: Double = 0.4
    public static let fadeSeconds: Double = 0.1
    public static let tailSeconds: Double = 0.25
    public static let nominalSignalRange: ClosedRange<Double> = -60 ... -20
    public static let effectiveSignalRange: ClosedRange<Double> = -120 ... -20
    public static let minimumSNRDB: Double = 6.0
    public static let maximumPeakAmplitude: Double = 0.90

    public struct AnalysisResult: Codable, Equatable, Sendable {
        public let levelDBFS: Double
        public let noiseFloorDBFS: Double
        public let signalToNoiseDB: Double
        public let capturePeakDBFS: Double
        public let bandLowerHz: Double
        public let bandUpperHz: Double

        public init(
            levelDBFS: Double,
            noiseFloorDBFS: Double,
            signalToNoiseDB: Double,
            capturePeakDBFS: Double,
            bandLowerHz: Double,
            bandUpperHz: Double
        ) {
            self.levelDBFS = levelDBFS
            self.noiseFloorDBFS = noiseFloorDBFS
            self.signalToNoiseDB = signalToNoiseDB
            self.capturePeakDBFS = capturePeakDBFS
            self.bandLowerHz = bandLowerHz
            self.bandUpperHz = bandUpperHz
        }
    }

    public struct BroadbandESSInput: Sendable {
        public let channelID: String
        public let channelName: String
        public let role: CalibrationChannelRole
        public let sessionID: String
        public let currentTrimDB: Double
        public let sampleRate: Double
        public let excitation: [Float]
        public let capture: [Float]
        public let preRollFrames: Int
        public let sweepStartFrame: Int
        public let sweepFrameCount: Int
        public let tailFrames: Int
        public let captureEndLimitFrame: Int?
        public let firCoefficients: [Float]?
        public let firFilterID: String?

        public init(
            channelID: String,
            channelName: String,
            role: CalibrationChannelRole,
            sessionID: String,
            currentTrimDB: Double,
            sampleRate: Double,
            excitation: [Float],
            capture: [Float],
            preRollFrames: Int = 0,
            sweepStartFrame: Int,
            sweepFrameCount: Int,
            tailFrames: Int,
            captureEndLimitFrame: Int? = nil,
            firCoefficients: [Float]? = nil,
            firFilterID: String? = nil
        ) {
            self.channelID = channelID
            self.channelName = channelName
            self.role = role
            self.sessionID = sessionID
            self.currentTrimDB = currentTrimDB
            self.sampleRate = sampleRate
            self.excitation = excitation
            self.capture = capture
            self.preRollFrames = preRollFrames
            self.sweepStartFrame = sweepStartFrame
            self.sweepFrameCount = sweepFrameCount
            self.tailFrames = tailFrames
            self.captureEndLimitFrame = captureEndLimitFrame
            self.firCoefficients = firCoefficients
            self.firFilterID = firFilterID
        }
    }

    public struct BroadbandESSChannelEstimate: Codable, Equatable, Sendable {
        public let channelID: String
        public let channelName: String
        public let role: String
        public let sessionID: String
        public let firFilterID: String?
        public let currentTrimDB: Double
        public let preFIRBandDB: Double
        public let postFIRBandDB: Double
        public let firMidbandGainDB: Double
        public let recommendedTrimDB: Double
        public let deltaFromCurrentDB: Double

        public init(
            channelID: String,
            channelName: String,
            role: String,
            sessionID: String,
            firFilterID: String?,
            currentTrimDB: Double,
            preFIRBandDB: Double,
            postFIRBandDB: Double,
            firMidbandGainDB: Double,
            recommendedTrimDB: Double,
            deltaFromCurrentDB: Double
        ) {
            self.channelID = channelID
            self.channelName = channelName
            self.role = role
            self.sessionID = sessionID
            self.firFilterID = firFilterID
            self.currentTrimDB = currentTrimDB
            self.preFIRBandDB = preFIRBandDB
            self.postFIRBandDB = postFIRBandDB
            self.firMidbandGainDB = firMidbandGainDB
            self.recommendedTrimDB = recommendedTrimDB
            self.deltaFromCurrentDB = deltaFromCurrentDB
        }
    }

    public struct BroadbandESSReport: Codable, Equatable, Sendable {
        public let bandLowerHz: Double
        public let bandUpperHz: Double
        public let includedActiveFIR: Bool
        public let referenceChannelID: String
        public let channels: [BroadbandESSChannelEstimate]
        public let note: String

        public init(
            bandLowerHz: Double,
            bandUpperHz: Double,
            includedActiveFIR: Bool,
            referenceChannelID: String,
            channels: [BroadbandESSChannelEstimate],
            note: String
        ) {
            self.bandLowerHz = bandLowerHz
            self.bandUpperHz = bandUpperHz
            self.includedActiveFIR = includedActiveFIR
            self.referenceChannelID = referenceChannelID
            self.channels = channels
            self.note = note
        }
    }

    public struct Failure: LocalizedError {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    public static func bandHz(for role: CalibrationChannelRole) -> ClosedRange<Double> {
        role.isLowFrequency ? lowFrequencyBandHz : fullRangeBandHz
    }

    public static func bandLabel(for role: CalibrationChannelRole) -> String {
        role.isLowFrequency
            ? L("40–80 Hz 粉紅噪音", "40–80 Hz Pink Noise")
            : L("500–2000 Hz 粉紅噪音", "500–2000 Hz Pink Noise")
    }

    public static func requiredFrameCount(sampleRate: Double) -> Int {
        Int((preRollSeconds * sampleRate).rounded())
            + Int((signalSeconds * sampleRate).rounded())
            + Int((tailSeconds * sampleRate).rounded())
    }

    /// Generates deterministic band-limited pink noise (1/f power spectral
    /// density) over `bandHz` with cosine fade edges, normalized to `rmsDBFS`.
    public static func pinkNoise(
        sampleRate: Double,
        bandHz: ClosedRange<Double>,
        rmsDBFS: Double
    ) throws -> [Float] {
        guard (8_000...384_000).contains(sampleRate),
              effectiveSignalRange.contains(rmsDBFS),
              bandHz.lowerBound.isFinite, bandHz.upperBound.isFinite,
              bandHz.lowerBound >= 10, bandHz.upperBound <= sampleRate * 0.45,
              bandHz.lowerBound < bandHz.upperBound else {
            throw Failure(L("頻帶粉紅噪音的取樣率、頻帶或電平超出範圍。", "Sample rate, frequency band, or level for band-limited pink noise is out of range."))
        }
        let frames = Int((signalSeconds * sampleRate).rounded())
        let count = fftLength(frames)
        var real = Array(repeating: Float.zero, count: count)
        var imag = real
        let resolution = sampleRate / Double(count)
        let firstBin = max(1, Int(ceil(bandHz.lowerBound / resolution)))
        let lastBin = min(count / 2 - 1, Int(floor(bandHz.upperBound / resolution)))
        guard firstBin <= lastBin else {
            throw Failure(L("指定頻帶內沒有可用的 FFT bin。", "No usable FFT bins fall within the specified frequency band."))
        }

        // Deterministic LCG phase ensures repeatable crest factor across runs.
        var seed: UInt32 = 0x51A7_2026
        for bin in firstBin...lastBin {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            let phase = Double(seed) * (2 * .pi / 4_294_967_296)
            let frequency = resolution * Double(bin)
            let magnitude = 1 / sqrt(max(1, frequency))
            real[bin] = Float(magnitude * cos(phase))
            imag[bin] = Float(magnitude * sin(phase))
            real[count - bin] = real[bin]
            imag[count - bin] = -imag[bin]
        }

        let inverse = try vDSP.DiscreteFourierTransform<Float>(
            previous: nil,
            count: count,
            direction: .inverse,
            transformType: .complexComplex,
            ofType: Float.self
        )
        var samples = Array(inverse.transform(real: real, imaginary: imag).real.prefix(frames))
        let fadeFrames = max(1, min(frames / 4, Int((fadeSeconds * sampleRate).rounded())))
        for index in 0..<fadeFrames {
            let envelope = Float(0.5 - 0.5 * cos(.pi * Double(index) / Double(fadeFrames)))
            samples[index] *= envelope
            samples[frames - 1 - index] *= envelope
        }

        // Normalize RMS over the steady-state interior so fade edges do not bias drive level.
        let interiorStart = fadeFrames
        let interiorEnd = max(interiorStart + 1, frames - fadeFrames)
        let interiorCount = interiorEnd - interiorStart
        var sumSquares = 0.0
        for index in interiorStart..<interiorEnd {
            let value = Double(samples[index])
            sumSquares += value * value
        }
        let currentRMS = sqrt(sumSquares / Double(interiorCount))
        guard currentRMS.isFinite, currentRMS > 1e-12 else {
            throw Failure(L("粉紅噪音產生失敗。", "Failed to generate pink noise."))
        }
        let scale = Float(pow(10, rmsDBFS / 20) / currentRMS)
        for index in samples.indices { samples[index] *= scale }
        guard samples.allSatisfy({ $0.isFinite && abs($0) <= 0.65 }) else {
            throw Failure(L("粉紅噪音數位峰值過高，請降低測試音。", "Pink noise digital peak is too high; lower the test signal level."))
        }
        return samples
    }

    /// Evaluates noise-subtracted, microphone-curve-compensated RMS level strictly
    /// within `bandHz` using the quiet pre-roll window and steady-state playback window.
    public static func analyze(
        capture: [Float],
        sampleRate: Double,
        bandHz: ClosedRange<Double>,
        microphone: MicrophoneCalibrationCurve
    ) throws -> AnalysisResult {
        guard (8_000...384_000).contains(sampleRate),
              bandHz.lowerBound.isFinite, bandHz.upperBound.isFinite,
              bandHz.lowerBound >= 10, bandHz.upperBound <= sampleRate * 0.45,
              bandHz.lowerBound < bandHz.upperBound else {
            throw Failure(L("無效的取樣率或量測頻帶。", "Invalid sample rate or measurement frequency band."))
        }
        let preRollFrames = Int((preRollSeconds * sampleRate).rounded())
        let signalFrames = Int((signalSeconds * sampleRate).rounded())
        let settleFrames = Int((settleSeconds * sampleRate).rounded())
        let fadeFrames = Int((fadeSeconds * sampleRate).rounded())
        let required = preRollFrames + signalFrames
        guard capture.count >= required, capture.allSatisfy(\.isFinite) else {
            throw Failure(L("錄音長度不足或含非有限樣本。", "Capture is too short or contains non-finite samples."))
        }
        let peak = capture.reduce(0.0) { max($0, abs(Double($1))) }
        guard peak < maximumPeakAmplitude else {
            throw Failure(L("UMIK-1 input 太接近 clipping；請降低測試音或硬體增益。", "UMIK-1 input is too close to clipping; lower the test signal or hardware gain."))
        }

        // Skip the initial 50 ms after graph startup to avoid transient switch energy.
        let noiseSkip = min(preRollFrames / 4, Int((0.05 * sampleRate).rounded()))
        let noiseSlice = capture[noiseSkip..<preRollFrames]
        let signalStart = preRollFrames + settleFrames
        let signalEnd = preRollFrames + signalFrames - fadeFrames
        guard noiseSlice.count >= 256, signalEnd - signalStart >= 256 else {
            throw Failure(L("量測分析視窗過短。", "Measurement analysis window is too short."))
        }

        let noiseWindowSeconds = bandHz.lowerBound < 100 ? 0.20 : 0.125
        let signalWindowSeconds = bandHz.lowerBound < 100 ? 0.40 : 0.25
        let noisePower = try robustBandPower(
            noiseSlice,
            sampleRate: sampleRate,
            bandHz: bandHz,
            microphone: microphone,
            windowSeconds: noiseWindowSeconds
        )
        let soundedPower = try robustBandPower(
            capture[signalStart..<signalEnd],
            sampleRate: sampleRate,
            bandHz: bandHz,
            microphone: microphone,
            windowSeconds: signalWindowSeconds
        )
        guard noisePower.isFinite, soundedPower.isFinite, noisePower >= 0, soundedPower >= 0 else {
            throw Failure(L("頻帶能量無效，請檢查麥克風校正檔。", "Invalid band energy; check the microphone calibration file."))
        }

        let netPower = soundedPower - noisePower
        let safeNoise = max(1e-20, noisePower)
        guard netPower > 0 else {
            throw Failure(L("測試音未能高於背景噪音；請檢查 UMIK-1、輸出 routing 或提高測試音。", "Test signal did not rise above the background noise floor; check UMIK-1, output routing, or increase the test signal."))
        }
        let snrDB = 10 * log10(netPower / safeNoise)
        guard snrDB >= minimumSNRDB else {
            throw Failure(String(
                format: L(
                    "頻帶訊噪比不足（%.1f dB，需 ≥ %.0f dB）；請檢查 UMIK-1、輸出 routing 或提高測試音。",
                    "Insufficient band SNR (%.1f dB, requires ≥ %.0f dB); check UMIK-1, output routing, or increase the test signal."
                ),
                snrDB, minimumSNRDB
            ))
        }

        return AnalysisResult(
            levelDBFS: 10 * log10(max(1e-20, netPower)),
            noiseFloorDBFS: 10 * log10(safeNoise),
            signalToNoiseDB: snrDB,
            capturePeakDBFS: 20 * log10(max(1e-12, peak)),
            bandLowerHz: bandHz.lowerBound,
            bandUpperHz: bandHz.upperBound
        )
    }

    /// Computes offline pink-weighted (1/f) broadband 500–2,000 Hz relative trims
    /// across full-range channels from their saved raw ESS captures and optional active FIRs.
    public static func estimateBroadbandMatchTrims(
        inputs: [BroadbandESSInput],
        bandHz: ClosedRange<Double> = fullRangeBandHz,
        includeActiveFIR: Bool = true,
        microphone: MicrophoneCalibrationCurve? = nil
    ) throws -> BroadbandESSReport {
        guard !inputs.isEmpty else {
            throw Failure(L("缺少可用的全頻 Raw ESS 量測紀錄。", "No usable full-range raw ESS measurement records available."))
        }
        guard bandHz.lowerBound.isFinite, bandHz.upperBound.isFinite,
              bandHz.lowerBound >= 20, bandHz.lowerBound < bandHz.upperBound else {
            throw Failure(L("寬頻估算頻帶無效。", "Invalid frequency band for broadband estimation."))
        }

        struct Computed {
            let input: BroadbandESSInput
            let preDB: Double
            let postDB: Double
            let firMidDB: Double
        }

        var computed: [Computed] = []
        for input in inputs {
            guard !input.role.isLowFrequency else { continue }
            guard (8_000...384_000).contains(input.sampleRate),
                  input.preRollFrames >= 0,
                  input.sweepStartFrame >= 0,
                  input.sweepFrameCount > 256,
                  input.sweepStartFrame + input.sweepFrameCount <= input.excitation.count,
                  input.preRollFrames + input.sweepStartFrame + input.sweepFrameCount <= input.capture.count else {
                throw Failure(L("\(input.channelName) 的 Raw ESS 區段無效。", "Invalid raw ESS segment for \(input.channelName)."))
            }
            let excStart = input.sweepStartFrame
            let excEnd = excStart + input.sweepFrameCount
            let capStart = input.preRollFrames + input.sweepStartFrame
            let defaultCapEnd = capStart + input.sweepFrameCount + max(0, input.tailFrames)
            let capEnd = min(input.capture.count, input.captureEndLimitFrame.map { min($0, defaultCapEnd) } ?? defaultCapEnd)
            guard capEnd - capStart >= input.sweepFrameCount else {
                throw Failure(L("\(input.channelName) 的 Raw ESS 錄音區段不足。", "Insufficient raw ESS capture length for \(input.channelName)."))
            }
            let excSlice = Array(input.excitation[excStart..<excEnd])
            let capSlice = Array(input.capture[capStart..<capEnd])
            let firCoeffs = includeActiveFIR ? input.firCoefficients : nil
            let required = max(excSlice.count, capSlice.count, firCoeffs?.count ?? 0)
            let nfft = fftLength(required)
            guard nfft <= 4_194_304 else {
                throw Failure(L("\(input.channelName) 的 FFT 長度超出上限。", "FFT length for \(input.channelName) exceeds the maximum limit."))
            }

            let forward = try vDSP.DiscreteFourierTransform<Float>(
                previous: nil,
                count: nfft,
                direction: .forward,
                transformType: .complexComplex,
                ofType: Float.self
            )
            let zeros = Array(repeating: Float.zero, count: nfft)

            var excBuf = zeros
            excBuf.replaceSubrange(0..<excSlice.count, with: excSlice)
            var capBuf = zeros
            capBuf.replaceSubrange(0..<capSlice.count, with: capSlice)
            let capMean = capSlice.reduce(0, +) / Float(capSlice.count)
            for idx in 0..<capSlice.count { capBuf[idx] -= capMean }

            let excSpec = forward.transform(real: excBuf, imaginary: zeros)
            let capSpec = forward.transform(real: capBuf, imaginary: zeros)

            var firSpec: (real: [Float], imaginary: [Float])?
            if let coeffs = firCoeffs, !coeffs.isEmpty {
                var firBuf = zeros
                let count = min(nfft, coeffs.count)
                firBuf.replaceSubrange(0..<count, with: coeffs.prefix(count))
                firSpec = forward.transform(real: firBuf, imaginary: zeros)
            }

            let resolution = input.sampleRate / Double(nfft)
            let firstBin = max(1, Int(ceil(bandHz.lowerBound / resolution)))
            let lastBin = min(nfft / 2 - 1, Int(floor(bandHz.upperBound / resolution)))
            guard firstBin <= lastBin else {
                throw Failure(L("\(input.channelName) 的目標頻帶內無可用頻率 bin。", "No usable frequency bins within the target band for \(input.channelName)."))
            }

            var weightSum = 0.0
            var preEnergy = 0.0
            var postEnergy = 0.0
            var firEnergy = 0.0
            for bin in firstBin...lastBin {
                let freq = Double(bin) * resolution
                let w = 1.0 / freq
                let er = Double(excSpec.real[bin]), ei = Double(excSpec.imaginary[bin])
                let cr = Double(capSpec.real[bin]), ci = Double(capSpec.imaginary[bin])
                let eMagSq = er * er + ei * ei
                guard eMagSq > 1e-24 else { continue }
                let micLinear = microphone.map { pow(10, -$0.correctionDB(at: freq) / 10) } ?? 1.0
                let hRoomSq = ((cr * cr + ci * ci) / eMagSq) * micLinear
                let hFirSq: Double
                if let fs = firSpec {
                    let fr = Double(fs.real[bin]), fi = Double(fs.imaginary[bin])
                    hFirSq = fr * fr + fi * fi
                } else {
                    hFirSq = 1.0
                }
                weightSum += w
                preEnergy += hRoomSq * w
                postEnergy += hRoomSq * hFirSq * w
                firEnergy += hFirSq * w
            }
            guard weightSum > 0, preEnergy > 0, postEnergy > 0 else {
                throw Failure(L("\(input.channelName) 的寬頻傳遞能量無效。", "Invalid broadband transfer energy for \(input.channelName)."))
            }
            let preDB = 10 * log10(preEnergy / weightSum)
            let postDB = 10 * log10(postEnergy / weightSum)
            let firMidDB = 10 * log10(max(1e-20, firEnergy / weightSum))
            computed.append(Computed(input: input, preDB: preDB, postDB: postDB, firMidDB: firMidDB))
        }

        guard !computed.isEmpty else {
            throw Failure(L("沒有可供估算的全頻聲道。", "No full-range channels available for estimation."))
        }

        let activeLevels = computed.map { includeActiveFIR ? $0.postDB : $0.preDB }
        guard let minIndex = activeLevels.indices.min(by: { activeLevels[$0] < activeLevels[$1] }) else {
            throw Failure(L("無法決定最安靜基準聲道。", "Unable to determine the quietest reference channel."))
        }
        let quietestDB = activeLevels[minIndex]
        let referenceID = computed[minIndex].input.channelID

        let estimates = computed.map { item -> BroadbandESSChannelEstimate in
            let basis = includeActiveFIR ? item.postDB : item.preDB
            let recommended = max(OutputLevelTrimPolicy.minimumDecibels, min(0, quietestDB - basis))
            return BroadbandESSChannelEstimate(
                channelID: item.input.channelID,
                channelName: item.input.channelName,
                role: item.input.role.rawValue,
                sessionID: item.input.sessionID,
                firFilterID: includeActiveFIR ? item.input.firFilterID : nil,
                currentTrimDB: item.input.currentTrimDB,
                preFIRBandDB: item.preDB,
                postFIRBandDB: item.postDB,
                firMidbandGainDB: item.firMidDB,
                recommendedTrimDB: recommended,
                deltaFromCurrentDB: recommended - item.input.currentTrimDB
            )
        }

        let basisLabel = includeActiveFIR
            ? L("含當前 staged FIR 頻響（post-FIR）", "including currently staged FIR response (post-FIR)")
            : L("未含 FIR（pre-FIR 原始聲學）", "excluding FIR (raw pre-FIR acoustic response)")
        return BroadbandESSReport(
            bandLowerHz: bandHz.lowerBound,
            bandUpperHz: bandHz.upperBound,
            includedActiveFIR: includeActiveFIR,
            referenceChannelID: referenceID,
            channels: estimates,
            note: L(
                "離線 ESS \(Int(bandHz.lowerBound))–\(Int(bandHz.upperBound)) Hz 粉紅加權估算（\(basisLabel)），未自動套用至輸出校正；仍須確認實際麥克風位置與硬體增益未變動。",
                "Offline pink-weighted ESS estimate over \(Int(bandHz.lowerBound))–\(Int(bandHz.upperBound)) Hz (\(basisLabel)). Not automatically applied to output correction; verify that the physical microphone position and hardware gain have not changed."
            )
        )
    }

    /// Computes median band power across overlapping Hann sub-windows so brief
    /// ambient transients (clicks, footsteps, door noises) in the pre-roll or
    /// playback window cannot bias the noise-floor subtraction or level reading.
    private static func robustBandPower(
        _ samples: ArraySlice<Float>,
        sampleRate: Double,
        bandHz: ClosedRange<Double>,
        microphone: MicrophoneCalibrationCurve,
        windowSeconds: Double
    ) throws -> Double {
        let windowFrames = max(256, Int((windowSeconds * sampleRate).rounded()))
        let hopFrames = max(128, windowFrames / 2)
        guard samples.count >= windowFrames + hopFrames else {
            return try bandPower(samples, sampleRate: sampleRate, bandHz: bandHz, microphone: microphone)
        }
        var powers: [Double] = []
        var offset = samples.startIndex
        let limit = samples.endIndex - windowFrames
        while offset <= limit {
            let sub = samples[offset..<(offset + windowFrames)]
            let power = try bandPower(sub, sampleRate: sampleRate, bandHz: bandHz, microphone: microphone)
            if power.isFinite, power >= 0 {
                powers.append(power)
            }
            offset += hopFrames
        }
        guard !powers.isEmpty else {
            return try bandPower(samples, sampleRate: sampleRate, bandHz: bandHz, microphone: microphone)
        }
        powers.sort()
        let mid = powers.count / 2
        if powers.count % 2 == 1 {
            return powers[mid]
        }
        return sqrt(max(0, powers[mid - 1]) * max(0, powers[mid]))
    }

    private static func bandPower(
        _ samples: ArraySlice<Float>,
        sampleRate: Double,
        bandHz: ClosedRange<Double>,
        microphone: MicrophoneCalibrationCurve
    ) throws -> Double {
        let count = fftLength(samples.count)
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
            let freq = Double(bin) * resolution
            total += (re * re + im * im) * powerScale * pow(10, -microphone.correctionDB(at: freq) / 10)
        }
        return total
    }

    private static func fftLength(_ frames: Int) -> Int {
        guard frames > 1 else { return 2 }
        return 1 << (Int.bitWidth - (frames - 1).leadingZeroBitCount)
    }
}
