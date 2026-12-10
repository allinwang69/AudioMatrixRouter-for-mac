import Accelerate
import Foundation

/// The two realtime implementations exposed by the Loudness page. Both are
/// executed by the C DSP layer through Apple Accelerate; this enum only
/// selects the already-configured path.
public enum LoudnessRuntimeBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case sosBiquad
    case fir

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sosBiquad: return "SOS Biquad · vDSP_biquad"
        case .fir: return "FIR · vDSP_conv"
        }
    }

    public var shortTitle: String {
        switch self {
        case .sosBiquad: return "SOS Biquad"
        case .fir: return "FIR"
        }
    }
}

public enum LoudnessLFEMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Uses the ISO-derived target only around the LFE/SUB operating band and
    /// fades to unity outside it. This is the more literal mode.
    case isoBandLimited
    /// Uses a separate low-frequency-only shelf/shape. It never applies the
    /// full-range treble part of ISO 226 to a bass channel.
    case independentLowFrequency

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .isoBandLimited: return L("LFE 頻段內 ISO 曲線", "In-Band LFE ISO Curve")
        case .independentLowFrequency: return L("獨立低頻補償曲線", "Independent Low-Frequency Curve")
        }
    }

    public var detail: String {
        switch self {
        case .isoBandLimited:
            return L("只在 LFE／SUB 工作頻段附近作用，頻段外平滑回到 0 dB。", "Active only around the LFE/SUB operating band, smoothly returning to 0 dB outside it.")
        case .independentLowFrequency:
            return L("只做低頻 shelf／shape，不把高頻等響度補償送進 LFE／SUB。", "Applies only a low-frequency shelf/shape without sending high-frequency equal-loudness compensation to LFE/SUB.")
        }
    }
}

public struct LoudnessRuntimeConfiguration: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var backend: LoudnessRuntimeBackend
    public var lfeMode: LoudnessLFEMode
    public var referencePhon: Double
    public var targetPhon: Double
    public var maximumBassBoostDB: Double
    public var maximumTrebleBoostDB: Double
    public var maximumLowFrequencyBoostDB: Double
    public var availableHeadroomDB: Double
    public var firTapCount: Int

    public init(
        enabled: Bool = false,
        backend: LoudnessRuntimeBackend = .sosBiquad,
        lfeMode: LoudnessLFEMode = .independentLowFrequency,
        referencePhon: Double = 80,
        targetPhon: Double = 80,
        maximumBassBoostDB: Double = 10,
        maximumTrebleBoostDB: Double = 3,
        maximumLowFrequencyBoostDB: Double = 6,
        availableHeadroomDB: Double = 0,
        firTapCount: Int = 129
    ) {
        self.enabled = enabled
        self.backend = backend
        self.lfeMode = lfeMode
        self.referencePhon = referencePhon
        self.targetPhon = targetPhon
        self.maximumBassBoostDB = maximumBassBoostDB
        self.maximumTrebleBoostDB = maximumTrebleBoostDB
        self.maximumLowFrequencyBoostDB = maximumLowFrequencyBoostDB
        self.availableHeadroomDB = availableHeadroomDB
        self.firTapCount = firTapCount
    }

    public var isValid: Bool {
        referencePhon.isFinite && (20...100).contains(referencePhon)
            && targetPhon.isFinite && (20...100).contains(targetPhon)
            && maximumBassBoostDB.isFinite && (0...12).contains(maximumBassBoostDB)
            && maximumTrebleBoostDB.isFinite && (0...6).contains(maximumTrebleBoostDB)
            && maximumLowFrequencyBoostDB.isFinite
            && (0...12).contains(maximumLowFrequencyBoostDB)
            && availableHeadroomDB.isFinite && (0...48).contains(availableHeadroomDB)
            && (33...257).contains(firTapCount)
            && firTapCount.isMultiple(of: 2) == false
    }

    public var normalized: LoudnessRuntimeConfiguration {
        var copy = self
        copy.referencePhon = min(100, max(20, referencePhon.isFinite ? referencePhon : 80))
        copy.targetPhon = min(
            copy.referencePhon,
            max(20, targetPhon.isFinite ? targetPhon : copy.referencePhon)
        )
        copy.maximumBassBoostDB = min(12, max(0, maximumBassBoostDB.isFinite ? maximumBassBoostDB : 10))
        copy.maximumTrebleBoostDB = min(6, max(0, maximumTrebleBoostDB.isFinite ? maximumTrebleBoostDB : 3))
        copy.maximumLowFrequencyBoostDB = min(
            12,
            max(0, maximumLowFrequencyBoostDB.isFinite ? maximumLowFrequencyBoostDB : 6)
        )
        copy.availableHeadroomDB = min(
            48,
            max(0, availableHeadroomDB.isFinite ? availableHeadroomDB : 0)
        )
        let boundedTaps = min(257, max(33, firTapCount))
        copy.firTapCount = boundedTaps.isMultiple(of: 2) ? boundedTaps - 1 : boundedTaps
        return copy
    }
}

