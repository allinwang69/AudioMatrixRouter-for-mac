import AudioMatrixCore
import SwiftUI

struct OutputTimingVisualizationView: View {
    var channel: CalibrationChannel
    var profileEnabled: Bool
    var outputIsRouted: Bool
    var sourceID: MeasurementSessionID?
    var sourceMatchesProfile: Bool
    var report: RawESSReanalysisReport?
    var repeatabilityPassed: Bool
    var sampleRate: Double
    var measurementActive: Bool
    var commonTimingApplied = false
    var commonTimingVerified = false
    @Environment(\.appLanguage) private var appLanguage
    @State private var showPhaseCurve = true

    private var enabled: Bool { profileEnabled && channel.isIncluded && !measurementActive }
    private var referenceHz: Double {
        channel.phaseReferenceFrequencyHz ?? (channel.role?.isLowFrequency == true ? 80 : 1_000)
    }

    var body: some View {
        GroupBox(L("Timing 可視化 · 證據與補償分開看",
                   "Timing Visualization · Evidence vs. Correction",
                   language: appLanguage)) {
            VStack(alignment: .leading, spacing: 10) {
                Label(statusText, systemImage: "exclamationmark.circle.fill")
                    .font(.interfaceCallout.weight(.semibold)).foregroundStyle(.orange)
                    .help(commonTimingApplied
                        ? L("共同參考證據來自上方獨立 Timing 流程，不是這份 DRC session。After 只驗證顯示的相對到達／可信極性或低頻交越相位，不認證全頻房間響應。",
                            "Common-reference evidence comes from the standalone Timing flow above, not this DRC session. After verifies only relative arrival, evidence-backed polarity, or low-frequency crossover phase—not full-band room response.",
                            language: appLanguage)
                        : L("0 ms／正常極性／All-pass 關閉是中性設定，不是校準成功。這份獨立 DRC ESS 不含固定共同喇叭參考；自動 Timing 請使用上方專用量測。",
                            "0 ms / Normal polarity / All-Pass Off is a neutral state, not a calibration PASS. This standalone DRC ESS lacks a fixed common speaker reference; use the dedicated Auto Timing measurement above.",
                            language: appLanguage))
                HStack(alignment: .top, spacing: 24) {
                    evidenceColumn
                    Divider()
                    settingsColumn
                }
                .fixedSize(horizontal: false, vertical: true)
                Text(commonTimingApplied
                    ? (commonTimingVerified
                        ? L("共同參考 After 的限定項目通過；下方仍是 DSP 理論曲線。",
                            "Common-reference After passed for evaluated items; the curve below remains a theoretical DSP plot.",
                            language: appLanguage)
                        : L("共同參考方案已寫入補償；仍待 After 聲學驗證。下方是 DSP 理論曲線。",
                            "Common-reference plan applied to corrections; still awaiting After acoustic verification. The curve below is a theoretical DSP plot.",
                            language: appLanguage))
                    : L("這份 DRC session 不含共同參考；自動 Timing 請使用上方獨立量測流程。仍可手動調整。",
                        "This DRC session has no common reference; use the standalone Timing flow above for auto-calibration. Manual adjustments remain available.",
                        language: appLanguage))
                    .font(.interfaceCaption).foregroundStyle(.orange)
                DisclosureGroup(L("目前補償的相位曲線（理論／穩態）",
                                  "Current Correction Phase Curve (Theoretical / Steady-State)",
                                  language: appLanguage),
                                isExpanded: $showPhaseCurve) {
                    TimingPhaseChart(points: OutputTimingVisualization.curve(
                        channel: channel, sampleRate: sampleRate), bypassed: !enabled,
                        delayMilliseconds: channel.delayMilliseconds)
                        .frame(height: 190)
                    HStack(spacing: 12) {
                        Text("Delay").foregroundStyle(.cyan)
                        Text("All-pass").foregroundStyle(.orange)
                        Text(L("合成（含 Polarity）", "Combined (incl. Polarity)", language: appLanguage)).foregroundStyle(.green)
                        if !enabled {
                            Text(L("播放旁路：0°", "Playback Bypassed: 0°", language: appLanguage))
                                .foregroundStyle(.secondary)
                        }
                    }.font(.interfaceCaption2)
                    if let point = OutputTimingVisualization.point(
                        channel: channel, frequencyHz: referenceHz, sampleRate: sampleRate) {
                        Text(String(format:
                            L("%.0f Hz：Delay %+.1f° · All-pass %+.1f° · 合成 %+.1f° · 分數延遲幅度 %+.3f dB",
                              "%.0f Hz: Delay %+.1f° · All-Pass %+.1f° · Combined %+.1f° · Frac. Delay Mag %+.3f dB",
                              language: appLanguage),
                            referenceHz, point.delayPhaseDegrees, point.allPassPhaseDegrees,
                            point.combinedPhaseDegrees, point.magnitudeDB))
                            .font(.interfaceCaption2.monospacedDigit())
                    }
                    Text(L("曲線只計算這一段 DSP，不含 FIR bank／喇叭／房間，也不是 After 實測；±180° 折返處斷線，快速繞圈的區域只畫採樣點。設定改變時，DSP 仍會平滑轉換。",
                           "Plot models this DSP stage only—excluding FIR bank, speaker, and room—and is not an After measurement. Traces break at ±180° wraps and show sample dots in fast-wrapping regions. Live DSP transitions smoothly when settings change.",
                           language: appLanguage))
                        .font(.interfaceCaption2).foregroundStyle(.secondary)
                }
                .help(L("對應 realtime 的整數＋線性分數延遲、極性乘 −1、first-order all-pass。理論曲線能看出設定的影響，不能代替共同參考的聲學驗證。",
                        "Models the realtime integer + linear fractional delay, ×−1 polarity inversion, and first-order all-pass filter. Shows setting effects theoretically but cannot replace common-reference acoustic verification.",
                        language: appLanguage))
            }.padding(8)
        }
    }

