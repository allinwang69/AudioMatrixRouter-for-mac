import Accelerate
import Foundation

/// Relative direct-output alignment using the same band-limited pink noise
/// on the center and .1 outputs. The production Dolby format gain is separate.
public enum LFEInBandCalibration {
    public static let bandCenters: [Double] = [20, 25, 31.5, 40, 50, 63, 80]
    public static let signalRange: ClosedRange<Double> = -55 ... -25
    public static let trialTrimRange: ClosedRange<Double> = -66 ... 0
    public static let minimumSNRDB = 15.0
    public static let maximumRepeatSpreadDB = 2.0
    public static let maximumResidualDB = 3.0
    public static let referenceBoostRange: ClosedRange<Double> = 0...18
    public static let defaultAlignmentBandCenters: [Double] = [50, 63, 80]
    public static let minimumUsableBands = 3
    public static let noiseSeconds = 3.0
    public static let signalSeconds = 6.0
    public static let tailSeconds = 0.5

    public struct Reading: Codable, Equatable, Sendable {
        public let micDBFS: Double
        public let snrDB: Double

        public init(micDBFS: Double, snrDB: Double) {
            self.micDBFS = micDBFS
            self.snrDB = snrDB
        }
    }

    public struct Band: Codable, Equatable, Identifiable, Sendable {
        public let frequencyHz: Double
        public let referenceMicDBFS: Double
        public let lowMicDBFS: Double
        public let minimumSNRDB: Double
        public let repeatSpreadDB: Double
        public var referenceMinimumSNRDB: Double? = nil
        public var lowMinimumSNRDB: Double? = nil
        public var referenceRepeatSpreadDB: Double? = nil
        public var lowRepeatSpreadDB: Double? = nil

        public init(frequencyHz: Double, referenceMicDBFS: Double, lowMicDBFS: Double,
                    minimumSNRDB: Double, repeatSpreadDB: Double,
                    referenceMinimumSNRDB: Double? = nil, lowMinimumSNRDB: Double? = nil,
                    referenceRepeatSpreadDB: Double? = nil, lowRepeatSpreadDB: Double? = nil) {
            self.frequencyHz = frequencyHz
            self.referenceMicDBFS = referenceMicDBFS
            self.lowMicDBFS = lowMicDBFS
            self.minimumSNRDB = minimumSNRDB
            self.repeatSpreadDB = repeatSpreadDB
            self.referenceMinimumSNRDB = referenceMinimumSNRDB
            self.lowMinimumSNRDB = lowMinimumSNRDB
            self.referenceRepeatSpreadDB = referenceRepeatSpreadDB
            self.lowRepeatSpreadDB = lowRepeatSpreadDB
        }

        public var id: Double { frequencyHz }
        public var deltaDB: Double { lowMicDBFS - referenceMicDBFS }
        public var usable: Bool {
            frequencyHz.isFinite && referenceMicDBFS.isFinite && lowMicDBFS.isFinite
                && minimumSNRDB.isFinite && repeatSpreadDB.isFinite
                && minimumSNRDB >= LFEInBandCalibration.minimumSNRDB
                && repeatSpreadDB >= 0 && repeatSpreadDB <= LFEInBandCalibration.maximumRepeatSpreadDB
        }
        public var referenceUsable: Bool? {
            guard let snr = referenceMinimumSNRDB, let spread = referenceRepeatSpreadDB else { return nil }
            return snr.isFinite && snr >= LFEInBandCalibration.minimumSNRDB && spread.isFinite
                && (0...LFEInBandCalibration.maximumRepeatSpreadDB).contains(spread)
        }
        public var lowUsable: Bool? {
            guard let snr = lowMinimumSNRDB, let spread = lowRepeatSpreadDB else { return nil }
            return snr.isFinite && snr >= LFEInBandCalibration.minimumSNRDB && spread.isFinite
                && (0...LFEInBandCalibration.maximumRepeatSpreadDB).contains(spread)
        }
    }

