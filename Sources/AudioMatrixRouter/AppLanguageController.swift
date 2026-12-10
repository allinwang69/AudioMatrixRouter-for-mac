import AudioMatrixCore
import SwiftUI

private struct AppLanguageEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppLanguage = AppLanguage.defaultLanguage
}

extension EnvironmentValues {
    var appLanguage: AppLanguage {
        get { self[AppLanguageEnvironmentKey.self] }
        set { self[AppLanguageEnvironmentKey.self] = newValue }
    }
}

/// Owns the live in-app language preference, syncs `AppLocalization.current`
/// and `UserDefaults`, and notifies stores/views to re-render immediately without
/// restarting the app or interrupting realtime Core Audio playback.
@MainActor
final class AppLanguageController: ObservableObject {
    @Published private(set) var language: AppLanguage

    init(defaults: UserDefaults = .standard) {
        let initial: AppLanguage
        if let raw = defaults.string(forKey: AppLanguage.storageKey),
           let parsed = AppLanguage(rawValue: raw) {
            initial = parsed
        } else {
            initial = AppLanguage.defaultLanguage
        }
        self.language = initial
        AppLocalization.setCurrent(initial, persist: false)
    }

    func setLanguage(_ newLanguage: AppLanguage) {
        guard language != newLanguage else { return }
        AppLocalization.setCurrent(newLanguage, persist: true)
        language = newLanguage
        NotificationCenter.default.post(name: .appLanguageDidChange, object: newLanguage)
    }
}

/// Compact toolbar menu for instant bilingual switching (`繁體中文` ↔ `English (US)`).
struct LanguageSwitcherMenu: View {
    @EnvironmentObject private var languageController: AppLanguageController

    var body: some View {
        Menu {
            ForEach(AppLanguage.allCases) { option in
                Button {
                    languageController.setLanguage(option)
                } label: {
                    if languageController.language == option {
                        Label(option.nativeDisplayName, systemImage: "checkmark")
                    } else {
                        Text(option.nativeDisplayName)
                    }
                }
            }
        } label: {
            Label(languageController.language.shortCode, systemImage: "globe")
        }
        .help(L("切換介面與內容語言（繁體中文 / English (US)，即時生效、不中斷播放）",
                "Switch interface and content language (Traditional Chinese / English (US); applies immediately without interrupting audio)"))
    }
}

/// Compact segmented switcher for the Menu Bar popover.
struct LanguageSegmentedPicker: View {
    @EnvironmentObject private var languageController: AppLanguageController

    var body: some View {
        Picker(L("語言", "Language"), selection: Binding(
            get: { languageController.language },
            set: { languageController.setLanguage($0) }
        )) {
            ForEach(AppLanguage.allCases) { option in
                Text(option.shortCode).tag(option)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(width: 112)
        .accessibilityLabel(L("語言", "Language"))
    }
}
