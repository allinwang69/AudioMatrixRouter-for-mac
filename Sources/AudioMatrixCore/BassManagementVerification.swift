import Foundation

/// One point in the offline main-speaker + physical-subwoofer verification.
/// The measured responses are kept separate from the crossover paths so the
/// report can show whether a problem comes from the room/speaker response or
/// from phase/delay/polarity in the proposed crossover.
public struct BassManagementVerificationPoint: Equatable, Sendable {
    public let frequencyHz: Double
    public let measuredMainDB: Double
    public let measuredSubDB: Double
    public let mainPathDB: Double
    public let subPathDB: Double
    public let combinedDB: Double
    public let phaseDifferenceDegrees: Double

    public init(
        frequencyHz: Double,
        measuredMainDB: Double,
        measuredSubDB: Double,
        mainPathDB: Double,
        subPathDB: Double,
        combinedDB: Double,
        phaseDifferenceDegrees: Double
    ) {
        self.frequencyHz = frequencyHz
        self.measuredMainDB = measuredMainDB
        self.measuredSubDB = measuredSubDB
        self.mainPathDB = mainPathDB
        self.subPathDB = subPathDB
        self.combinedDB = combinedDB
        self.phaseDifferenceDegrees = phaseDifferenceDegrees
    }
}

/// Offline evidence only. A warning here must not silently enable realtime
/// bass management; the final live path still requires a later admission
/// stage with a verified crossover and headroom budget.
public struct BassManagementVerificationReport: Equatable, Sendable {
    public let points: [BassManagementVerificationPoint]
    public let overlapStartFrequencyHz: Double?
    public let overlapEndFrequencyHz: Double?
    public let crossoverFrequencyHz: Double
    public let crossoverCombinedDB: Double?
    public let crossoverPhaseDifferenceDegrees: Double?
    public let maximumCancellationDB: Double?
    public let minimumCombinedDB: Double?
    public let maximumCombinedDB: Double?
    public let isAvailable: Bool
    public let summary: String
    public let warnings: [String]

    public init(
        points: [BassManagementVerificationPoint],
        overlapStartFrequencyHz: Double?,
        overlapEndFrequencyHz: Double?,
        crossoverFrequencyHz: Double,
        crossoverCombinedDB: Double?,
        crossoverPhaseDifferenceDegrees: Double?,
        maximumCancellationDB: Double?,
        minimumCombinedDB: Double?,
        maximumCombinedDB: Double?,
        isAvailable: Bool,
        summary: String,
        warnings: [String]
    ) {
        self.points = points
        self.overlapStartFrequencyHz = overlapStartFrequencyHz
        self.overlapEndFrequencyHz = overlapEndFrequencyHz
        self.crossoverFrequencyHz = crossoverFrequencyHz
        self.crossoverCombinedDB = crossoverCombinedDB
        self.crossoverPhaseDifferenceDegrees = crossoverPhaseDifferenceDegrees
        self.maximumCancellationDB = maximumCancellationDB
        self.minimumCombinedDB = minimumCombinedDB
        self.maximumCombinedDB = maximumCombinedDB
        self.isAvailable = isAvailable
        self.summary = summary
        self.warnings = warnings
    }

    public static func unavailable(
        crossoverFrequencyHz: Double,
        summary: String,
        warning: String? = nil
    ) -> Self {
        .init(
            points: [],
            overlapStartFrequencyHz: nil,
            overlapEndFrequencyHz: nil,
            crossoverFrequencyHz: crossoverFrequencyHz,
            crossoverCombinedDB: nil,
            crossoverPhaseDifferenceDegrees: nil,
            maximumCancellationDB: nil,
            minimumCombinedDB: nil,
            maximumCombinedDB: nil,
            isAvailable: false,
            summary: summary,
            warnings: warning.map { [$0] } ?? []
        )
    }
}