public enum LoudnessPeakBudgetPolicy {
    /// During backend/bank transitions, every audible candidate is bounded
    /// by the maximum path norm, not the sum (mix gains are complementary).
    public static func reservation(active: [Double], dormant: [Double], proposed: [Double]) -> [Double] {
        proposed.indices.map { output in
            max(max(proposed[output], active.indices.contains(output) ? active[output] : 0),
                dormant.indices.contains(output) ? dormant[output] : 0)
        }
    }
}

public struct LoudnessDesignedFilterSet: Equatable, Sendable {
    public let sampleRate: Double
    public let firTapCount: Int
    public let maximumSOSSectionCount: Int
    public let firCoefficientsByChannel: [[Float]]
    public let sosCoefficientsByChannel: [[Double]]
    public let sosSectionCountsByChannel: [Int]
    public let responsePoints: [EqualLoudnessPreviewPoint]

    /// ℓ1 impulse norm bounds arbitrary sample peaks, unlike frequency gain.
    /// SOS sections are summed explicitly, with a conservative analytic tail
    /// for the second-order recurrence. Cascaded norms multiply.
    public func samplePeakBoundDB(output: Int, backend: LoudnessRuntimeBackend) -> Double {
        let bound: Double
        if backend == .fir {
            guard firCoefficientsByChannel.indices.contains(output) else { return 120 }
            bound = firCoefficientsByChannel[output].reduce(0) { $0 + abs(Double($1)) }
        } else {
            guard sosCoefficientsByChannel.indices.contains(output),
                  sosSectionCountsByChannel.indices.contains(output) else { return 120 }
            let coefficients = sosCoefficientsByChannel[output]
            var product = 1.0
            for section in 0..<sosSectionCountsByChannel[output] {
                let offset = section * 5
                guard offset + 4 < coefficients.count else { return 120 }
                let b0 = coefficients[offset], b1 = coefficients[offset + 1], b2 = coefficients[offset + 2]
                let a1 = coefficients[offset + 3], a2 = coefficients[offset + 4]
                guard [b0, b1, b2, a1, a2].allSatisfy(\.isFinite) else { return 120 }
                let discriminant = a1 * a1 - 4 * a2
                let rho: Double
                if discriminant >= 0 {
                    let root = sqrt(discriminant)
                    rho = max(abs((-a1 + root) / 2), abs((-a1 - root) / 2))
                } else {
                    rho = sqrt(a2)
                }
                guard rho.isFinite, rho < 1 else { return 120 }
                var previous2 = b0
                var previous1 = b1 - a1 * b0
                var norm = abs(previous2) + abs(previous1)
                for n in 2...32768 {
                    let sample = (n == 2 ? b2 : 0) - a1 * previous1 - a2 * previous2
                    norm += abs(sample)
                    previous2 = previous1
                    previous1 = sample
                }
                // Fundamental recurrence coefficient |u_k| <= (k+1)ρ^k.
                let inverseSquared = 1 / ((1 - rho) * (1 - rho))
                norm += abs(previous1) * (inverseSquared - 1)
                    + abs(a2 * previous2) * inverseSquared
                product *= norm
            }
            bound = product
        }
        guard bound.isFinite, bound > 0 else { return 120 }
        // Small numerical margin for Float/vDSP rounding, but identity needs none.
        return max(0, 20 * log10(bound)) + (bound > 1.000001 ? 0.05 : 0)
    }