    public struct Report: Codable, Equatable, Sendable {
        public let referenceChannelID: String
        public let lowChannelID: String
        public let probeRMSDBFS: Double
        public let referenceTrimDB: Double
        public let trialTrimDB: Double
        public let usedInstalledFIR: Bool
        public let wetFIR: Bool
        public var bands: [Band]
        public var referenceProbeBoostDB: Double? = nil
        public var subLevelCeilingDB: Double? = nil
        public var adaptationNotes: [String]? = nil
        /// Nil preserves the original calculation for existing saved alignments.
        public var alignmentBandCenters: [Double]? = nil
        /// An explicit level-only application can be bounded against an
        /// existing playback baseline rather than the louder test drive.
        public var applicationReferenceTrimDB: Double? = nil
        public var effectiveReferenceProbeBoostDB: Double { referenceProbeBoostDB ?? 0 }
        public var hasSeparateQuality: Bool {
            !bands.isEmpty && bands.allSatisfy { $0.referenceUsable != nil && $0.lowUsable != nil }
        }
        public var referenceUsableBandCount: Int { bands.filter { $0.referenceUsable == true }.count }
        public var lowUsableBandCount: Int { bands.filter { $0.lowUsable == true }.count }
        public var guidance: String {
            if alignmentBandCenters != nil { return fixedAlignmentGuidance }
            if canApply { return L("品質與調整範圍通過，可檢查帶內基準並套用。", "Quality and adjustment range passed; review the in-band baseline and apply.") }
            if !hasSeparateQuality { return L("此舊結果未保存分路品質，可從保存錄音補算或重新量測。", "This legacy result does not store per-path quality; recompute from saved captures or re-measure.") }
            if referenceUsableBandCount < LFEInBandCalibration.minimumUsableBands
                && lowUsableBandCount < LFEInBandCalibration.minimumUsableBands {
                return L("中置與 LFE 都不足 3 個可用頻帶。先確認 SUB 上限內能取得合格錄音，再改善中置參考訊號。", "Both Center and LFE have fewer than 3 usable bands. First ensure qualified captures within the SUB ceiling, then improve the Center reference signal.")
            }
            if referenceUsableBandCount < LFEInBandCalibration.minimumUsableBands {
                return L("先檢查中置。中置只有 \(referenceUsableBandCount) 個可用頻帶，請看各頻帶的中置訊噪比與重測差。", "Check Center first. Center has only \(referenceUsableBandCount) usable band(s); inspect per-band Center SNR and repeat spread.")
            }
            if lowUsableBandCount < LFEInBandCalibration.minimumUsableBands {
                return L("中置已有足夠頻帶。LFE 只有 \(lowUsableBandCount) 個可用頻帶，請檢查 SUB 音量上限、底噪與低頻響應。", "Center has enough usable bands. LFE has only \(lowUsableBandCount) usable band(s); check SUB level ceiling, noise floor, and low-frequency response.")
            }
            if usableBands.count < LFEInBandCalibration.minimumUsableBands {
                return L("兩路共同合格頻帶不足 3 個，請查看表格中未通過的那一邊。", "Fewer than 3 bands are jointly qualified across both paths; check which path failed in the table.")
            }
            if let ceiling = subLevelCeilingDB, let trim = recommendedTrimDB, trim > ceiling {
                return L("建議基準超過本輪 SUB 音量上限。請檢查底噪及播放配平，再決定下一輪的上限。", "Recommended baseline exceeds this round's SUB level ceiling. Check noise floor and playback trim before choosing the next ceiling.")
            }
            return L("量測品質可用，但需要的電平微調超過 ±6 dB，請調整 LFE 試測衰減後重測。", "Measurement quality is usable, but the required level adjustment exceeds ±6 dB; adjust the LFE trial attenuation and retake.")
        }

        public var usableBands: [Band] { bands.filter(\.usable) }
        public var fineAdjustmentDB: Double? {
            let deltas = calculationBands.map(\.deltaDB).sorted()
            let middle = deltas.count / 2
            guard deltas.count >= LFEInBandCalibration.minimumUsableBands else { return nil }
            return deltas.count.isMultiple(of: 2)
                ? -(deltas[middle - 1] + deltas[middle]) / 2 : -deltas[middle]
        }
        public var recommendedTrimDB: Double? { fineAdjustmentDB.map { trialTrimDB + $0 } }
        public var canApply: Bool {
            guard let fineAdjustmentDB, let recommendedTrimDB else { return false }
            return !referenceChannelID.isEmpty && !lowChannelID.isEmpty && referenceChannelID != lowChannelID
                && alignmentSelectionIsValid && alignmentQualityPassed
                && bands.map(\.frequencyHz) == LFEInBandCalibration.bandCenters
                && LFEInBandCalibration.signalRange.contains(probeRMSDBFS)
                && (-48...0).contains(referenceTrimDB)
                && LFEInBandCalibration.referenceBoostRange.contains(effectiveReferenceProbeBoostDB)
                && referenceTrimDB + effectiveReferenceProbeBoostDB <= 0
                && (subLevelCeilingDB.map {
                    LFEInBandCalibration.trialTrimRange.contains($0)
                        && trialTrimDB <= $0 + 0.000_001 && recommendedTrimDB <= $0 + 0.000_001
                } ?? true)
                && LFEInBandCalibration.trialTrimRange.contains(trialTrimDB)
                && LFEInBandCalibration.trialTrimRange.contains(recommendedTrimDB)
                && (applicationReferenceTrimDB.map { LFEInBandCalibration.trialTrimRange.contains($0) } ?? true)
                && LowFrequencyLevelAlignment.fineRange.contains(applicationReferenceTrimDB.map { recommendedTrimDB - $0 } ?? fineAdjustmentDB)
        }

