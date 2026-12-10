import AudioMatrixCore
import AppKit
import SwiftUI

@main
struct AudioMatrixRouterApp: App {
    @StateObject private var store = RouterStore()
    @StateObject private var languageController = AppLanguageController()
    @AppStorage("interfaceTextSizeLevel") private var interfaceTextSizeLevel = 0

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(languageController)
                .environment(\.appLanguage, languageController.language)
                .environment(\.locale, languageController.language.locale)
        }
        .defaultSize(width: 1_260, height: 780)
        .commands {
            CommandMenu(L("顯示", "View", language: languageController.language)) {
                Button(L("放大文字", "Larger Text", language: languageController.language)) {
                    interfaceTextSizeLevel = InterfaceTextSizePolicy.increased(
                        interfaceTextSizeLevel
                    )
                }
                .keyboardShortcut("+", modifiers: [.command])
                .disabled(
                    InterfaceTextSizePolicy.normalized(interfaceTextSizeLevel)
                        >= InterfaceTextSizePolicy.maximumLevel
                )
                Button(L("縮小文字", "Smaller Text", language: languageController.language)) {
                    interfaceTextSizeLevel = InterfaceTextSizePolicy.decreased(
                        interfaceTextSizeLevel
                    )
                }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(
                    InterfaceTextSizePolicy.normalized(interfaceTextSizeLevel)
                        <= InterfaceTextSizePolicy.minimumLevel
                )
                Button(L("實際大小（100%）", "Actual Size (100%)", language: languageController.language)) {
                    interfaceTextSizeLevel = InterfaceTextSizePolicy.defaultLevel
                }
                .keyboardShortcut("0", modifiers: [.command])
                Divider()
                Text(L("目前文字大小：\(InterfaceTextSizePolicy.percentage(for: interfaceTextSizeLevel))%",
                       "Current Text Size: \(InterfaceTextSizePolicy.percentage(for: interfaceTextSizeLevel))%",
                       language: languageController.language))
                Divider()
                Menu(L("語言 / Language", "Language / 語言", language: languageController.language)) {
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
                }
            }
            CommandMenu("Routing") {
                Button(store.state.isRunning
                    ? L("停止 Router", "Stop Router", language: languageController.language)
                    : L("啟動 Router", "Start Router", language: languageController.language)) {
                    store.startOrStop()
                }
                .keyboardShortcut(.space, modifiers: [.command])
                Divider()
                Button(L("重設 Matrix 為 1:1", "Reset Matrix to 1:1", language: languageController.language)) { store.resetIdentity() }
                Button(L("清除 Matrix", "Clear Matrix", language: languageController.language)) { store.clearMatrix() }
            }
        }

        MenuBarExtra {
            MenuBarMasterView(store: store)
                .environmentObject(languageController)
                .environment(\.appLanguage, languageController.language)
                .environment(\.locale, languageController.language.locale)
        } label: {
            MenuBarRouterLabel(store: store)
                .environment(\.appLanguage, languageController.language)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarRouterLabel: View {
    @ObservedObject var store: RouterStore
    @ObservedObject private var masterControl: RouterMasterControlState
    @Environment(\.appLanguage) private var appLanguage

    init(store: RouterStore) {
        self.store = store
        _masterControl = ObservedObject(wrappedValue: store.masterControl)
    }

    var body: some View {
        Label(
            title: {
                Text(String(
                    format: "Audio Matrix Router · %@ · %+.1f dB",
                    store.state.isRunning
                        ? L("運作中", "Running", language: appLanguage)
                        : L("未運作", "Stopped", language: appLanguage),
                    store.effectiveRouterMasterDB
                ))
            },
            icon: {
                Image(nsImage: Self.appIcon)
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
            }
        ).labelStyle(.iconOnly)
            .help("Audio Matrix Router · \(store.state.label)")
    }

    // Load the actual bundled icon once, never from the original photo's
    // machine-specific path or on every Master/UI refresh. Keep its colors.
    private static let appIcon: NSImage = {
        let source = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
            .flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(named: NSImage.applicationIconName)
            ?? NSImage(size: NSSize(width: 18, height: 18))
        let icon = source.copy() as! NSImage
        icon.size = NSSize(width: 18, height: 18)
        icon.isTemplate = false
        return icon
    }()
}