    public init(
        sampleRate: Double,
        firTapCount: Int,
        maximumSOSSectionCount: Int,
        firCoefficientsByChannel: [[Float]],
        sosCoefficientsByChannel: [[Double]],
        sosSectionCountsByChannel: [Int],
        responsePoints: [EqualLoudnessPreviewPoint]
    ) {
        self.sampleRate = sampleRate
        self.firTapCount = firTapCount
        self.maximumSOSSectionCount = maximumSOSSectionCount
        self.firCoefficientsByChannel = firCoefficientsByChannel
        self.sosCoefficientsByChannel = sosCoefficientsByChannel
        self.sosSectionCountsByChannel = sosSectionCountsByChannel
        self.responsePoints = responsePoints
    }
}

public struct LoudnessRuntimeDiagnostics: Equatable, Sendable {
    public let backendRawValue: UInt32
    public let enabledChannelCount: Int
    public let currentFIRBank: Int
    public let currentSOSBank: Int
    public let targetFIRBank: Int
    public let targetSOSBank: Int
    public let pendingFIRBank: Int
    public let pendingSOSBank: Int
    public let freeFIRBank: Int
    public let freeSOSBank: Int
    public let firTapCount: Int
    public let sosSectionCount: Int
    public let transitionFramesRemaining: Int
    public let processedBlockCount: UInt64
    public let nonFiniteSampleCount: UInt64

    public init(
        backendRawValue: UInt32 = 0,
        enabledChannelCount: Int = 0,
        currentFIRBank: Int = 0,
        currentSOSBank: Int = 0,
        targetFIRBank: Int = 0,
        targetSOSBank: Int = 0,
        pendingFIRBank: Int = Int.max,
        pendingSOSBank: Int = Int.max,
        freeFIRBank: Int = Int.max,
        freeSOSBank: Int = Int.max,
        firTapCount: Int = 0,
        sosSectionCount: Int = 0,
        transitionFramesRemaining: Int = 0,
        processedBlockCount: UInt64 = 0,
        nonFiniteSampleCount: UInt64 = 0
    ) {
        self.backendRawValue = backendRawValue
        self.enabledChannelCount = enabledChannelCount
        self.currentFIRBank = currentFIRBank
        self.currentSOSBank = currentSOSBank
        self.targetFIRBank = targetFIRBank
        self.targetSOSBank = targetSOSBank
        self.pendingFIRBank = pendingFIRBank
        self.pendingSOSBank = pendingSOSBank
        self.freeFIRBank = freeFIRBank
        self.freeSOSBank = freeSOSBank
        self.firTapCount = firTapCount
        self.sosSectionCount = sosSectionCount
        self.transitionFramesRemaining = transitionFramesRemaining
        self.processedBlockCount = processedBlockCount
        self.nonFiniteSampleCount = nonFiniteSampleCount
    }

    public var backendTitle: String {
        switch backendRawValue {
        case 1: return "SOS Biquad · vDSP_biquad"
        case 2: return "FIR · vDSP_conv"
        default: return L("旁路", "Bypassed")
        }
    }
}

/// Control-thread designer for the realtime ISO loudness stage.
///
/// The expensive design work happens here. The callback receives only fixed
/// buffers and an already-created vDSP setup. The FIR is a bounded,
/// windowed frequency-sampling approximation; it is intentionally not a
/// replacement for the measured room-correction FIR.
public enum LoudnessFilterDesigner {
    public static let maximumSOSSectionCount = 4