    private var statusText: String {
        if commonTimingApplied {
            return commonTimingVerified
                ? L("共同參考 After 限定項目通過（非全頻相位認證）",
                    "Common-reference After passed for evaluated items (not full-band phase certification)",
                    language: appLanguage)
                : L("共同參考 Timing 方案已套用；尚未驗收聲學對齊",
                    "Common-reference Timing plan applied; acoustic alignment not yet verified",
                    language: appLanguage)
        }
        if OutputTimingVisualization.isNeutral(channel) {
            return channel.timingCorrectionResetAt == nil
                ? L("目前是中性補償；尚未驗證聲學對齊",
                    "Currently neutral corrections; acoustic alignment not yet verified",
                    language: appLanguage)
                : L("已清除舊補償；尚未自動校準 Delay／Polarity／Phase",
                    "Previous corrections cleared; Delay / Polarity / Phase not auto-calibrated yet",
                    language: appLanguage)
        }
        return L("目前有手動／保留補償；共用 DRC 量測未證明這些設定正確",
                 "Manual or retained corrections active; shared DRC sweeps do not validate these settings",
                 language: appLanguage)
    }

    private var evidenceColumn: some View {
        let sessionText = sourceID.map { String($0.rawValue.prefix(8)) }
            ?? L("未連結", "Not linked", language: appLanguage)
        return VStack(alignment: .leading, spacing: 5) {
            Text(L("量測證據", "Measurement Evidence", language: appLanguage)).font(.interfaceCaption.weight(.semibold))
            Text(L("Session：\(sessionText)", "Session: \(sessionText)", language: appLanguage))
            if let report {
                Text(String(format: L("錄音 arrival：%.3f ms", "Capture arrival: %.3f ms", language: appLanguage),
                            report.arrivalMilliseconds))
                if let normalized = report.transportNormalizedArrivalMilliseconds {
                    Text(String(format: L("Pilot 正規化：%.3f ms（單聲道）",
                                          "Pilot-normalized: %.3f ms (single-channel)",
                                          language: appLanguage),
                                normalized))
                }
                let signText = report.repeatabilityImpulsePositive ? "+" : "−"
                Text(L("Impulse 符號：\(signText)（非反轉建議）",
                       "Impulse sign: \(signText) (not an inversion recommendation)",
                       language: appLanguage))
                Text(repeatabilityPassed && sourceMatchesProfile
                    ? L("時鐘／單聲道重複性通過", "Clock / single-channel repeatability passed", language: appLanguage)
                    : L("品質未通過／尚待檢查／Profile 不符", "Quality failed / pending check / Profile mismatch", language: appLanguage))
            } else {
                Text(L("尚無此來源的重分析證據", "No reanalysis evidence for this source yet", language: appLanguage))
            }
            Text(commonTimingApplied
                ? L("共同時間參考：另見上方已套用 Timing 方案", "Common time reference: see applied Timing plan above", language: appLanguage)
                : L("此 DRC session 共同時間參考：未記錄", "Common time reference in this DRC session: not recorded", language: appLanguage))
        }
        .font(.interfaceCaption2).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(L("Arrival 含錄音路徑與聲學傳播。Pilot 正規化可用於同一聲道的重複性，但獨立聲道不能直接相減。Impulse 正負受頻帶、反射和峰值選取影響，不直接等於應反轉極性。",
                "Arrival includes capture latency and acoustic propagation. Pilot normalization verifies same-channel repeatability but cannot be subtracted across independent channels. Impulse sign depends on bandwidth, reflections, and peak picking—it does not directly mean polarity should be inverted.",
                language: appLanguage))
    }

