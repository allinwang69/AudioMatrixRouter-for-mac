import AppKit
import SwiftUI

// Render the production diagram with synthetic labels only. This executable
// has no RouterStore, AudioMatrixCore, capture devices or preference writes.
@main struct SignalChainPreview {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 2 else { fatalError("Pass preview directory") }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        var sections: [SignalChainSection] = [
            .init(id: "input", title: "來源 → 緩衝與取樣率轉換", connection: "硬體／BlackHole／App tap → 各來源 ring buffer／ASRC → Matrix 輸入", blocks: [
                .init(id: "source", title: "來源與 App Capture", symbol: "waveform", state: "播放設定開啟", value: "BlackHole 16ch、Capture Inactive", explanation: "系統／來源音量在 Router 之前。", tone: .active),
                .init(id: "asrc", title: "Ring／ASRC", symbol: "arrow.triangle.2.circlepath", state: "播放設定開啟", value: "BlackHole 16ch：96000 → 96000 Hz · ring 1900/32768\nCapture：48000 → 96000 Hz · ring 384/32768", explanation: "各來源獨立緩衝與取樣率轉換。", tone: .active),
                .init(id: "inputEvidence", title: "輸入診斷", symbol: "stethoscope", state: "全域 · 歷史累計", value: "drop／underrun／超界／非有限值事件合計 34", explanation: "歷史事件不是目前仍在故障的證明。", tone: .warning)
            ], observation: "全域輸入最大峰值 · Captured −3.5 dBFS → Engine −2.1 dBFS；來源獨立明細見下方表格。"),
            .init(id: "bass", title: "Bass Management · 分支與合流", connection: "主聲道 ┬ 高通 → 原輸出　└ 低通 → Σ SUB ← LFE 低通／格式增益；合流後各自走 Timing", blocks: [
                .init(id: "hp", title: "主聲道高通 HP", symbol: "line.3.horizontal.decrease", state: "旁路／不適用", value: "SUB 接收低頻合流", explanation: "高通留在原主聲道。", tone: .bypass),
                .init(id: "lp", title: "主聲道低通 → SUB", symbol: "arrow.triangle.branch", state: "播放設定開啟", value: "LR4 · 24 dB/oct · 轉送 +0.00 dB\n9 個設定主聲道 → OUT 4", explanation: "不同分頻點使用各自的低通。", tone: .active),
                .init(id: "lfeMix", title: "LFE 低通與合流前 Dolby", symbol: "plus.circle", state: "播放設定開啟", value: "LFE 120 Hz · 基礎 +0.00 dB\nDolby 格式增益 +10.0 dB（設定）", explanation: "Dolby 只加到原始 LFE 支路，不加到整個 SUB。", tone: .active),
                .init(id: "reserve", title: "濾波／合流預留", symbol: "sum", state: "播放設定開啟", value: "所選輸出 Bass stage：−21.50 dB", explanation: "此增益在 Bass stage 執行，沒有再加入 final gain。", tone: .active)
            ], observation: "Bass 各分支沒有獨立峰值 tap；下一個峰值已包含 Bass 與 Timing，不能把差值全歸因於 Bass。"),
            .init(id: "fir", title: "DRC FIR／延遲匹配 Dry／Bank 切換", connection: "同一輸入 →〔FIR + bank pre-trim〕或〔延遲匹配 Dry + 比較電位〕→ Wet/Dry 混合；Bank 換版採平行淡化", blocks: [
                .init(id: "firFilter", title: "DRC FIR + pre-trim", symbol: "waveform.path.ecg", state: "播放設定開啟", value: "10 lanes（全域）· 延遲 256 samples\n所選 lane pre-trim −13.10 dB", explanation: "Bank trim 只套一次，不再寫入校準音量。", tone: .active),
                .init(id: "wetDry", title: "Wet／Dry 與 A/B 比較", symbol: "arrow.left.arrow.right", state: "DSP mix 回報（全域）", value: "Wet 65% → 100%\nDry 比較電位 −13.10 dB", explanation: "內部 slot 不代表使用者 A/B 選項。"),
                .init(id: "swap", title: "Bank 預熱／Crossfade／Rollback", symbol: "square.stack.3d.up", state: "交叉淡化", value: "內部 slot 1 · gen 12\n預熱 0 / 淡化 4200 frames\nRollback 可用", explanation: "新舊 bank 平行淡化，不是串接兩個 FIR。", tone: .pending)
            ]),
            .init(id: "loudness", title: "Dynamic Loudness · ISO 226", connection: "DRC／Dry 輸出 → FIR 或 SOS 等響度補償 → Final gain；兩種後端為替代路徑", blocks: [
                .init(id: "iso", title: "ISO 226 動態等響度", symbol: "ear", state: "開 · 更新失敗，舊曲線作用中", value: "FIR · 全域啟用 10 ch\n轉換剩餘 0 frames", explanation: "舊曲線仍作用；更新失敗不等於已旁路。", tone: .warning),
                .init(id: "backend", title: "FIR／SOS 後端", symbol: "cpu", state: "播放設定開啟", value: "設定 FIR\nDSP 1024 taps / 0 sections", explanation: "Apple Accelerate 兩種替代路徑。", tone: .active),
                .init(id: "isoLF", title: "LFE／SUB 曲線與預算", symbol: "slider.horizontal.3", state: "播放設定開啟", value: "LFE 頻段內 ISO 曲線\n峰值預算 +8.50 dB", explanation: "預算不是另一層音量衰減。", tone: .active)
            ], observation: "Tap 3 · DRC FIR + Loudness 後／Final gain 前：−8.5 dBFS")
        ]
        sections[1].calculation = .init(paths: [
            .init(id: "high", input: "主聲道 OUT 1／2／3：80 Hz\nOUT 17／18／21／22／23／24：100 Hz", operation: "各自高通 HP × 主聲道預留", output: "中高頻 → 原主聲道 Timing"),
            .init(id: "low", input: "同一批主聲道的分流", operation: "各自低通 LP × 主聲道預留\n× 轉送增益 +0.00 dB\nLR2／LR2 時轉送極性翻轉", output: "低頻分支 Σ → SUB 合流點"),
            .init(id: "lfe", input: "獨立 LFE 內容", operation: "低通 120 Hz × LFE +0.00 dB\n× Dolby +10 dB（設定）", output: "LFE 分支 → 同一合流點"),
            .init(id: "sum", input: "主聲道低頻 Σ + LFE 分支", operation: "先相加，再乘 SUB 合流預留一次", output: "OUT 4 SUB → 自己的 Timing／FIR")
        ], formula: "主聲道 = HP(x) × 主聲道預留\nSUB = [Σ (LP(xᵢ) × 主聲道預留ᵢ × 轉送增益 × 極性) + LP(LFE) × LFE 增益 × Dolby] × SUB 預留",
            result: "合成示例：OUT 4 · Bass 預留 −21.50 dB", note: "公式 × 為線性增益，dB 須先轉 10^(dB/20)。分支沒有獨立峰值 tap，不能虛構實測。")
        sections[2].calculation = .init(paths: [
            .init(id: "wet", input: "同一份 Timing 後樣本", operation: "DRC FIR 卷積\n包含 pre-trim −13.10 dB", output: "Wet 分支 × w"),
            .init(id: "dry", input: "同一份 Timing 後樣本", operation: "匹配 FIR 路徑延遲\nDry 比較電位 −13.10 dB", output: "Dry 分支 × (1 − w)"),
            .init(id: "blend", input: "Wet 分支 + Dry 分支", operation: "依 Wet 比例混合\nBank 換版另做平行淡化", output: "單一路徑 → Loudness")
        ], formula: "y = w × Wet + (1 − w) × Dry\nw = 0.650；Dry 權重 = 0.350（全域回報）",
            result: "pre-trim 與 Dry 電位在替代支路，不能相加再扣一次。", note: "僅為合成介面示例，不是使用者播放資料；slot 不能當作 A/B 名稱。")
        sections.append(.init(id: "trim", title: "合成一次 Final output gain", connection: "多個 dB 因子 → 限制範圍 → 一次音訊乘法", blocks: [
            .init(id: "master", title: "Router Master／夜間", symbol: "slider.horizontal.3", state: "播放設定開啟", value: "Master −20.00 dB · 夜間 −3.00 dB", explanation: "這些值同時參與一次 final gain。", tone: .active)
        ], calculation: .init(paths: [
            .init(id: "gain", input: "FIR + Loudness 音訊\nMaster、Cal、Night、SUB、Dolby", operation: "dB 按順序合成\n限制範圍 → 原子提交\n轉線性倍率後平滑套一次", output: "合成示例 Final −22.00 dB\n線性倍率 × 0.07943")
        ], formula: "① 靜態基底 = clamp(校準 −9.00 dB + 夜間 −3.00 dB + SUB 保護 +0.00 dB, −48…0 dB)\n② 主音量合併 = clamp(① + Master −20.00 dB, −48…0 dB)\n③ Final = ② + 本輸出 Dolby +10.00 dB",
            result: "DSP 現值 −23.00 dB → 目標 −22.00 dB（合成）", note: "FIR pre-trim、Dry 比較電位與 Bass 預留已在前方執行，不再列入這次加總；此例為獨立 LFE，非合流 SUB。")))
        sections.append(.init(id: "bassCompare", title: "Bass Management · 比較乾路", connection: "只保留固定增益；沒有分頻、合流或轉送", blocks: [
            .init(id: "comparison", title: "比較音量對齊", symbol: "equal", state: "已勾選 · 分頻關", value: "主聲道 −4.20 dB／SUB −21.50 dB（合成）", explanation: "保留同一組設計預留；未選聲道不變，不宣稱相同 SPL／LUFS。", tone: .active)
        ], calculation: .init(paths: [
            .init(id: "mainDry", input: "已選主聲道 Raw Matrix", operation: "不分頻，只乘同一主聲道預留", output: "全頻 → 原主聲道 Timing"),
            .init(id: "subDry", input: "SUB 直接 Matrix row\n不加入主聲道低頻", operation: "SUB 預留 × LFE gain × Dolby\n不低通、不合流", output: "SUB 自己的 Timing／FIR")
        ], formula: "主聲道 = x × 主聲道預留；未選聲道 = x\nSUB = 原 row × SUB 預留 × LFE gain × Dolby",
            result: "合成示例 · 不重扣 Master／FIR pre-trim", note: "ISO 保留同一 Bass 預留參考；實際喇叭與房間響應可能改變聽感。")))
        sections.append(.init(id: "output", title: "硬體送出與旁路觀測",
            connection: "主輸出送至 AUHAL；效能證據供 FIR 接入使用",
            blocks: [
                .init(id: "monitor", title: "旁路觀測：捕捉／Shadow probe", symbol: "binoculars",
                      state: "監測分支 · 不回送主鏈",
                      value: "設定 buffer 256 · 實際回呼 512 frames\n事件捕捉待命\n全域 shadow 耗時 48.4 µs",
                      explanation: "事件捕捉比較來源與輸出；Shadow Probe 使用主輸出實際回呼大小驗證 FIR 播放效能，結果不加入音訊。FIR partition 是卷積分段大小，在 Calibration 的 FIR Bank 詳情可查。",
                      tone: .information)
            ]))
        sections.append(.init(id: "lowLevel", title: "合成一次 Final output gain",
            connection: "校準 → Master 限幅 → 加低頻配對及合格 Dolby → 一次平滑增益",
            blocks: [
                .init(id: "lowLevel", title: "LFE／SUB 電平配對", symbol: "equal",
                      state: "播放設定開啟", value: "−51.77 dB",
                      explanation: "工作台支援 63 Hz 配對或固定頻帶的中置／LFE 帶內校準。錄音合格、電平可套用及頻響一致分開判定；本量測旁路 Bass，交越合流另驗證。中置測試增量在結果扣回，SUB 受本輪上限約束。套用後，基準衰減在原 −48 dB 限幅之後計入 Final。獨立 .1 的 Dolby 增益另計一次。DRC 使用 Final 餘裕，FIR 前段峰值保護另計。",
                      tone: .active)
            ], calculation: .init(paths: [
                .init(id: "gain", input: "FIR + Loudness 音訊",
                      operation: "加入低頻配對\n一次原子提交及平滑",
                      output: "Final 目標 −82.77 dB")
            ], formula: "① 舊 Master／Trim 限幅後 −31.00 dB\n② 低頻配對 = −54.00 + 2.23 = −51.77 dB\n③ Final = ① + ② + 合格 Dolby 0.00 = −82.77 dB",
                result: "合成資料，只供排版驗證",
                note: "低頻配對在舊 Master／Trim 限幅之後加入，同一筆 Final gain 執行。")))
        sections.append(.init(id: "bassIntegrated", title: "Bass Management · 整合預留",
            connection: "主聲道高通留在原輸出。低通轉送與 LFE 合流後，各自走浮點 Timing／FIR。",
            blocks: [
                .init(id: "reserve", title: "整合預留", symbol: "sum", state: "作用中",
                      value: "固定預扣 0 dB\nMatrix＋Bass 峰值估算 +24.0 dB",
                      explanation: "分流和合流保留浮點音訊。峰值估算提供給 DRC／ISO 預算。實際峰值保護在輸出音量之後。",
                      tone: .active),
                .init(id: "timingBoundary", title: "Timing 浮點邊界", symbol: "exclamationmark.shield", state: "作用中",
                      value: "歷史 Matrix 超過 0 dBFS 0\n浮點邊界異常 0",
                      explanation: "受管理的輸出可以帶著超過 0 dBFS 的有限值通過 Timing 和 FIR。內部絕對值界線 ±1024 處理異常，實體輸出使用下游峰值保護。",
                      tone: .information)
            ], calculation: .init(paths: [
                .init(id: "high", input: "受管理的主聲道", operation: "各自高通 HP", output: "保留中高頻 → Timing"),
                .init(id: "sum", input: "主聲道低頻 Σ + LFE 支路", operation: "逐 sample 浮點相加", output: "OUT 4 → 自己的 Timing／FIR")
            ], formula: "主聲道 = HP(x)\nSUB = Σ (LP(xᵢ) × 轉送增益 × 極性) + LP(LFE) × LFE 增益 × Dolby",
                result: "所選 OUT 4 · 固定預扣 0 dB · Matrix＋Bass 峰值估算 +24.0 dB",
                note: "估算提供給 DRC／ISO 預算。實際取樣峰值由最終輸出保護處理。")))
        sections.append(.init(id: "bassIntegratedOutput", title: "峰值保護 → 硬體輸出／監測分支",
            connection: "Final gain → 輸出峰值保護 → AUHAL buffer／次裝置 ring",
            blocks: [
                .init(id: "protect", title: "整合預留 · 輸出峰值保護", symbol: "shield.checkered", state: "Limiter 模式",
                      value: "目前減量 0.0 dB\n累計限制 248 個樣本／阻斷 0 個區塊",
                      explanation: "在校準與 Router Master 之後，過大的樣本會觸發所選輸出的 limiter。減量會在短時間內漸退。",
                      tone: .information)
            ], calculation: .init(paths: [
                .init(id: "protect", input: "套過 Final gain 的樣本", operation: "整合預留 limiter：超界時乘 ≤1 的保護包絡", output: "Tap 4：保護後的樣本"),
                .init(id: "copy", input: "同一份保護後樣本", operation: "主裝置直接複製\n次裝置經輸出 ring 交接", output: "Tap 5：AUHAL client buffer")
            ], formula: "Limiter：y[n] = x[n] × envelope[n]（0…1）",
                result: "Final gain／保護後 −9.0 dBFS → AUHAL buffer −9.0 dBFS", note: "以上為合成資料。")))
        for (name, width, scheme, details, scale, ids) in [
            ("signal-chain-wide-dark", 1440.0, ColorScheme.dark, false, 1.0, ["bass", "trim"]),
            ("signal-chain-narrow-light", 800.0, ColorScheme.light, false, 1.25, ["bass", "trim"]),
            ("signal-chain-details", 1100.0, ColorScheme.dark, true, 1.0, ["bass"]),
            ("signal-chain-fir", 1000.0, ColorScheme.light, false, 1.125, ["fir"]),
            ("low-level-narrow", 680.0, ColorScheme.light, true, 1.25, ["lowLevel"]),
            ("low-level-wide", 1440.0, ColorScheme.dark, true, 1.0, ["lowLevel"]),
            ("shadow-probe-narrow", 680.0, ColorScheme.light, true, 1.25, ["output"]),
            ("shadow-probe-wide", 1440.0, ColorScheme.dark, true, 1.0, ["output"]),
            ("bass-comparison-wide", 1440.0, ColorScheme.dark, true, 1.0, ["bassCompare"]),
            ("bass-comparison-narrow", 800.0, ColorScheme.light, true, 1.25, ["bassCompare"]),
            ("bass-integrated-narrow", 680.0, ColorScheme.light, true, 1.25, ["bassIntegrated", "bassIntegratedOutput"]),
            ("bass-integrated-wide", 1440.0, ColorScheme.dark, true, 1.0, ["bassIntegrated", "bassIntegratedOutput"])
        ] {
            let content = VStack(alignment: .leading, spacing: 16) {
                Text("Realtime signal chain · 合成排版檢查（非實際播放）").font(.title2.bold())
                SignalChainPeakStrip(peaks: [
                    .init(id: "raw", title: "① Raw Matrix", decibels: 2.9),
                    .init(id: "timing", title: "② Bass／Timing · 限幅前", decibels: -8.2),
                    .init(id: "fir", title: "③ FIR + Loudness", decibels: -12.5),
                    .init(id: "trim", title: "④ Final gain／保護後", decibels: -.infinity),
                    .init(id: "hardware", title: "⑤ AUHAL buffer", decibels: nil)
                ])
                SignalChainDiagram(sections: sections.filter { ids.contains($0.id) }, showExplanations: details)
                AutomaticCalibrationFlowNote()
            }.padding(20).frame(width: width).background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme)
                .environment(\.audioFlowScale, CGFloat(scale))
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