    public static func design(
        configuration: LoudnessRuntimeConfiguration,
        outputRoles: [CalibrationChannelRole],
        sampleRate: Double,
        enabledOutputChannels: [Bool]? = nil,
        availableHeadroomDBByOutput: [Double]? = nil,
        fixedLevelOffsetDBByOutput: [Double]? = nil
    ) -> LoudnessDesignedFilterSet {
        let safeConfiguration = configuration.normalized
        let safeSampleRate = min(384_000, max(8_000, sampleRate.isFinite ? sampleRate : 48_000))
        let designMask: [Bool]
        if let enabledOutputChannels,
           enabledOutputChannels.count == outputRoles.count {
            designMask = enabledOutputChannels
        } else {
            designMask = Array(repeating: true, count: outputRoles.count)
        }
        // Reserve 0.5 dB for the FIR approximation/inter-sample peak. The
        // output trim snapshot supplies the actual global headroom, so a
        // Router Master at 0 dB deliberately results in no positive boost.
        let usableHeadroom = max(0, safeConfiguration.availableHeadroomDB - 0.5)
        let boundedConfiguration = LoudnessRuntimeConfiguration(
            enabled: safeConfiguration.enabled,
            backend: safeConfiguration.backend,
            lfeMode: safeConfiguration.lfeMode,
            referencePhon: safeConfiguration.referencePhon,
            targetPhon: safeConfiguration.targetPhon,
            maximumBassBoostDB: min(safeConfiguration.maximumBassBoostDB, usableHeadroom),
            maximumTrebleBoostDB: min(safeConfiguration.maximumTrebleBoostDB, usableHeadroom),
            maximumLowFrequencyBoostDB: min(
                safeConfiguration.maximumLowFrequencyBoostDB,
                usableHeadroom
            ),
            availableHeadroomDB: safeConfiguration.availableHeadroomDB,
            firTapCount: safeConfiguration.firTapCount
        )
        let baseProfile = EqualLoudnessPreviewModel.profile(configuration: .init(
            enabled: true,
            referencePhon: boundedConfiguration.referencePhon,
            targetPhon: boundedConfiguration.targetPhon,
            maximumBassBoostDB: boundedConfiguration.maximumBassBoostDB,
            maximumTrebleBoostDB: boundedConfiguration.maximumTrebleBoostDB,
            curveModel: .iso226_2023
        ))
        let tapCount = safeConfiguration.firTapCount
        // Each lane owns its budget; a constrained LFE must not suppress
        // compensation on unrelated main-speaker lanes.
        func laneProfile(_ index: Int) -> ([EqualLoudnessPreviewPoint], Double) {
            let offset = fixedLevelOffsetDBByOutput.flatMap {
                $0.count == outputRoles.count && $0[index].isFinite ? min(0, max(-96, $0[index])) : nil
            } ?? 0
            let budget = availableHeadroomDBByOutput.flatMap {
                $0.count == outputRoles.count && $0[index].isFinite && $0[index] >= 0 ? $0[index] : nil
            }
            if budget == nil && offset == 0 {
                return (baseProfile, boundedConfiguration.maximumLowFrequencyBoostDB)
            }
            let room = max(0, (budget ?? safeConfiguration.availableHeadroomDB) - 0.5)
            return (EqualLoudnessPreviewModel.profile(configuration: .init(
                enabled: true,
                referencePhon: safeConfiguration.referencePhon,
                targetPhon: max(20, safeConfiguration.targetPhon + offset),
                maximumBassBoostDB: min(safeConfiguration.maximumBassBoostDB, room),
                maximumTrebleBoostDB: min(safeConfiguration.maximumTrebleBoostDB, room),
                curveModel: .iso226_2023
            )), min(safeConfiguration.maximumLowFrequencyBoostDB, room))
        }
        let fir = outputRoles.indices.map { index in
            guard designMask[index] else { return identityFIR() }
            let (profile, lowMaximum) = laneProfile(index)
            return designFIR(
                role: outputRoles[index],
                mode: boundedConfiguration.lfeMode,
                profile: profile,
                maximumLowFrequencyBoostDB: lowMaximum,
                sampleRate: safeSampleRate,
                tapCount: tapCount
            )
        }
        let sos = outputRoles.indices.map { index in
            guard designMask[index] else { return identitySOS() }
            let (profile, lowMaximum) = laneProfile(index)
            return designSOS(
                role: outputRoles[index],
                mode: boundedConfiguration.lfeMode,
                profile: profile,
                maximumLowFrequencyBoostDB: lowMaximum,
                sampleRate: safeSampleRate
            )
        }
        return .init(
            sampleRate: safeSampleRate,
            firTapCount: tapCount,
            maximumSOSSectionCount: maximumSOSSectionCount,
            firCoefficientsByChannel: fir.map { $0.coefficients },
            sosCoefficientsByChannel: sos.map { $0.coefficients },
            sosSectionCountsByChannel: sos.map { $0.sectionCount },
            responsePoints: baseProfile
        )
    }