    private var settingsColumn: some View {
        let polarityValue = channel.invertPolarity
            ? L("反轉 180°", "Inverted 180°", language: appLanguage)
            : L("正常", "Normal", language: appLanguage)
        return VStack(alignment: .leading, spacing: 5) {
            Text(L("目前配置的補償（不是 arrival）", "Configured Corrections (Not Arrival)", language: appLanguage))
                .font(.interfaceCaption.weight(.semibold))
            Text(String(format: L("Delay：%.2f ms", "Delay: %.2f ms", language: appLanguage), channel.delayMilliseconds))
            Text(L("Polarity：\(polarityValue)", "Polarity: \(polarityValue)", language: appLanguage))
            Text(channel.phaseAlignmentEnabled == true
                ? String(format: L("All-pass：%.1f° @ %.0f Hz", "All-Pass: %.1f° @ %.0f Hz", language: appLanguage),
                         channel.phaseLagDegrees ?? 0, referenceHz)
                : L("All-pass：關閉", "All-Pass: Off", language: appLanguage))
            Text(measurementActive
                ? L("量測期間：補償暫時旁路", "During measurement: corrections temporarily bypassed", language: appLanguage)
                : enabled
                    ? L("播放配置：Profile 啟用／納入校準", "Playback state: Profile enabled / channel included", language: appLanguage)
                    : L("Profile 未啟用／未納入：補償旁路", "Profile disabled or channel excluded: corrections bypassed", language: appLanguage))
            if !outputIsRouted {
                Text(L("Matrix 目前無 routing；不代表補償值被清除",
                       "No active Matrix routing; correction values are still preserved",
                       language: appLanguage))
            }
            if let resetAt = channel.timingCorrectionResetAt {
                let resetText = resetAt.formatted(date: .abbreviated, time: .shortened)
                Text(L("上次清除：\(resetText)", "Last cleared: \(resetText)", language: appLanguage))
            }
        }
        .font(.interfaceCaption2).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TimingPhaseChart: View {
    var points: [OutputTimingVisualization.Point]
    var bypassed: Bool
    var delayMilliseconds: Double
    @Environment(\.appLanguage) private var appLanguage

    var body: some View {
        Canvas { context, size in
            guard let first = points.first, let last = points.last else { return }
            let plot = CGRect(x: 38, y: 8, width: max(1, size.width - 48), height: max(1, size.height - 34))
            func x(_ frequency: Double) -> CGFloat {
                plot.minX + plot.width * log(frequency / first.frequencyHz)
                    / log(last.frequencyHz / first.frequencyHz)
            }
            func y(_ degrees: Double) -> CGFloat { plot.midY - plot.height * degrees / 360 }
            for value in [-180.0, -90, 0, 90, 180] {
                var line = Path()
                line.move(to: .init(x: plot.minX, y: y(value)))
                line.addLine(to: .init(x: plot.maxX, y: y(value)))
                context.stroke(line, with: .color(.secondary.opacity(0.2)), lineWidth: 1)
                context.draw(Text("\(Int(value))°").font(.interfaceCaption2).foregroundColor(.secondary),
                             at: .init(x: plot.minX - 4, y: y(value)), anchor: .trailing)
            }
            for frequency in [20.0, 80, 200, 1_000, 5_000, 20_000] where frequency <= last.frequencyHz {
                context.draw(Text(frequency >= 1_000 ? "\(Int(frequency / 1_000))k" : "\(Int(frequency))")
                    .font(.interfaceCaption2).foregroundColor(.secondary),
                    at: .init(x: x(frequency), y: plot.maxY + 12))
            }
            func trace(_ keyPath: KeyPath<OutputTimingVisualization.Point, Double>, color: Color) {
                var path = Path()
                var previous: Double?
                var previousFrequency: Double?
                for point in points {
                    let phase = point[keyPath: keyPath]
                    let position = CGPoint(x: x(point.frequencyHz), y: y(phase))
                    let rapidDelayWrap = keyPath != \.allPassPhaseDegrees
                        && previousFrequency.map {
                            360 * delayMilliseconds / 1_000 * (point.frequencyHz - $0) > 90
                        } == true
                    if let previous, abs(previous - phase) < 180, !rapidDelayWrap { path.addLine(to: position) }
                    else { path.move(to: position) }
                    if rapidDelayWrap {
                        context.fill(Path(ellipseIn: .init(x: position.x - 1, y: position.y - 1,
                                                         width: 2, height: 2)), with: .color(color))
                    }
                    previous = phase
                    previousFrequency = point.frequencyHz
                }
                context.stroke(path, with: .color(color), lineWidth: 1.8)
            }
            trace(\.delayPhaseDegrees, color: .cyan)
            trace(\.allPassPhaseDegrees, color: .orange)
            trace(\.combinedPhaseDegrees, color: .green)
            if bypassed {
                var line = Path()
                line.move(to: .init(x: plot.minX, y: plot.midY))
                line.addLine(to: .init(x: plot.maxX, y: plot.midY))
                context.stroke(line, with: .color(.secondary), style: .init(lineWidth: 2, dash: [5, 3]))
            }
        }
        .accessibilityLabel(L("理論相位曲線：Delay、All-pass 和含 Polarity 的合成；不代表聲學校準通過",
                              "Theoretical phase plot: Delay, All-Pass, and Combined with Polarity; does not represent acoustic calibration PASS",
                              language: appLanguage))
    }
}