        public func projectedDeltaDB(for band: Band, formatGainDB: Double) -> Double? {
            guard band.usable, let fineAdjustmentDB else { return nil }
            return band.deltaDB + fineAdjustmentDB + formatGainDB
        }
    }

    public struct AutomaticAdjustment: Equatable, Sendable {
        public let referenceBoostDB: Double
        public let trialTrimDB: Double
        public let reason: String
    }

    public static func automaticAdjustment(report: Report, subCeilingDB: Double) -> AutomaticAdjustment? {
        guard report.hasSeparateQuality, !report.canApply,
              report.bands.map(\.frequencyHz) == bandCenters,
              signalRange.contains(report.probeRMSDBFS),
              trialTrimRange.contains(report.trialTrimDB), trialTrimRange.contains(subCeilingDB),
              (-48...0).contains(report.referenceTrimDB),
              referenceBoostRange.contains(report.effectiveReferenceProbeBoostDB),
              report.effectiveReferenceProbeBoostDB <= maximumReferenceBoostDB(trimDB: report.referenceTrimDB),
              report.bands.allSatisfy({ band in
                  [band.referenceMicDBFS, band.lowMicDBFS, band.referenceMinimumSNRDB ?? .nan,
                   band.lowMinimumSNRDB ?? .nan, band.referenceRepeatSpreadDB ?? .nan,
                   band.lowRepeatSpreadDB ?? .nan].allSatisfy(\.isFinite)
              }),
              report.subLevelCeilingDB.map({ trialTrimRange.contains($0) }) ?? true else { return nil }
        let subCeiling = min(subCeilingDB, report.subLevelCeilingDB ?? subCeilingDB)
        guard report.trialTrimDB <= subCeiling else { return nil }
        let currentBoost = report.effectiveReferenceProbeBoostDB
        let ceiling = maximumReferenceBoostDB(trimDB: report.referenceTrimDB)
        if report.alignmentBandCenters != nil {
            return fixedBandAdjustment(report: report, subCeilingDB: subCeiling)
        }
        if report.lowUsableBandCount < minimumUsableBands {
            guard report.bands.contains(where: { ($0.lowMinimumSNRDB ?? .infinity) < minimumSNRDB }),
                  report.trialTrimDB < subCeiling else { return nil }
            return .init(referenceBoostDB: currentBoost, trialTrimDB: min(subCeiling, report.trialTrimDB + 3),
                reason: L("LFE 訊噪比不足，在本輪上限內增加最多 3 dB。", "Insufficient LFE SNR; increasing by up to 3 dB within this round's ceiling."))
        }
        let candidates = report.bands.filter { $0.lowUsable == true }
        let referenceReady = candidates.filter { $0.referenceUsable == true }.count >= minimumUsableBands
        let referenceTooQuiet = candidates.contains {
            ($0.referenceMinimumSNRDB ?? .infinity) < minimumSNRDB
        }
        if !referenceReady && referenceTooQuiet && currentBoost < ceiling {
            return .init(referenceBoostDB: min(ceiling, currentBoost + 3),
                trialTrimDB: report.trialTrimDB,
                reason: L("中置可用頻帶不足，中置測試增益增加最多 3 dB。", "Insufficient usable Center bands; increasing Center probe boost by up to 3 dB."))
        }
        guard report.usableBands.count >= minimumUsableBands,
              let fine = report.fineAdjustmentDB, let target = report.recommendedTrimDB,
              target <= subCeiling else { return nil }
        if abs(fine) > LowFrequencyLevelAlignment.fineRange.upperBound {
            let step = min(6, max(-6, target - report.trialTrimDB))
            let next = min(subCeiling, max(trialTrimRange.lowerBound, report.trialTrimDB + step))
            guard abs(next - report.trialTrimDB) > 0.001 else { return nil }
            return .init(referenceBoostDB: currentBoost, trialTrimDB: next,
                reason: L("LFE 所需微調超出範圍，調整試測衰減後重測。", "Required LFE fine adjustment is out of range; adjusting trial attenuation and retaking."))
        }
        return nil
    }

