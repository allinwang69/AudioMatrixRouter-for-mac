import AppKit
import AudioMatrixCore
import AudioMatrixDSP
import SwiftUI

// Only production analysis/flow components and synthesized audio; no RouterStore.
@main struct ProgramRecordingPreview {
    @MainActor static func main() throws {
        let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let rate = 48000.0, n = 96000
        let digital: [Float] = (0..<n).map { i in
            let t = Double(i) / rate
            return Float(0.04 * sin(2 * .pi * 50 * t) + 0.04 * sin(2 * .pi * 63 * t) + 0.04 * sin(2 * .pi * 80 * t))
        }
        let microphone: [Float] = (0..<n).map { i in
            let t = Double(i) / rate
            return Float(0.01 * sin(2 * .pi * 50 * t) + 0.006 * sin(2 * .pi * 63 * t) + 0.002 * sin(2 * .pi * 80 * t))
        }
        var d = AMRProgramRecordingDiagnostics(); d.outputFrames = UInt32(n); d.microphoneFrames = UInt32(n)
        d.outputCapacityFrames = UInt32(n); d.microphoneCapacityFrames = UInt32(n)
        d.hardwareOutputMask = 1; d.detached = true; d.microphoneStopped = true
        let snapshot = ProgramRecordingSnapshot(plan: .init(requestedSeconds: 2, outputSampleRate: rate,
            microphoneSampleRate: rate, outputs: [3], microphoneUID: "synthetic", microphoneChannel: 0, startedHostTime: 1),
            diagnostics: .init(d), outputSamples: [digital], microphoneSamples: microphone,
            outputTimeMarks: [], microphoneTimeMarks: [])
        let analysis = try ProgramRecordingAnalyzer.analyze(snapshot, microphone: nil)
        for (name, width, scheme, level) in [
            ("recording-wide-dark", 1150.0, ColorScheme.dark, 0),
            ("recording-narrow-light-large", 620.0, ColorScheme.light, 4)
        ] {
            UserDefaults.standard.setVolatileDomain(["interfaceTextSizeLevel": level], forName: UserDefaults.argumentDomain)
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let content = VStack(alignment: .leading, spacing: 18) {
                Text("同步錄音／分析 · 合成排版資料").font(.interfaceTitle2.bold())
                ProgramRecordingAnalysisView(analysis: analysis, outputNames: [3: "OUT 4 · LFE"])
                Divider()
                SignalChainBlockView(block: .init(id: "programRecording", title: "同步錄音／分析 · 平行觀測", symbol: "record.circle",
                    state: "正在錄音 · 播放路徑保持原值",
                    value: "Final gain／峰值保護後 → 多聲道數位 WAV\n獨立麥克風 AUHAL → 單聲道 WAV\n停止後 → 頻譜、時戳、參數時間軸與係數資產",
                    explanation: "主裝置錄 AUHAL client buffer；次裝置錄送入 ring／重採樣前的邏輯輸出。App Direct 獨立圖不收錄。麥克風不送回 Matrix，保留原取樣率。錄音只複製到有限緩衝，不新增播放增益；FFT、寫檔在停止後執行。時戳可選共同時段，不能代表聲學 Delay／Phase 已對齊；頻譜各自歸一，不能直接用 dBFS 差推算 SPL。", tone: .active), showExplanation: true)
            }.padding(24).frame(width: width).environment(\.colorScheme, scheme)
                .environment(\.audioFlowScale, level == 0 ? 1 : 1.4)
                .background(scheme == .dark ? Color(white: 0.10) : Color.white)
            let host = NSHostingView(rootView: content); host.frame.size = host.fittingSize
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host; host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2)); host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name + ".png"))
            print("\(name): \(host.frame.size)"); window.orderOut(nil)
        }
    }
}
