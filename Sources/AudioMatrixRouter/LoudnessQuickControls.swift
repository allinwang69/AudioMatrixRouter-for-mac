import AudioMatrixCore
import SwiftUI

/// Shared command surface; no per-view enable flag and no audio commands from body.
struct LoudnessQuickControls: View {
    @ObservedObject var store: RouterStore
    @ObservedObject private var runtimeUI: RouterRuntimeUIStore
    @Environment(\.appLanguage) private var appLanguage
    let compact: Bool

    init(store: RouterStore, compact: Bool = false) {
        self.store = store; self.compact = compact
        _runtimeUI = ObservedObject(wrappedValue: store.runtimeUI)
    }

    private var controlState: LoudnessQuickControlState {
        .resolve(configuration: store.loudnessRuntimeConfiguration, running: store.state.isRunning,
                 measuring: store.calibrationAudioActive, routedOutputCount: store.loudnessEnabledOutputCount,
                 phase: store.loudnessRuntimeApplyPhase, diagnostics: runtimeUI.loudnessDiagnostics,
                 afterCommandBlock: store.loudnessRuntimeCommandBlockCount)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            Toggle(isOn: Binding(get: { store.loudnessRuntimeConfiguration.enabled },
                                 set: { store.setLoudnessRuntimeEnabled($0) })) {
                Text(L("ISO 226 等響度：\(controlState.label)",
                       "ISO 226 Equal-Loudness: \(controlState.label)",
                       language: appLanguage))
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.switch)
            .disabled(!store.canToggleLoudnessRuntime)
            .help(L("開啟／旁路即時 ISO 226:2023 等響度補償。依 Router Master 更新；保留 FIR／SOS 路徑、參考 phon、補償上限及 LFE／SUB 模式。不切換 DRC FIR、Bass、Dolby 或 Master。量測／啟動期間暫時鎖定，量測音訊自動旁路。",
                    "Enable or bypass realtime ISO 226:2023 equal-loudness compensation. Tracks Router Master while keeping FIR/SOS backend, reference phon, boost ceilings, and LFE/SUB mode. Does not toggle DRC FIR, Bass Management, Dolby, or Master. Temporarily locked during measurement or startup; automatically bypassed for measurement audio.",
                    language: appLanguage))
            HStack {
                Text(L("路徑：\(store.loudnessRuntimeConfiguration.backend.shortTitle)",
                       "Backend: \(store.loudnessRuntimeConfiguration.backend.shortTitle)",
                       language: appLanguage))
                    .foregroundStyle(.secondary)
                if controlState.needsAttention {
                    Button(L("重試", "Retry", language: appLanguage)) { store.retryLoudnessRuntimeApply() }
                        .disabled(!store.canToggleLoudnessRuntime)
                }
            }.font(.caption)
            if !compact || controlState.needsAttention {
                Text(store.loudnessRuntimeStatus)
                    .font(.caption)
                    .foregroundStyle(controlState.needsAttention ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !compact {
                Text(L("關閉只旁路等響度，設定保留；開關狀態會與 macOS 選單列同步。切換可能改變低頻／高頻音量。",
                       "Turning off only bypasses equal-loudness while preserving settings; toggle state stays synced with the macOS menu bar. Toggling may change bass/treble loudness.",
                       language: appLanguage))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