    public static func report(reference: [[Reading]], low: [[Reading]],
                              referenceChannelID: String, lowChannelID: String,
                              probeRMSDBFS: Double, referenceTrimDB: Double, trialTrimDB: Double,
                              installedFIR: Bool, wetFIR: Bool, referenceProbeBoostDB: Double = 0,
                              alignmentBandCenters: [Double]? = nil) throws -> Report {
        guard reference.count == 2, low.count == 2,
              alignmentBandCenters.map({ validAlignmentBands($0) }) ?? true,
              referenceBoostRange.contains(referenceProbeBoostDB),
              (-48...0).contains(referenceTrimDB), referenceTrimDB + referenceProbeBoostDB <= 0,
              (reference + low).allSatisfy({ $0.count == bandCenters.count }) else {
            throw Failure(L("需要中置與 LFE 各兩次完整錄音。", "Requires two complete captures each for Center and LFE."))
        }
        let bands = bandCenters.enumerated().map { index, frequency in
            let c1 = reference[0][index], c2 = reference[1][index]
            let l1 = low[0][index], l2 = low[1][index]
            return Band(frequencyHz: frequency, referenceMicDBFS: (c1.micDBFS + c2.micDBFS) / 2 - referenceProbeBoostDB,
                        lowMicDBFS: (l1.micDBFS + l2.micDBFS) / 2,
                        minimumSNRDB: min(c1.snrDB, c2.snrDB, l1.snrDB, l2.snrDB),
                        repeatSpreadDB: max(abs(c1.micDBFS - c2.micDBFS), abs(l1.micDBFS - l2.micDBFS)),
                        referenceMinimumSNRDB: min(c1.snrDB, c2.snrDB),
                        lowMinimumSNRDB: min(l1.snrDB, l2.snrDB),
                        referenceRepeatSpreadDB: abs(c1.micDBFS - c2.micDBFS),
                        lowRepeatSpreadDB: abs(l1.micDBFS - l2.micDBFS))
        }
        return .init(referenceChannelID: referenceChannelID, lowChannelID: lowChannelID,
                     probeRMSDBFS: probeRMSDBFS, referenceTrimDB: referenceTrimDB, trialTrimDB: trialTrimDB,
                     usedInstalledFIR: installedFIR, wetFIR: wetFIR, bands: bands,
                     referenceProbeBoostDB: referenceProbeBoostDB, alignmentBandCenters: alignmentBandCenters)
    }

    public static func maximumReferenceBoostDB(trimDB: Double) -> Double {
        guard trimDB.isFinite, (-48...0).contains(trimDB) else { return 0 }
        return min(referenceBoostRange.upperBound, -trimDB)
    }

    public static func referenceExcitation(_ pink: [Float], trimDB: Double, boostDB: Double) throws -> [Float] {
        guard !pink.isEmpty, (-48...0).contains(trimDB),
              (0...maximumReferenceBoostDB(trimDB: trimDB)).contains(boostDB) else {
            throw Failure(L("中置量測增益超出可用範圍。", "Center measurement gain is out of range."))
        }
        let gain = Float(pow(10, (trimDB + boostDB) / 20))
        let samples = pink.map { $0 * gain }
        guard samples.allSatisfy({ $0.isFinite && abs($0) <= 0.25 }) else {
            throw Failure(L("中置測試音的數位峰值過高，請降低測試電平或增量。", "Center test signal digital peak is too high; lower the test level or probe boost."))
        }
        return samples
    }