/// Builds a phase-aware, offline summed-response report for the first
/// bass-management checkpoint. It deliberately does not create or install a
/// realtime filter. The measured responses may have different frequency
/// grids; interpolation is logarithmic in frequency and locally unwrapped in
/// phase.
public enum BassManagementVerifier {
    public static func analyze(
        configuration: BassManagementConfiguration,
        mainResponse: [CalibrationFrequencyPoint],
        subResponse: [CalibrationFrequencyPoint],
        frequenciesHz: [Double] = BassManagementDesigner.defaultFrequenciesHz
    ) -> BassManagementVerificationReport {
        let safe = configuration.normalized
        guard safe.enabled else {
            return .unavailable(
                crossoverFrequencyHz: safe.crossoverFrequencyHz,
                summary: L("低頻管理預覽目前未啟用。", "Bass Management preview is currently disabled."),
                warning: L("先啟用低頻管理預覽，才會計算主聲道與 physical SUB 的 summed response。", "Enable Bass Management preview first to calculate the summed response of the main speaker and physical SUB.")
            )
        }
        guard safe.redirectMainBassToSubwoofer else {
            return .unavailable(
                crossoverFrequencyHz: safe.crossoverFrequencyHz,
                summary: L("主聲道低頻尚未送入 physical SUB。", "Main-channel bass is not yet redirected to the physical SUB."),
                warning: L("目前只設定 LFE routing；這份報告需要開啟「主聲道低頻送入 SUB」。", "Only LFE routing is currently enabled; this report requires enabling \"Redirect main bass to SUB\".")
            )
        }

        let main = normalizedResponse(mainResponse)
        let sub = normalizedResponse(subResponse)
        guard main.count >= 2, sub.count >= 2 else {
            return .unavailable(
                crossoverFrequencyHz: safe.crossoverFrequencyHz,
                summary: L("主聲道與 SUB 都需要至少兩個有效頻率點。", "Both the main channel and SUB require at least two valid frequency points."),
                warning: L("請先完成兩個輸出的 raw ESS reanalysis，並選擇有 frequency response 的 session。", "Complete raw ESS reanalysis for both outputs and select sessions with a valid frequency response.")
            )
        }

        let overlapStart = max(main.first!.frequencyHz, sub.first!.frequencyHz)
        let overlapEnd = min(main.last!.frequencyHz, sub.last!.frequencyHz)
        guard overlapStart < overlapEnd else {
            return .unavailable(
                crossoverFrequencyHz: safe.crossoverFrequencyHz,
                summary: L("主聲道與 SUB 的量測頻率範圍沒有重疊。", "The measured frequency ranges of the main channel and SUB do not overlap."),
                warning: L("請使用同一位置、且涵蓋 crossover 頻率的兩份量測。", "Use two measurements from the same listening position that cover the crossover frequency.")
            )
        }

        let candidateFrequencies = frequenciesHz
            .filter { $0.isFinite && $0 > 0 && $0 >= overlapStart && $0 <= overlapEnd }
            .sorted()
        let points = candidateFrequencies.compactMap { frequency in
            makePoint(
                frequencyHz: frequency,
                configuration: safe,
                main: main,
                sub: sub
            )
        }
        guard !points.isEmpty else {
            return .unavailable(
                crossoverFrequencyHz: safe.crossoverFrequencyHz,
                summary: L("量測範圍涵蓋不足，無法建立 summed-response 網格。", "Insufficient measurement frequency coverage to build the summed-response grid."),
                warning: L("請確認兩份量測都涵蓋 crossover 附近的頻率。", "Verify that both measurements cover frequencies around the crossover.")
            )
        }

        let crossoverPoint = points.min {
            abs($0.frequencyHz - safe.crossoverFrequencyHz)
                < abs($1.frequencyHz - safe.crossoverFrequencyHz)
        }
        let overlapPoints = points.filter {
            $0.frequencyHz >= safe.crossoverFrequencyHz / sqrt(2)
                && $0.frequencyHz <= safe.crossoverFrequencyHz * sqrt(2)
        }
        let cancellation = overlapPoints.map { point in
            max(point.mainPathDB, point.subPathDB) - point.combinedDB
        }
        let warnings = makeWarnings(
            configuration: safe,
            crossoverPoint: crossoverPoint,
            maximumCancellationDB: cancellation.max()
        )
        let minimumCombined = points.map(\.combinedDB).min()
        let maximumCombined = points.map(\.combinedDB).max()
        let cancellationText: String
        if let maximumCancellation = cancellation.max() {
            cancellationText = String(
                format: L("最大重疊抵消 %.1f dB", "maximum overlap cancellation %.1f dB"),
                maximumCancellation
            )
        } else {
            cancellationText = L("重疊抵消未估計", "overlap cancellation not estimated")
        }
        let summary = L(
            "已完成離線 phase-aware summed response；\(cancellationText)。",
            "Offline phase-aware summed response computed; \(cancellationText)."
        )

        return .init(
            points: points,
            overlapStartFrequencyHz: overlapStart,
            overlapEndFrequencyHz: overlapEnd,
            crossoverFrequencyHz: safe.crossoverFrequencyHz,
            crossoverCombinedDB: crossoverPoint?.combinedDB,
            crossoverPhaseDifferenceDegrees: crossoverPoint?.phaseDifferenceDegrees,
            maximumCancellationDB: cancellation.max(),
            minimumCombinedDB: minimumCombined,
            maximumCombinedDB: maximumCombined,
            isAvailable: true,
            summary: summary,
            warnings: warnings
        )
    }

