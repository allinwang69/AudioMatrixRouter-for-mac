import AudioMatrixCore
import SwiftUI

/// Shared-setting editor; turning off preserves the configured attenuation.
struct SubAttenuationControl: View {
    @Environment(\.appLanguage) private var appLanguage
    @Binding var enabled: Bool
    @Binding var decibels: Double
    var controlsDisabled = false
    @State private var draft = ""
    @State private var invalid = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(
                enabled
                    ? L("LFE／SUB 額外衰減：開", "Extra LFE/SUB Attenuation: On", language: appLanguage)
                    : L("LFE／SUB 額外衰減：關", "Extra LFE/SUB Attenuation: Off", language: appLanguage),
                isOn: $enabled
            )
                .toggleStyle(.switch)
            HStack {
                TextField(L("−48～0", "−48 to 0", language: appLanguage), text: $draft)
                    .textFieldStyle(.roundedBorder).frame(width: 76)
                    .focused($editing).onSubmit { commit() }
                    .accessibilityLabel(L("LFE／SUB 衰減 dB", "LFE/SUB Attenuation dB", language: appLanguage))
                Text("dB")
                Stepper(L("調整 SUB 衰減", "Adjust SUB Attenuation", language: appLanguage), value: Binding(
                    get: { decibels },
                    set: { decibels = $0; synchronize() }
                ), in: -48...0, step: 1).labelsHidden()
                Spacer(minLength: 0)
            }
            if invalid {
                Text(L("請輸入 −48～0 dB 的數值。", "Enter a value between −48 and 0 dB.", language: appLanguage))
                    .font(.caption).foregroundStyle(.orange)
            } else {
                Text(enabled
                    ? L("套用於 LFE／SUB；不改 Master。", "Applied to LFE/SUB; does not change Master.", language: appLanguage)
                    : L("已停用；數值保留，可先調整再開啟。", "Disabled; value is preserved so you can adjust it before enabling.", language: appLanguage))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(controlsDisabled)
        .help(L("輸入數值後按 Return 或離開輸入格套用；上下按鈕每次 1 dB。關閉保留數值，重新開啟才恢復額外衰減。範圍 −48～0 dB，只作用於已指派的 LFE／SUB。", "Press Return or leave the field to apply; stepper buttons adjust in 1 dB steps. Turning off preserves the value and restores extra attenuation when re-enabled. Range −48 to 0 dB; applies only to assigned LFE/SUB channels.", language: appLanguage))
        .onAppear { synchronize() }
        .onChange(of: decibels) { _, _ in if !editing { synchronize() } }
        .onChange(of: editing) { _, focused in if !focused { commit() } }
    }

    private func synchronize() { draft = String(format: "%.1f", decibels); invalid = false }
    private func commit() {
        guard !controlsDisabled else { synchronize(); return }
        guard let value = Double(draft.trimmingCharacters(in: .whitespacesAndNewlines)),
              value.isFinite, (-48...0).contains(value) else { invalid = true; return }
        decibels = value
        synchronize()
    }
}