    private static func identityFIR() -> (coefficients: [Float], sectionCount: Int) {
        // Disabled channels are bypassed by the realtime channel mask. Keep a
        // valid minimal lane so the bank remains dimensionally complete
        // without paying for an unused full FIR design.
        ([1], 0)
    }

    private static func identitySOS() -> (coefficients: [Double], sectionCount: Int) {
        ([1, 0, 0, 0, 0], 1)
    }

    public static func compensation(
        at frequencyHz: Double,
        role: CalibrationChannelRole,
        mode: LoudnessLFEMode,
        profile: [EqualLoudnessPreviewPoint],
        maximumLowFrequencyBoostDB: Double,
        sampleRate: Double
    ) -> Double {
        let base = interpolate(profile, at: max(20, frequencyHz))
        guard role.isLowFrequency else { return base }
        let band = role.measurementSweepBand(sampleRate: sampleRate)
        let start = max(20, band.startFrequencyHz)
        let end = max(start + 1, band.endFrequencyHz)
        switch mode {
        case .isoBandLimited:
            let lowFade = max(10, start / 2)
            let highFade = min(sampleRate * 0.45, end * 2)
            if frequencyHz < lowFade || frequencyHz > highFade { return 0 }
            if frequencyHz < start {
                return base * smoothstep((frequencyHz - lowFade) / max(1, start - lowFade))
            }
            if frequencyHz > end {
                return base * smoothstep((highFade - frequencyHz) / max(1, highFade - end))
            }
            return base
        case .independentLowFrequency:
            let cap = min(12, max(0, maximumLowFrequencyBoostDB))
            let anchor = min(end, max(start + 1, 63))
            if frequencyHz < start / 2 || frequencyHz > end * 2 { return 0 }
            let shape: Double
            if frequencyHz <= anchor {
                let ratio = smoothstep(log(max(1, frequencyHz) / start) / log(anchor / start))
                shape = 0.45 + 0.55 * ratio
            } else if frequencyHz <= end {
                let ratio = smoothstep((frequencyHz - anchor) / max(1, end - anchor))
                shape = 1 - 0.55 * ratio
            } else {
                shape = smoothstep((end * 2 - frequencyHz) / end)
            }
            let isoHint = max(0, base) * 0.20
            return min(cap, max(0, cap * shape + isoHint))
        }
    }