    public static func pinkNoise(sampleRate: Double, rmsDBFS: Double) throws -> [Float] {
        guard (8_000...384_000).contains(sampleRate), signalRange.contains(rmsDBFS) else {
            throw Failure(L("帶內量測取樣率或測試音電平超出範圍。", "In-band measurement sample rate or test signal level is out of range."))
        }
        let frames = Int(signalSeconds * sampleRate)
        let count = fftLength(frames)
        var real = Array(repeating: Float.zero, count: count)
        var imag = real
        let delta = sampleRate / Double(count)
        let edges = bandEdges(0).lowerBound...bandEdges(bandCenters.count - 1).upperBound
        let first = Int(ceil(edges.lowerBound / delta))
        let last = Int(floor(edges.upperBound / delta))
        var seed: UInt32 = 1
        for bin in first...last {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            let phase = Double(seed) * (2 * .pi / 4_294_967_296)
            let magnitude = 1 / sqrt(delta * Double(bin))
            real[bin] = Float(magnitude * cos(phase))
            imag[bin] = Float(magnitude * sin(phase))
            real[count - bin] = real[bin]
            imag[count - bin] = -imag[bin]
        }
        let transform = try vDSP.DiscreteFourierTransform<Float>(previous: nil, count: count,
            direction: .inverse, transformType: .complexComplex, ofType: Float.self)
        var samples = Array(transform.transform(real: real, imaginary: imag).real.prefix(frames))
        let fade = Int(0.1 * sampleRate)
        for i in 0..<fade {
            let envelope = Float(0.5 - 0.5 * cos(.pi * Double(i) / Double(fade)))
            samples[i] *= envelope
            samples[frames - 1 - i] *= envelope
        }
        let rms = sqrt(samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(frames))
        let scale = Float(pow(10, rmsDBFS / 20) / rms)
        for index in samples.indices { samples[index] *= scale }
        guard samples.allSatisfy({ $0.isFinite && abs($0) <= 0.25 }) else {
            throw Failure(L("粉紅噪音的峰值過高，請調低測試音。", "Pink noise peak is too high; lower the test signal level."))
        }
        return samples
    }

    public static func analyze(capture: [Float], sampleRate: Double,
                               microphone: MicrophoneCalibrationCurve) throws -> [Reading] {
        guard (8_000...384_000).contains(sampleRate) else { throw Failure(L("無效的取樣率。", "Invalid sample rate.")) }
        let noiseLength = Int(noiseSeconds * sampleRate)
        let signalStart = Int((signalSeconds - 0.15) * sampleRate)
        let signalEnd = signalStart + noiseLength
        guard capture.count >= noiseLength + Int(signalSeconds * sampleRate) + Int(tailSeconds * sampleRate),
              capture.allSatisfy({ $0.isFinite && abs($0) < 0.99 }) else {
            throw Failure(L("錄音不完整、超界或含無效樣本。", "Capture is incomplete, clipped, or contains invalid samples."))
        }
        let noise = try bandPowers(capture.prefix(noiseLength), rate: sampleRate, microphone: microphone)
        let sounded = try bandPowers(capture[signalStart..<signalEnd], rate: sampleRate, microphone: microphone)
        guard (sounded + noise).allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw Failure(L("頻帶能量無效，請檢查麥克風校正檔。", "Invalid band energy; check the microphone calibration file."))
        }
        return zip(sounded, noise).map { signal, floor in
            let power = max(1e-20, signal - floor)
            return .init(micDBFS: 10 * log10(power), snrDB: 10 * log10(power / max(1e-20, floor)))
        }
    }

    private static func bandPowers(_ samples: ArraySlice<Float>, rate: Double,
                                   microphone: MicrophoneCalibrationCurve) throws -> [Double] {
        let count = fftLength(samples.count)
        var real = Array(repeating: Float.zero, count: count)
        let mean = samples.reduce(0, +) / Float(samples.count)
        var sumSquaredWindow = 0.0
        for (index, sample) in samples.enumerated() {
            let window = 0.5 - 0.5 * cos(2 * .pi * Double(index) / Double(samples.count - 1))
            real[index] = (sample - mean) * Float(window)
            sumSquaredWindow += window * window
        }
        let transform = try vDSP.DiscreteFourierTransform<Float>(previous: nil, count: count,
            direction: .forward, transformType: .complexComplex, ofType: Float.self)
        let spectrum = transform.transform(real: real, imaginary: Array(repeating: 0, count: count))
        let resolution = rate / Double(count)
        let powerScale = 2 / (Double(count) * sumSquaredWindow)
        return bandCenters.indices.map { index in
            let edges = bandEdges(index)
            return (Int(ceil(edges.lowerBound / resolution))..<Int(ceil(edges.upperBound / resolution)))
                .reduce(0.0) { sum, bin in
                    let re = Double(spectrum.real[bin]), im = Double(spectrum.imaginary[bin])
                    return sum + (re * re + im * im) * powerScale
                        * pow(10, -microphone.correctionDB(at: Double(bin) * resolution) / 10)
                }
        }
    }

    // Preferred labels follow the exact base-ten frequencies on the FFT grid.
    private static func bandEdges(_ index: Int) -> ClosedRange<Double> {
        let step = Double(index - 17)
        return (1_000 * pow(10, (step - 0.5) / 10))...(1_000 * pow(10, (step + 0.5) / 10))
    }

    private static func fftLength(_ frames: Int) -> Int {
        1 << (Int.bitWidth - (frames - 1).leadingZeroBitCount)
    }

    public struct Failure: LocalizedError {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }
}