    private static func makePoint(
        frequencyHz: Double,
        configuration: BassManagementConfiguration,
        main: [CalibrationFrequencyPoint],
        sub: [CalibrationFrequencyPoint]
    ) -> BassManagementVerificationPoint? {
        guard let mainPoint = interpolate(main, at: frequencyHz),
              let subPoint = interpolate(sub, at: frequencyHz) else { return nil }

        let mainMeasured = complex(
            magnitudeDB: mainPoint.magnitudeDB,
            phaseDegrees: mainPoint.phaseDegrees
        )
        let subPhase = subPoint.phaseDegrees
            - 360 * frequencyHz * configuration.subDelayMilliseconds / 1_000
            + (configuration.subPolarityInverted ? 180 : 0)
        let subMeasured = complex(
            magnitudeDB: subPoint.magnitudeDB + configuration.subGainDB,
            phaseDegrees: subPhase
        )
        let mainFilter = crossoverFilter(
            frequencyHz: frequencyHz,
            crossoverHz: configuration.crossoverFrequencyHz,
            order: configuration.mainHighPassOrder,
            highPass: true
        )
        let subFilter = crossoverFilter(
            frequencyHz: frequencyHz,
            crossoverHz: configuration.crossoverFrequencyHz,
            order: configuration.subLowPassOrder,
            highPass: false
        )
        let mainPath = mainMeasured.multiplied(by: mainFilter)
        let subPath = subMeasured.multiplied(by: subFilter)
        let combined = mainPath.adding(subPath)
        guard mainPath.isFinite, subPath.isFinite, combined.isFinite else { return nil }

        return .init(
            frequencyHz: frequencyHz,
            measuredMainDB: mainPoint.magnitudeDB,
            measuredSubDB: subPoint.magnitudeDB,
            mainPathDB: decibels(mainPath.magnitude),
            subPathDB: decibels(subPath.magnitude),
            combinedDB: decibels(combined.magnitude),
            phaseDifferenceDegrees: wrapDegrees(subPath.phaseDegrees - mainPath.phaseDegrees)
        )
    }

    private static func makeWarnings(
        configuration: BassManagementConfiguration,
        crossoverPoint: BassManagementVerificationPoint?,
        maximumCancellationDB: Double?
    ) -> [String] {
        var warnings: [String] = []
        if configuration.mainHighPassOrder != configuration.subLowPassOrder {
            warnings.append(L("主聲道 HP 與 SUB LP 階數不同；這份報告只驗證目前設定，不代表互補。", "Main high-pass and SUB low-pass filter orders differ; this report validates the current configuration only and does not imply complementary summation."))
        }
        if configuration.mainHighPassOrder == .linkwitzRiley2,
           !configuration.subPolarityInverted {
            warnings.append(L("LR2 在 crossover 附近通常需要檢查極性；目前 SUB polarity 沒有反相。", "LR2 crossovers typically require checking polarity near the crossover; SUB polarity is currently not inverted."))
        }
        if crossoverPoint != nil,
           let maximumCancellationDB,
           maximumCancellationDB > 6 {
            warnings.append(String(
                format: L("crossover 重疊區可能有 %.1f dB 抵消；先檢查 delay、polarity 與量測位置。", "Potential %.1f dB cancellation in the crossover overlap region; check delay, polarity, and listening position first."),
                maximumCancellationDB
            ))
        }
        if let point = crossoverPoint,
           abs(point.phaseDifferenceDegrees) > 120 {
            warnings.append(String(
                format: L("crossover 附近主／SUB 路徑相位差 %.1f°，不建議直接接入即時播放。", "Main/SUB path phase difference near the crossover is %.1f°; direct engagement in realtime playback is not recommended."),
                point.phaseDifferenceDegrees
            ))
        }
        return warnings
    }

    private static func normalizedResponse(
        _ response: [CalibrationFrequencyPoint]
    ) -> [CalibrationFrequencyPoint] {
        var result: [CalibrationFrequencyPoint] = []
        var seen = Set<Double>()
        for point in response
            .filter({
                $0.frequencyHz.isFinite && $0.frequencyHz > 0
                    && $0.magnitudeDB.isFinite && $0.phaseDegrees.isFinite
            })
            .sorted(by: { $0.frequencyHz < $1.frequencyHz }) {
            guard seen.insert(point.frequencyHz).inserted else { continue }
            result.append(point)
        }
        return result
    }