    private static func designFIR(
        role: CalibrationChannelRole,
        mode: LoudnessLFEMode,
        profile: [EqualLoudnessPreviewPoint],
        maximumLowFrequencyBoostDB: Double,
        sampleRate: Double,
        tapCount: Int
    ) -> (coefficients: [Float], sectionCount: Int) {
        let gridCount = 4_096
        let halfGrid = gridCount / 2
        let center = Double(tapCount - 1) * 0.5
        var magnitudes = Array(repeating: 1.0, count: halfGrid + 1)
        for bin in 0...halfGrid {
            let frequency = Double(bin) * sampleRate / Double(gridCount)
            let gain = compensation(
                at: frequency,
                role: role,
                mode: mode,
                profile: profile,
                maximumLowFrequencyBoostDB: maximumLowFrequencyBoostDB,
                sampleRate: sampleRate
            )
            magnitudes[bin] = pow(10, min(12, max(-12, gain)) / 20)
        }
        var coefficients = Array(repeating: 0.0, count: tapCount)
        for tap in 0..<tapCount {
            let relative = Double(tap) - center
            var sum = magnitudes[0] + magnitudes[halfGrid] * cos(Double.pi * relative)
            if halfGrid > 1 {
                for bin in 1..<halfGrid {
                    let phase = 2 * Double.pi * Double(bin) * relative / Double(gridCount)
                    sum += 2 * magnitudes[bin] * cos(phase)
                }
            }
            let window = 0.5 - 0.5 * cos(
                2 * Double.pi * Double(tap) / Double(max(1, tapCount - 1))
            )
            coefficients[tap] = sum / Double(gridCount) * window
        }
        let anchorMagnitude = magnitude(
            coefficients: coefficients,
            frequencyHz: 1_000,
            sampleRate: sampleRate
        )
        if anchorMagnitude.isFinite && anchorMagnitude > 1.0e-9 {
            coefficients = coefficients.map { $0 / anchorMagnitude }
        }
        return (coefficients.map(Float.init), 0)
    }

    private static func designSOS(
        role: CalibrationChannelRole,
        mode: LoudnessLFEMode,
        profile: [EqualLoudnessPreviewPoint],
        maximumLowFrequencyBoostDB: Double,
        sampleRate: Double
    ) -> (coefficients: [Double], sectionCount: Int) {
        let lowGain = compensation(
            at: 80,
            role: role,
            mode: mode,
            profile: profile,
            maximumLowFrequencyBoostDB: maximumLowFrequencyBoostDB,
            sampleRate: sampleRate
        )
        if role.isLowFrequency {
            let section = lowShelf(
                frequencyHz: role == .lfe ? 63 : 80,
                gainDB: lowGain,
                sampleRate: sampleRate
            )
            return (section, 1)
        }

        let midGain = compensation(
            at: 3_150,
            role: role,
            mode: mode,
            profile: profile,
            maximumLowFrequencyBoostDB: maximumLowFrequencyBoostDB,
            sampleRate: sampleRate
        )
        let highGain = compensation(
            at: 8_000,
            role: role,
            mode: mode,
            profile: profile,
            maximumLowFrequencyBoostDB: maximumLowFrequencyBoostDB,
            sampleRate: sampleRate
        )
        return (
            lowShelf(frequencyHz: 100, gainDB: lowGain, sampleRate: sampleRate)
                + peak(frequencyHz: 3_150, gainDB: midGain, q: 0.75, sampleRate: sampleRate)
                + highShelf(frequencyHz: 7_000, gainDB: highGain, sampleRate: sampleRate),
            3
        )
    }

    private static func lowShelf(
        frequencyHz: Double,
        gainDB: Double,
        sampleRate: Double
    ) -> [Double] {
        shelf(frequencyHz: frequencyHz, gainDB: gainDB, sampleRate: sampleRate, high: false)
    }

    private static func highShelf(
        frequencyHz: Double,
        gainDB: Double,
        sampleRate: Double
    ) -> [Double] {
        shelf(frequencyHz: frequencyHz, gainDB: gainDB, sampleRate: sampleRate, high: true)
    }

