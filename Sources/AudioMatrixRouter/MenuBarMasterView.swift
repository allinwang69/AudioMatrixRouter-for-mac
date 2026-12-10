import SwiftUI
import AudioMatrixCore

struct MenuBarMasterView: View {
    @ObservedObject var store: RouterStore
    @ObservedObject private var masterControl: RouterMasterControlState
    @ObservedObject private var runtimeUI: RouterRuntimeUIStore
    @Environment(\.appLanguage) private var appLanguage
    @State private var previewDB: Double
    @State private var isEditing = false

    init(store: RouterStore) {
        self.store = store
        _masterControl = ObservedObject(wrappedValue: store.masterControl)
        _runtimeUI = ObservedObject(wrappedValue: store.runtimeUI)
        _previewDB = State(initialValue: store.masterAttenuationDB)
    }

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle()
                    .fill(store.state.isRunning ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                Text(store.state.label)
                    .font(.caption)
                    .lineLimit(1)
            }
            Text("Router Master")
                .font(.headline)
            HStack {
                Slider(
                    value: Binding(
                        get: { previewDB },
                        set: { value in
                            store.setMasterAttenuationDB(value)
                            previewDB = store.masterAttenuationDB
                        }
                    ),
                    in: -48...store.masterUpperLimitDB,
                    step: 1,
                    onEditingChanged: { editing in
                        if editing {
                            previewDB = store.masterAttenuationDB
                            isEditing = true
                            store.beginMasterControlEditing()
                        } else {
                            isEditing = false
                            store.endMasterControlEditing()
                            previewDB = store.masterAttenuationDB
                        }
                    }
                )
                VStack(alignment: .trailing, spacing: 1) {
                    Text(String(format: L("有效 %+.1f dB", "Eff. %+.1f dB", language: appLanguage), previewEffectiveMasterDB))
                        .monospacedDigit()
                    if abs(store.firHeadroomAttenuationDB) > 0.01 {
                        Text(String(format: "user %+.1f", previewDB))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 96, alignment: .trailing)
            }
            .disabled(store.calibrationAudioActive)
            HStack {
                Button("−6 dB") {
                    store.setAndCommitMasterAttenuationDB(max(-48, store.masterAttenuationDB - 6))
                }
                Button("+6 dB") {
                    store.setAndCommitMasterAttenuationDB(min(store.masterUpperLimitDB, store.masterAttenuationDB + 6))
                }
                Spacer()
            }
            .disabled(store.calibrationAudioActive)
            Divider()
            RoutingProfileQuickControl(
                profiles: store.matrixRoutingProfileLibrary.profiles.map { .init(id: $0.id, name: $0.name) },
                selectedID: $store.selectedMatrixRoutingProfileID,
                appliedID: store.matrixRoutingAppliedProfileID,
                disabled: store.calibrationAudioActive || store.state == .starting || store.matrixRoutingProfileLoadFailed,
                status: store.matrixRoutingProfileStatus,
                apply: { _ = store.applyMatrixRoutingProfile(id: $0) })
            Divider()
            SubAttenuationControl(
                enabled: Binding(get: { store.lowFrequencySafetyEnabled }, set: { store.setLowFrequencySafetyEnabled($0) }),
                decibels: Binding(get: { store.lowFrequencySafetyAttenuationDB }, set: { store.setLowFrequencySafetyAttenuationDB($0) }),
                controlsDisabled: store.calibrationAudioActive || store.state == .starting)
            Divider()
            LoudnessQuickControls(store: store, compact: true)
            Divider()
            Toggle(isOn: Binding(
                get: { store.bassManagementSettings.enabled },
                set: { store.setBassManagementEnabled($0) }
            )) {
                Text(L("Bass Management：\(store.bassManagementQuickStateLabel)",
                       "Bass Management: \(store.bassManagementQuickStateLabel)",
                       language: appLanguage))
                    .font(.callout.weight(.semibold))
            }
            .toggleStyle(.switch)
            .disabled(!canQuickToggleBass
                || (!store.bassManagementSettings.enabled && store.bassManagementSettings.subEndpoint == nil))
            .help(L("只開關已保存的 Bass Management，不清除分頻點、主聲道或 SUB 設定。播放中切換會短暫停止並重建 Router，保留目前 FIR 濕／乾；校準或 FIR A/B 過渡中不能切換。",
                    "Toggles saved Bass Management without clearing crossovers, mains, or SUB settings. Switching during playback briefly restarts the Router while preserving current FIR Wet/Dry; unavailable during calibration or FIR A/B transitions.",
                    language: appLanguage))
            if store.bassManagementSettings.subEndpoint == nil {
                Text(L("先到 Calibration → 低頻管理選擇 SUB 與分頻設定。",
                       "Configure SUB and crossovers first in Calibration → Bass Management.",
                       language: appLanguage))
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Text(store.bassManagementStatus)
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle(L("Bass 比較音量對齊", "Bass Comparison Level Match", language: appLanguage), isOn: Binding(
                get: { store.bassManagementSettings.comparisonLevelMatch },
                set: { store.setBassComparisonLevelMatch($0) }
            )).toggleStyle(.checkbox)
                .disabled(!canQuickToggleBass || store.bassManagementSettings.subEndpoint == nil)
                .help(L("關閉分頻時沿用保存的 headroom 策略，保持比較音量參考。喇叭與房間響應仍會影響聽感。",
                        "Retains the saved headroom policy when crossovers are bypassed for level-matched A/B comparison. Speaker and room acoustics still affect perceived loudness.",
                        language: appLanguage))
            if store.bassManagementSettings.comparisonLevelMatch {
                Text(L("切換分頻時沿用目前 headroom 策略。",
                       "Retains current headroom policy when toggling crossovers.",
                       language: appLanguage))
                    .font(.caption2).foregroundStyle(.secondary)
            } else if store.bassManagementSettings.enabled && !store.bassManagementSettings.integratedHeadroom {
                Text(L("停用會移除 Bass 衰減，音量可能明顯變大；建議先降低 Master。",
                       "Disabling removes Bass reserve attenuation and may significantly raise volume; lower Master first.",
                       language: appLanguage))
                    .font(.caption2).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Toggle(isOn: Binding(
                get: { store.dolbyLFEBoostActive },
                set: { store.setDolbyLFEBoostEnabled($0) }
            )) {
                Text(store.dolbyLFEBoostActive
                    ? (store.state.isRunning
                        ? L("Dolby LFE +10 dB：開 · 作用中", "Dolby LFE +10 dB: On · Active", language: appLanguage)
                        : L("Dolby LFE +10 dB：開 · 待啟動", "Dolby LFE +10 dB: On · Standby", language: appLanguage))
                    : L("Dolby LFE +10 dB：關", "Dolby LFE +10 dB: Off", language: appLanguage))
                    .font(.callout.weight(.semibold))
            }
            .toggleStyle(.switch)
            .disabled(store.calibrationAudioActive
                || (!store.dolbyLFEBoostActive
                    && store.dolbyLFEEligibleSourceInputs == nil))
            DolbyLFEHeadroomControls(store: store)
            if store.dolbyLFEEligibleSourceInputs == nil {
                Text(L("需要專屬 LFE 來源與輸出 routing。",
                       "Requires dedicated LFE input and output routing.",
                       language: appLanguage))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if store.calibrationAudioActive {
                Text(L("校準音訊進行中，Master 暫時鎖定。",
                       "Calibration audio active; Master is temporarily locked.",
                       language: appLanguage))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Divider()
            HStack {
                Label(L("語言", "Language", language: appLanguage), systemImage: "globe")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                LanguageSegmentedPicker()
            }
        }
        .padding(14)
        }
        .frame(width: 340)
        .frame(height: min(680, max(300, (NSScreen.main?.visibleFrame.height ?? 800) - 100)))
        .onAppear {
            store.refreshMasterControlDiagnostics()
            previewDB = store.masterAttenuationDB
        }
        .onReceive(masterControl.objectWillChange) { _ in
            guard !isEditing else { return }
            previewDB = store.masterAttenuationDB
        }
    }

    private var previewEffectiveMasterDB: Double {
        store.previewEffectiveRouterMasterDB(forUserMaster: previewDB)
    }

    private var canQuickToggleBass: Bool {
        store.canQuickToggleBassManagement
    }
}

/// Shared by the main loudness page and menu-bar control so both expose the
/// same policy, ceiling, and live protection evidence.
struct DolbyLFEHeadroomControls: View {
    @ObservedObject var store: RouterStore
    @ObservedObject private var runtimeUI: RouterRuntimeUIStore
    @Environment(\.appLanguage) private var appLanguage

    init(store: RouterStore) {
        self.store = store
        _runtimeUI = ObservedObject(wrappedValue: store.runtimeUI)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(L("Headroom 策略", "Headroom Policy", language: appLanguage), selection: Binding(
                get: { store.dolbyLFEHeadroomMode },
                set: { store.setDolbyLFEHeadroomMode($0) }
            )) {
                ForEach(DolbyLFEHeadroomMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .disabled(store.calibrationAudioActive)
            .help(L("完整 +10：只在明示的 Master 上限以下運作，不額外壓縮 LFE。峰值限制：其他聲道可繼續提高，只在 LFE 接近數位滿刻度時壓低它；此時峰值不再保有完整 +10。切回完整模式若超過上限，只會降音量，不會自動提高音量。",
                    "Full +10: operates strictly under the explicit Master ceiling without compressing LFE. Peak Limited: allows other channels to go louder while limiting LFE near 0 dBFS (peaks no longer keep the full +10 dB). Switching back to Full mode lowers volume if over ceiling and never raises volume automatically.",
                    language: appLanguage))
            if store.dolbyLFEBoostActive {
                Text(store.dolbyLFEProtectionStatus)
                    .font(.caption)
                    .foregroundStyle(runtimeUI.outputTrimDiagnostics.contains { !$0.integratedBassHeadroom && $0.lfeGatedBlockCount > 0 } ? .orange : .secondary)
                if store.dolbyLFEHeadroomMode == .lfePeakLimited {
                    Text(L("僅 LFE sample-peak · 立即 attack／80 ms release；非 true-peak。",
                           "LFE sample-peak only · instant attack / 80 ms release; not true-peak.",
                           language: appLanguage))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
