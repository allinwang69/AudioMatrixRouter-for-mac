import AppKit
import SwiftUI

// Production component with local bindings only: no RouterStore, audio or defaults.
struct SubPreview: View {
    @State var enabled: Bool
    @State var db = -24.5
    @State var selected: UUID? = UUID(uuidString: "12345678-1234-1234-1234-123456789abc")!
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
        RoutingProfileQuickControl(
            profiles: [.init(id: UUID(uuidString: "12345678-1234-1234-1234-123456789abc")!, name: "電影 5.1.4")],
            selectedID: $selected, appliedID: enabled ? selected : nil, disabled: false,
            status: "合成預覽：選取不改聲音，套用才切換。", apply: { _ in fatalError("Preview cannot apply routing") })
        Divider()
        SubAttenuationControl(enabled: $enabled, decibels: $db)
        }.padding(16).frame(width: 340, height: 350)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}
@main struct SubControlPreview {
    @MainActor static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for (name, enabled, scheme) in [("sub-on-dark", true, ColorScheme.dark), ("sub-off-light", false, .light)] {
            let view = SubPreview(enabled: enabled).environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 340, height: 350),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host; host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2)); host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("Bitmap") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("PNG") }
            try data.write(to: directory.appendingPathComponent(name + ".png")); window.orderOut(nil)
        }
        print("Production SUB control rendered with inert bindings; no audio or preferences.")
    }
}