    private static func shelf(
        frequencyHz: Double,
        gainDB: Double,
        sampleRate: Double,
        high: Bool
    ) -> [Double] {
        let gain = pow(10, min(12, max(-12, gainDB)) / 40)
        let omega = 2 * Double.pi * min(sampleRate * 0.45, max(10, frequencyHz)) / sampleRate
        let cosine = cos(omega)
        let sine = sin(omega)
        let alpha = sine / 2 * sqrt(2)
        let beta = 2 * sqrt(gain) * alpha
        let aPlus = gain + 1
        let aMinus = gain - 1
        let b0: Double
        let b1: Double
        let b2: Double
        let a0: Double
        let a1: Double
        let a2: Double
        if high {
            b0 = gain * (aPlus + aMinus * cosine + beta)
            b1 = -2 * gain * (aMinus + aPlus * cosine)
            b2 = gain * (aPlus + aMinus * cosine - beta)
            a0 = aPlus - aMinus * cosine + beta
            a1 = 2 * (aMinus - aPlus * cosine)
            a2 = aPlus - aMinus * cosine - beta
        } else {
            b0 = gain * (aPlus - aMinus * cosine + beta)
            b1 = 2 * gain * (aMinus - aPlus * cosine)
            b2 = gain * (aPlus - aMinus * cosine - beta)
            a0 = aPlus + aMinus * cosine + beta
            a1 = -2 * (aMinus + aPlus * cosine)
            a2 = aPlus + aMinus * cosine - beta
        }
        return normalize(b0: b0, b1: b1, b2: b2, a0: a0, a1: a1, a2: a2)
    }

    private static func peak(
        frequencyHz: Double,
        gainDB: Double,
        q: Double,
        sampleRate: Double
    ) -> [Double] {
        let amplitude = pow(10, min(12, max(-12, gainDB)) / 40)
        let omega = 2 * Double.pi * min(sampleRate * 0.45, max(10, frequencyHz)) / sampleRate
        let cosine = cos(omega)
        let sine = sin(omega)
        let alpha = sine / (2 * max(0.1, q))
        return normalize(
            b0: 1 + alpha * amplitude,
            b1: -2 * cosine,
            b2: 1 - alpha * amplitude,
            a0: 1 + alpha / amplitude,
            a1: -2 * cosine,
            a2: 1 - alpha / amplitude
        )
    }

    private static func normalize(
        b0: Double,
        b1: Double,
        b2: Double,
        a0: Double,
        a1: Double,
        a2: Double
    ) -> [Double] {
        guard a0.isFinite, abs(a0) > 1.0e-12 else {
            return [1, 0, 0, 0, 0]
        }
        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    private static func magnitude(
        coefficients: [Double],
        frequencyHz: Double,
        sampleRate: Double
    ) -> Double {
        let omega = 2 * Double.pi * frequencyHz / sampleRate
        var real = 0.0
        var imaginary = 0.0
        for (index, coefficient) in coefficients.enumerated() {
            let phase = omega * Double(index)
            real += coefficient * cos(phase)
            imaginary -= coefficient * sin(phase)
        }
        return hypot(real, imaginary)
    }

    private static func interpolate(
        _ points: [EqualLoudnessPreviewPoint],
        at frequencyHz: Double
    ) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if frequencyHz <= first.frequencyHz { return first.compensationDecibels }
        if frequencyHz >= last.frequencyHz { return last.compensationDecibels }
        guard let upper = points.firstIndex(where: { $0.frequencyHz >= frequencyHz }), upper > 0 else {
            return 0
        }
        let lower = points[upper - 1]
        let higher = points[upper]
        let ratio = log(frequencyHz / lower.frequencyHz)
            / log(higher.frequencyHz / lower.frequencyHz)
        return lower.compensationDecibels
            + ratio * (higher.compensationDecibels - lower.compensationDecibels)
    }

    private static func smoothstep(_ value: Double) -> Double {
        let x = min(1, max(0, value))
        return x * x * (3 - 2 * x)
    }
}
