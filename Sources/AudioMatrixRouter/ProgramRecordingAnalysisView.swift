import AudioMatrixCore
import SwiftUI

struct ProgramRecordingAnalysisView: View {
    @Environment(\.appLanguage) private var appLanguage
    let analysis: ProgramRecordingAnalysis
    var outputNames: [Int: String] = [:]
    @State private var selectedID = ""
    private var outputs: [ProgramTrackAnalysis] { analysis.tracks.filter { $0.kind == "amr-output" } }
    private var selected: ProgramTrackAnalysis? { outputs.first { $0.id == selectedID } ?? outputs.first }
    private var microphone: ProgramTrackAnalysis? {
        analysis.tracks.first { $0.id == "microphone-corrected" } ?? analysis.tracks.first { $0.id == "microphone-raw" }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("基本頻譜分析", "Basic Spectrum Analysis", language: appLanguage)).font(.interfaceHeadline)
            Picker(L("對照數位輸出", "Compare Digital Output", language: appLanguage), selection: Binding(get: { selected?.id ?? "" }, set: { selectedID = $0 })) {
                ForEach(outputs) { track in Text(name(track)).tag(track.id) }
            }
            Text(L("形狀對照：兩條曲線各自以 50–1000 Hz 能量歸零。麥克風包含所有正在發聲的喇叭；這不是單一喇叭傳遞函數或 SPL 校準。", "Shape comparison: each curve is normalized to 0 dB across 50–1000 Hz. The microphone captures all active speakers; this is not a single-speaker transfer function or SPL calibration.", language: appLanguage))
                .font(.interfaceCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let selected, let microphone {
                ProgramSpectrumPlot(digital: selected.bands, microphone: microphone.bands)
                    .frame(height: 280)
                    .accessibilityLabel(L("青色數位輸出與橙色麥克風的正規化三分之一倍頻程頻譜", "Normalized 1/3-octave spectrum of cyan digital output and orange microphone", language: appLanguage))
                Text(microphone.id == "microphone-corrected"
                    ? L("青色：\(name(selected))　橙色：麥克風（已套用頻率校正）", "Cyan: \(name(selected))  Orange: Microphone (frequency-corrected)", language: appLanguage)
                    : L("青色：\(name(selected))　橙色：麥克風原始", "Cyan: \(name(selected))  Orange: Microphone (raw)", language: appLanguage))
                    .font(.interfaceCaption).fixedSize(horizontal: false, vertical: true)
                Text(L("整段峰值：數位 \(db(selected.peakDBFS)) dBFS · 麥克風 \(db(microphone.peakDBFS)) dBFS。各自增益基準不同，不能直接相減當作音壓差。", "Full-take peak: Digital \(db(selected.peakDBFS)) dBFS · Microphone \(db(microphone.peakDBFS)) dBFS. Each track has a different gain reference; do not subtract them as an SPL difference.", language: appLanguage))
                    .font(.interfaceCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                DisclosureGroup(L("每頻帶數值（形狀差不是絕對增益）", "Per-Band Values (Shape Delta Is Not Absolute Gain)", language: appLanguage)) {
                    Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 5) {
                        GridRow {
                            Text("Hz")
                            Text(L("數位 dB", "Digital dB", language: appLanguage))
                            Text(L("麥克風 dB", "Mic dB", language: appLanguage))
                            Text(L("形狀差", "Shape Δ", language: appLanguage))
                        }.bold()
                        ForEach(selected.bands) { band in
                            let mic = microphone.bands.first { $0.frequencyHz == band.frequencyHz }
                            GridRow {
                                Text(band.frequencyHz, format: .number)
                                Text(db(band.normalizedDB)); Text(db(mic?.normalizedDB))
                                Text(db(band.normalizedDB.flatMap { d in mic?.normalizedDB.map { $0 - d } }))
                            }
                        }
                    }.font(.interfaceCaption.monospacedDigit())
                }
            }
            if let seconds = analysis.commonTimeWindowSeconds {
                Text(String(
                    format: L("使用裝置時戳的共同時段：%.2f 秒；聲傳播延遲尚未移除。", "Common window from device timestamps: %.2f s; acoustic propagation delay not removed.", language: appLanguage),
                    seconds
                ))
                    .font(.interfaceCaption).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L("無可靠共同時段，顯示各自錄音範圍的頻譜。", "No reliable common time window; displaying spectra over each track's full range.", language: appLanguage)).font(.interfaceCaption).foregroundStyle(.orange)
            }
            DisclosureGroup(L("品質、時鐘與判讀限制（\(analysis.warnings.count) 項）", "Quality, Clock & Interpretation Limits (\(analysis.warnings.count))", language: appLanguage)) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(analysis.warnings.enumerated()), id: \.offset) { _, warning in
                        Text(warning).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(L("輸出時鐘估計 \(db(analysis.outputClock.apparentDriftPPM)) ppm；麥克風 \(db(analysis.microphoneClock.apparentDriftPPM)) ppm。裝置時戳、丟幀與時鐘會共同影響此值，不能單獨當作時鐘校準。", "Estimated output clock drift \(db(analysis.outputClock.apparentDriftPPM)) ppm; microphone \(db(analysis.microphoneClock.apparentDriftPPM)) ppm. Device timestamps, dropped frames, and clocks all affect this estimate; do not use it alone as clock calibration.", language: appLanguage))
                        .fixedSize(horizontal: false, vertical: true)
                }.font(.interfaceCaption)
            }
        }
    }
    private func name(_ track: ProgramTrackAnalysis) -> String {
        guard let output = track.logicalOutput else { return track.id }
        return outputNames[output] ?? "OUT \(output + 1)"
    }
    private func db(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "—" }
}

