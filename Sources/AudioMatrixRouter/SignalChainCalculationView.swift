import SwiftUI

struct SignalChainProcessPath: Identifiable {
    let id: String
    let input: String
    let operation: String
    let output: String
}

struct SignalChainCalculation {
    let paths: [SignalChainProcessPath]
    let formula: String
    let result: String
    let note: String
}

/// Three-column input → processing → output view, with real arrow connectors.
/// Narrow windows stack the same nodes vertically without shrinking text.
struct SignalChainCalculationView: View {
    let calculation: SignalChainCalculation
    @Environment(\.audioFlowScale) private var scale
    @Environment(\.locale) private var locale

    private func L(_ zh: String, _ en: String) -> String {
        locale.identifier.hasPrefix("en") ? en : zh
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(calculation.paths) { path in
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 10) {
                        node(L("輸入", "Input"), path.input, .blue).frame(minWidth: 170 * scale)
                        arrow("arrow.right")
                        node(L("如何處理", "Processing"), path.operation, .purple).frame(minWidth: 250 * scale)
                        arrow("arrow.right")
                        node(L("送往／結果", "Output / Result"), path.output, .teal).frame(minWidth: 170 * scale)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        node(L("輸入", "Input"), path.input, .blue)
                        arrow("arrow.down")
                        node(L("如何處理", "Processing"), path.operation, .purple)
                        arrow("arrow.down")
                        node(L("送往／結果", "Output / Result"), path.output, .teal)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Label(L("共同計算", "Combined Calculation"), systemImage: "function").flowFont(16, weight: .semibold)
                Text(calculation.formula).flowFont(16, monospaced: true)
                Text(calculation.result).flowFont(16, weight: .semibold)
                Text(calculation.note).flowFont(14).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func node(_ label: String, _ text: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).flowFont(14, weight: .semibold).foregroundStyle(color)
            Text(text).flowFont(16).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(color.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(color.opacity(0.25)))
        .accessibilityElement(children: .combine)
    }

    private func arrow(_ name: String) -> some View {
        Image(systemName: name).flowFont(20, weight: .bold).foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}
