import AppKit
import AudioMatrixCore
import SwiftUI

// Production controls/report, inert bindings and synthetic readings only.
// No RouterStore, microphone or audio controller is created.
@main struct LFEInBandPreview {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 2 else { fatalError("Pass preview directory") }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let cSNR = [0.0, 1, 2, 3, 13.58, 14.15, 18.99]
        let lfeSNR = [0.0, 3, 5, 9, 36.87, 34.10, 29.47]
        func report(boost: Double) throws -> LFEInBandCalibration.Report {
            let c = cSNR.map { LFEInBandCalibration.Reading(micDBFS: -65 + boost, snrDB: $0 + boost) }
            let lfe = lfeSNR.map { LFEInBandCalibration.Reading(micDBFS: -63, snrDB: $0) }
            var value = try LFEInBandCalibration.report(reference: [c, c], low: [lfe, lfe],
                referenceChannelID: "C", lowChannelID: "LFE", probeRMSDBFS: -25,
                referenceTrimDB: -18.21, trialTrimDB: -41.37, installedFIR: true, wetFIR: true,
                referenceProbeBoostDB: boost, alignmentBandCenters: [50, 63, 80])
            value.subLevelCeilingDB = -41.37
            value.adaptationNotes = ["合成排版資料 · 中置增量 \(boost) dB · 本輪上限 −41.37 dB"]
            return value
        }
        let failed = try report(boost: 0)
        let passed = try report(boost: 3)
        var shaped = passed
        for (i, delta) in zip(4...6, [18.0, 13.6, 5.1]) {
            shaped.bands[i] = .init(frequencyHz: LFEInBandCalibration.bandCenters[i],
                referenceMicDBFS: -65, lowMicDBFS: -65 + delta, minimumSNRDB: 30, repeatSpreadDB: 0.2,
                referenceMinimumSNRDB: 30, lowMinimumSNRDB: 30,
                referenceRepeatSpreadDB: 0.2, lowRepeatSpreadDB: 0.2)
        }
        shaped.applicationReferenceTrimDB = shaped.recommendedTrimDB! - 0.74
        for (name, width, scheme, textLevel, auto, result) in [
            ("in-band-auto-narrow-light", 680.0, ColorScheme.light, 2, true, failed),
            ("in-band-auto-small-large-text", 480.0, ColorScheme.light, 4, true, failed),
            ("in-band-manual-wide-dark", 1200.0, ColorScheme.dark, 0, false, failed),
            ("in-band-auto-passed-dark", 1000.0, ColorScheme.dark, 0, true, passed),
            ("in-band-shape-narrow-light", 480.0, ColorScheme.light, 4, true, shaped),
            ("in-band-shape-wide-dark", 1200.0, ColorScheme.dark, 0, false, shaped)
        ] {
            UserDefaults.standard.setVolatileDomain(["interfaceTextSizeLevel": textLevel],
                                                    forName: UserDefaults.argumentDomain)
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let content = VStack(alignment: .leading, spacing: 18) {
                Text("中置 C ↔ LFE · 合成排版檢查").font(.interfaceHeadline)
                LFEInBandMeasurementControls(automatic: .constant(auto), signalDBFS: .constant(-25),
                    referenceBoostDB: .constant(0), trialTrimDB: .constant(-41.37), maximumRounds: .constant(4),
                    alignmentStartHz: .constant(50), alignmentEndHz: .constant(80),
                    referenceTrimDB: -18.21, appliedTrimDB: -41.37)
                Divider()
                LFEInBandReportView(report: result)
            }.padding(22).frame(width: width)
                .background(scheme == .dark ? Color(white: 0.10) : Color.white)
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: content)
            let size = host.fittingSize
            host.frame = .init(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("Bitmap") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("PNG") }
            try data.write(to: directory.appendingPathComponent(name + ".png"))
            print("\(name): \(Int(size.width)) × \(Int(size.height))")
            window.orderOut(nil)
        }
    }
}