private struct ProgramSpectrumPlot: View {
    let digital: [ProgramSpectrumBand]
    let microphone: [ProgramSpectrumBand]
    var body: some View {
        Canvas { context, size in
            let left = 43.0, right = max(left + 1, size.width - 18), top = 16.0, bottom = max(top + 1, size.height - 28)
            let values = (digital + microphone).compactMap(\.normalizedDB).filter(\.isFinite)
            let floorDB = max(-100, min(-50, floor((values.min() ?? -50) / 10) * 10))
            let ceilingDB = max(10, ceil((values.max() ?? 10) / 10) * 10)
            func x(_ hz: Double) -> Double { left + log10(hz / 20) / 3 * (right - left) }
            func y(_ db: Double) -> Double { bottom - (min(ceilingDB, max(floorDB, db)) - floorDB) / (ceilingDB - floorDB) * (bottom - top) }
            for db in stride(from: floorDB, through: ceilingDB, by: 10) {
                var line = Path(); line.move(to: .init(x: left, y: y(db))); line.addLine(to: .init(x: right, y: y(db)))
                context.stroke(line, with: .color(.secondary.opacity(0.2)))
                context.draw(Text("\(Int(db))").font(.interfaceCaption).foregroundColor(.secondary), at: .init(x: left - 8, y: y(db)), anchor: .trailing)
            }
            for hz in [20.0, 80, 200, 1000, 5000, 20000] {
                context.draw(Text(hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))").font(.interfaceCaption).foregroundColor(.secondary), at: .init(x: x(hz), y: bottom + 17))
            }
            for (bands, color) in [(digital, Color.cyan), (microphone, Color.orange)] {
                var line = Path(); var connected = false
                for band in bands {
                    guard let value = band.normalizedDB, value.isFinite else { connected = false; continue }
                    let point = CGPoint(x: x(band.frequencyHz), y: y(value))
                    if connected { line.addLine(to: point) } else { line.move(to: point); connected = true }
                }
                context.stroke(line, with: .color(color), lineWidth: 2)
            }
        }.background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
    }
}