    private static func interpolate(
        _ response: [CalibrationFrequencyPoint],
        at frequencyHz: Double
    ) -> CalibrationFrequencyPoint? {
        guard let first = response.first, let last = response.last,
              frequencyHz >= first.frequencyHz, frequencyHz <= last.frequencyHz else {
            return nil
        }
        if let exact = response.first(where: { $0.frequencyHz == frequencyHz }) {
            return exact
        }
        guard let upperIndex = response.firstIndex(where: { $0.frequencyHz > frequencyHz }),
              upperIndex > 0 else { return nil }
        let lower = response[upperIndex - 1]
        let upper = response[upperIndex]
        let denominator = log(upper.frequencyHz) - log(lower.frequencyHz)
        guard denominator.isFinite, denominator > 0 else { return nil }
        let fraction = (log(frequencyHz) - log(lower.frequencyHz)) / denominator
        let phaseDelta = wrapDegrees(upper.phaseDegrees - lower.phaseDegrees)
        return .init(
            frequencyHz: frequencyHz,
            magnitudeDB: lower.magnitudeDB
                + (upper.magnitudeDB - lower.magnitudeDB) * fraction,
            phaseDegrees: lower.phaseDegrees + phaseDelta * fraction
        )
    }

    private static func crossoverFilter(
        frequencyHz: Double,
        crossoverHz: Double,
        order: BassManagementCrossoverOrder,
        highPass: Bool
    ) -> ComplexValue {
        let ratio = max(1.0e-9, frequencyHz / max(1.0e-9, crossoverHz))
        let s = ComplexValue(real: 0, imaginary: ratio)
        if order == .linkwitzRiley2 {
            // LR2 is two identical first-order Butterworth sections. At Fc
            // each branch is -6 dB and the branches are 180 degrees apart;
            // this is why the report explicitly calls out polarity.
            let firstOrderDenominator = s.adding(.one)
            let denominator = firstOrderDenominator.multiplied(by: firstOrderDenominator)
            return highPass
                ? s.multiplied(by: s).divided(by: denominator)
                : ComplexValue.one.divided(by: denominator)
        }

        // LR4 is two cascaded second-order Butterworth sections.
        let denominator = s.multiplied(by: s)
            .adding(s.scaled(by: sqrt(2)))
            .adding(.one)
        let base = highPass
            ? s.multiplied(by: s).divided(by: denominator)
            : ComplexValue.one.divided(by: denominator)
        return base.multiplied(by: base)
    }

    private static func complex(magnitudeDB: Double, phaseDegrees: Double) -> ComplexValue {
        let magnitude = pow(10, magnitudeDB / 20)
        let angle = phaseDegrees * .pi / 180
        return .init(real: magnitude * cos(angle), imaginary: magnitude * sin(angle))
    }

    private static func decibels(_ magnitude: Double) -> Double {
        guard magnitude.isFinite, magnitude > 0 else { return -120 }
        return max(-120, 20 * log10(magnitude))
    }

    private static func wrapDegrees(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        var wrapped = value.truncatingRemainder(dividingBy: 360)
        if wrapped >= 180 { wrapped -= 360 }
        if wrapped < -180 { wrapped += 360 }
        return wrapped
    }
}

private struct ComplexValue: Equatable, Sendable {
    static let one = Self(real: 1, imaginary: 0)

    let real: Double
    let imaginary: Double

    var magnitude: Double { hypot(real, imaginary) }
    var phaseDegrees: Double { atan2(imaginary, real) * 180 / .pi }
    var isFinite: Bool { real.isFinite && imaginary.isFinite }

    func adding(_ other: Self) -> Self {
        .init(real: real + other.real, imaginary: imaginary + other.imaginary)
    }

    func multiplied(by other: Self) -> Self {
        .init(
            real: real * other.real - imaginary * other.imaginary,
            imaginary: real * other.imaginary + imaginary * other.real
        )
    }

    func scaled(by value: Double) -> Self {
        .init(real: real * value, imaginary: imaginary * value)
    }

    func divided(by other: Self) -> Self {
        let denominator = other.real * other.real + other.imaginary * other.imaginary
        guard denominator.isFinite, denominator > 1.0e-30 else {
            return .init(real: .nan, imaginary: .nan)
        }
        return .init(
            real: (real * other.real + imaginary * other.imaginary) / denominator,
            imaginary: (imaginary * other.real - real * other.imaginary) / denominator
        )
    }
}
