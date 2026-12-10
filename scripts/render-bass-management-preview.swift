import AppKit
import AudioMatrixCore
import SwiftUI

// Inert owners: render the production UI without creating a router, capture
// device, app tap, network listener or persisted calibration workspace.
struct PreviewBassCorrection { var role: CalibrationChannelRole }
struct PreviewBassDSP { func bassTrimDB(output: Int) -> Double { output == 3 ? -21.5 : -4.2 } }
struct PreviewBassController {
    var state = RouterRunState.running(sampleRate: 96_000, bufferFrames: 256)
    var matrixDSP = PreviewBassDSP()
}
@MainActor final class RouterStore: ObservableObject {
    var controller = PreviewBassController()
    var bassOutputEndpoints: [CalibrationEndpointID] = (1...10).map { .init(deviceUID: "synthetic", channel: $0, sampleRate: 96_000) }
    var loudnessOutputRoles: [CalibrationChannelRole] = [.frontLeft, .frontRight, .center, .lfe, .rearLeft, .rearRight, .topFrontLeft, .topFrontRight, .topRearLeft, .topRearRight]
    var outputLabels = (1...10).map { "合成裝置 · Out \($0)" }
    var routedOutputIndices = Array(0..<10)
    var bassManagementStatus = "合成介面示例：9 個主聲道 → OUT 4 · SUB 合流預留 −21.5 dB；非聲學測量結果"
    @Published var bassManagementSettings = BassManagementPlaybackSettings()
    init(wet: Bool = true) {
        var settings = BassManagementPlaybackSettings()
        settings.enabled = wet; settings.comparisonLevelMatch = true; settings.subEndpoint = bassOutputEndpoints[3]
        settings.mains = [0,1,2,4,5,6,7,8,9].map { .init(endpoint: bassOutputEndpoints[$0], crossoverHz: $0 < 3 ? 80 : 100) }
        bassManagementSettings = settings
    }
    func playbackCorrection(forOutput index: Int) -> PreviewBassCorrection? { .init(role: loudnessOutputRoles[index]) }
    func applyBassManagement(_ settings: BassManagementPlaybackSettings) { fatalError("Preview cannot apply audio") }
    func setBassComparisonLevelMatch(_ enabled: Bool) { fatalError("Preview cannot apply audio") }
    func setBassManagementEnabled(_ enabled: Bool) { fatalError("Preview cannot apply audio") }
}
@MainActor final class CalibrationWorkspaceStore: ObservableObject {
    var workspace = CalibrationWorkspace()
    var rawESSReanalysisReports: [MeasurementSessionID: RawESSReanalysisReport] = [:]
    var isAnyCalibrationActive = false
    func openMeasurementWorkbench(_ purpose: MeasurementPurpose) { fatalError("Preview cannot capture") }
}
@main struct BassManagementPreview {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 2 else { fatalError("Pass preview directory") }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for (name, width, scheme, wet) in [("bass-light", 1100.0, ColorScheme.light, false), ("bass-dark", 1440.0, ColorScheme.dark, true)] {
            let view = BassManagementView(router: RouterStore(wet: wet), calibration: CalibrationWorkspaceStore())
                .frame(width: width, height: 1500).background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: 1500),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host; host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2)); host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("Bitmap") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("PNG") }
            try data.write(to: directory.appendingPathComponent(name + ".png")); window.orderOut(nil)
        }
        print("Production Bass UI rendered with inert synthetic owners; no audio.")
    }
}
