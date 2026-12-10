import SwiftUI

struct AutomaticCalibrationFlowNote: View {
    @Environment(\.locale) private var locale

    private func L(_ zh: String, _ en: String) -> String {
        locale.identifier.hasPrefix("en") ? en : zh
    }

    var body: some View {
        Text(L(
            "自動校準在工作台量測 C／LFE，驗證候選 FIR 後將電平寫入 Final gain。Timing 與 Bass 合流各有獨立的 After 證據。MCP 沿用同一工作台與播放檢查；呼叫參數、工作進度及證據在 MCP 頁與 LAN 同步顯示，發聲遵守本輪上限。",
            "Automatic calibration measures C/LFE in the Workbench, verifies candidate FIR filters, and writes the aligned level into Final gain. Timing and Bass summation each keep separate After evidence. MCP shares the same Workbench and playback checks; call parameters, job progress, and evidence sync between the MCP page and LAN, respecting the session drive ceiling."
        ))
        .flowFont(14).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Presentation data only. No timers, audio commands, coefficient scans or
/// controller getters in the renderer. Stable IDs retain expansion state.
struct SignalChainBlock: Identifiable {
    enum Tone { case active, bypass, pending, warning, information }
    let id: String
    let title: String
    let symbol: String
    let state: String
    let value: String
    let explanation: String
    var tone: Tone = .information
    var color: Color {
        switch tone {
        case .active: return .green
        case .bypass: return .secondary
        case .pending: return .blue
        case .warning: return .orange
        case .information: return .cyan
        }
    }
}

struct SignalChainSection: Identifiable {
    let id: String
    let title: String
    let connection: String
    let blocks: [SignalChainBlock]
    var observation: String? = nil
    var calculation: SignalChainCalculation? = nil
}

struct SignalChainPeak: Identifiable {
    let id: String
    let title: String
    let decibels: Double?
}

struct SignalChainPeakStrip: View {
    let peaks: [SignalChainPeak]
    @Environment(\.audioFlowScale) private var scale
    @Environment(\.locale) private var locale

    private func L(_ zh: String, _ en: String) -> String {
        locale.identifier.hasPrefix("en") ? en : zh
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220 * scale), spacing: 12)], alignment: .leading, spacing: 12) {
            ForEach(peaks) { peak in
                VStack(alignment: .leading, spacing: 5) {
                    Text(peak.title).flowFont(14, weight: .semibold)
                    Text(label(peak.decibels)).flowFont(20, weight: .semibold, monospaced: true)
                        .foregroundStyle((peak.decibels ?? -.infinity) > 0 ? Color.orange : Color.primary)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule().fill((peak.decibels ?? -.infinity) > 0 ? Color.orange : Color.cyan)
                                .frame(width: geometry.size.width * fraction(peak.decibels))
                        }
                    }.frame(height: 5)
                }
                .padding(10).background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .combine)
            }
        }
        .help(L(
            "所選輸出最近一次 UI 診斷視窗的 sample peak；柱長為 −90 至 0 dBFS，超過 0 以橘色顯示實際數字。不是 RMS、LUFS、SPL 或 true peak。不同 tap 的視窗極值不保證來自同一個 sample，不能相減當作濾波增益。",
            "Sample peak of the selected output from the latest UI diagnostic window; bar spans −90 to 0 dBFS and turns orange above 0 with the exact value. Not RMS, LUFS, SPL, or true peak. Window peaks across different taps do not necessarily come from the same sample and cannot be subtracted as filter gain."
        ))
    }

    private func fraction(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 0 }
        return min(1, max(0, (value + 90) / 90))
    }
    private func label(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value == -.infinity { return "−∞ dBFS" }
        return value.isFinite ? String(format: "%.1f dBFS", value) : L("非有限值", "Non-Finite")
    }
}

struct SignalChainDiagram: View {
    let sections: [SignalChainSection]
    var showExplanations = false
    @Environment(\.audioFlowScale) private var scale
    @Environment(\.locale) private var locale

    private func L(_ zh: String, _ en: String) -> String {
        locale.identifier.hasPrefix("en") ? en : zh
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                if index > 0 {
                    Label(L("訊號繼續向下", "Signal continues downward"), systemImage: "arrow.down")
                        .flowFont(14).foregroundStyle(.secondary)
                        .padding(.leading, 18).padding(.vertical, 8)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        Text(String(format: "%02d", index + 1))
                            .flowFont(20, weight: .bold).monospacedDigit()
                            .padding(7).background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(section.title).flowFont(18, weight: .semibold)
                            Text(section.connection).flowFont(16).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let calculation = section.calculation {
                        SignalChainCalculationView(calculation: calculation)
                    }
                    // Wrapping columns keep every block reachable on narrower
                    // windows; no horizontal pan or fixed-height clipping.
                    if section.calculation == nil || showExplanations {
                        blocks(section)
                    } else {
                        DisclosureGroup(L("詳細狀態與參數（\(section.blocks.count) 個功能區塊）",
                                          "Detailed Status & Parameters (\(section.blocks.count) Blocks)")) {
                            blocks(section).padding(.top, 10)
                        }.flowFont(16, weight: .semibold)
                    }
                    if let observation = section.observation {
                        Label(observation, systemImage: "waveform.path")
                            .flowFont(14, monospaced: true).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func blocks(_ section: SignalChainSection) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320 * scale), spacing: 12)], alignment: .leading, spacing: 12) {
            ForEach(section.blocks) { block in
                SignalChainBlockView(block: block, showExplanation: showExplanations)
            }
        }
    }
}

struct SignalChainBlockView: View {
    let block: SignalChainBlock
    let showExplanation: Bool
    @Environment(\.locale) private var locale
    @State private var expanded = false

    private func L(_ zh: String, _ en: String) -> String {
        locale.identifier.hasPrefix("en") ? en : zh
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(block.title, systemImage: block.symbol).flowFont(17, weight: .bold)
            Label(block.state, systemImage: statusSymbol)
                .flowFont(14, weight: .semibold).foregroundStyle(block.color)
            Text(block.value).flowFont(16).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if showExplanation {
                explanation
            } else {
                DisclosureGroup(L("功能與判讀", "Behavior & Interpretation"), isExpanded: $expanded) { explanation }
                    .flowFont(14).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(block.color.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(block.color.opacity(0.22)))
        .help(block.explanation)
        .accessibilityElement(children: .contain)
    }

    private var explanation: some View {
        Text(block.explanation).flowFont(14).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    private var statusSymbol: String {
        switch block.tone {
        case .active: return "checkmark.circle.fill"
        case .bypass: return "minus.circle"
        case .pending: return "clock"
        case .warning: return "exclamationmark.triangle.fill"
        case .information: return "info.circle"
        }
    }
}
