import AppKit
import AudioMatrixCore
import SwiftUI

struct AutomaticCalibrationView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var automation: AutomaticCalibration
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var router: RouterStore
    @Environment(\.dismiss) private var dismiss
    @State private var advanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("中置與 LFE 自動校準", "Center & LFE Auto Calibration", language: appLanguage)).font(.title2.bold())
                Spacer()
                Button(L("關閉", "Close", language: appLanguage)) { dismiss() }
            }
            Picker(L("模式", "Mode", language: appLanguage), selection: $advanced) {
                Text(L("簡易", "Simple", language: appLanguage)).tag(false)
                Text(L("進階／模型", "Advanced / Model", language: appLanguage)).tag(true)
            }.pickerStyle(.segmented).disabled(automation.running)
            Text(L("固定聆聽位置與硬體音量。先比較 50、63、80 Hz，頻響偏差超過 3 dB 才量 Before、設計並驗證 LFE FIR。最後重測配平結果。",
                   "Keep listening position and hardware volume fixed. Compares 50, 63, and 80 Hz first; only if response deviation exceeds 3 dB does it capture Before, design, and verify an LFE FIR. Re-measures alignment at the end.",
                   language: appLanguage))
            if let pair = try? automation.pair(calibration, router) {
                Text(String(format: L("%@ ↔ %@   ·   SUB 試測上限 %.2f dB",
                                      "%@ ↔ %@   ·   SUB Trial Limit %.2f dB",
                                      language: appLanguage),
                            pair.0.displayName, pair.1.displayName,
                            automation.ceiling(calibration, low: pair.1)))
                    .font(.headline)
            }
            if advanced {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Stepper(L("測試音 \(Int(automation.options.probeDBFS)) dBFS",
                                  "Test Tone \(Int(automation.options.probeDBFS)) dBFS",
                                  language: appLanguage), value: $automation.options.probeDBFS, in: -50 ... -25)
                        if let p = try? automation.pair(calibration, router) {
                            Toggle(L("手動設定本輪 SUB 試測上限", "Manually Set Session SUB Trial Limit", language: appLanguage), isOn: Binding(
                                get: { automation.options.subCeilingOverrideDB != nil },
                                set: { enabled in automation.options.subCeilingOverrideDB = enabled
                                    ? automation.ceiling(calibration, low: p.1) : nil }))
                            if automation.options.subCeilingOverrideDB != nil {
                                Stepper(String(format: L("SUB 試測上限 %.2f dB", "SUB Trial Limit %.2f dB", language: appLanguage),
                                               automation.ceiling(calibration, low: p.1)),
                                    value: Binding(get: { automation.ceiling(calibration, low: p.1) },
                                                   set: { automation.options.subCeilingOverrideDB = $0 }), in: -66...0, step: 1)
                                    .help(L("每次增加 1 dB 都會提高 LFE 的試測音量。模型只能沿用這個上限。",
                                            "Each +1 dB raises the LFE trial level. Connected models can only respect this limit.",
                                            language: appLanguage))
                            }
                        }
                        Stepper(L("FIR 額外削減上限 \(Int(automation.options.cutLimitDB)) dB",
                                  "FIR Extra Cut Limit \(Int(automation.options.cutLimitDB)) dB",
                                  language: appLanguage), value: $automation.options.cutLimitDB, in: 3...12)
                        Picker(L("候選 FIR 長度", "Candidate FIR Length", language: appLanguage), selection: $automation.options.taps) {
                            ForEach([8192,32768,131072], id: \.self) { Text("\($0) taps").tag($0) }
                        }
                        Stepper(L("帶內試測最多 \(automation.options.rounds) 輪",
                                  "In-Band Trials: Up to \(automation.options.rounds) rounds",
                                  language: appLanguage), value: $automation.options.rounds, in: 1...6)
                        Toggle(L("量測並套用全聲道 Timing，再驗證兩次",
                                 "Measure & Apply All-Channel Timing, Then Verify Twice",
                                 language: appLanguage), isOn: $automation.options.timing)
                        Toggle(L("Bass Management 開啟時驗證主聲道、SUB 與合流",
                                 "Verify Main Channels, SUB & Summation When Bass Management Is On",
                                 language: appLanguage), isOn: Binding(
                            get: { automation.options.timing || automation.options.verifyBass },
                            set: { automation.options.verifyBass = $0 })).disabled(automation.options.timing)
                            .help(L("Timing 量測使用直接輸出。調整 Timing 後，開啟中的低頻管理會另量實際合流。",
                                    "Timing measurements use direct outputs. After adjusting Timing, active Bass Management runs an additional summation check.",
                                    language: appLanguage))
                    }.disabled(automation.running)
                }
                Toggle(L("本機模型連線", "Local Model Connection", language: appLanguage), isOn: Binding(get: { automation.bridgeEnabled },
                    set: { automation.setBridge($0, calibration, router) }))
                if automation.bridgeEnabled {
                    AutomaticMCPPermissionControls(
                        mcp: calibration.mcp, automation: automation,
                        calibration: calibration, router: router)
                }
            }
            if let report = automation.report {
                DisclosureGroup(L("本輪步驟與量測報告", "Session Steps & Measurement Report", language: appLanguage)) {
                    VStack(alignment: .leading) {
                        if let baseline = report.baseline {
                            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                                GridRow {
                                    Text("LFE − C")
                                    Text(L("起始", "Initial", language: appLanguage))
                                    Text(L("套用後", "After", language: appLanguage))
                                }.font(.headline)
                                ForEach(baseline.alignmentBands) { band in
                                    GridRow {
                                        Text(String(format: "%g Hz", band.frequencyHz))
                                        Text(String(format: "%+.2f dB", band.deltaDB))
                                        Text(report.finalLevel?.alignmentBands.first(where: { $0.frequencyHz == band.frequencyHz })
                                            .map { String(format: "%+.2f dB", $0.deltaDB) } ?? L("待量", "Pending", language: appLanguage))
                                    }
                                }
                            }.monospacedDigit()
                        }
                        ForEach(Array(report.steps.enumerated()), id: \.offset) { Text($0.element) }
                        if let url = automation.reportURL {
                            Button(L("顯示 JSON 報告", "Reveal JSON Report", language: appLanguage)) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !automation.message.isEmpty { Text(automation.message).textSelection(.enabled) }
            if automation.running && calibration.workbenchBusy { Text(calibration.workbenchStatus).foregroundStyle(.secondary) }
            HStack {
                if automation.running {
                    ProgressView().controlSize(.small)
                    Button(L("立即停止並復原", "Stop & Restore Now", language: appLanguage), role: .destructive) { automation.stop(calibration, router) }
                } else {
                    Button(L("開始自動校準（發聲）", "Start Auto Calibration (Plays Audio)", language: appLanguage)) {
                        do {
                            if !advanced { automation.options = AutoCalibrationOptions() }
                            try automation.start(calibration, router)
                        } catch { automation.message = error.localizedDescription }
                    }.buttonStyle(.borderedProminent)
                }
            }
        }.padding(22).frame(width: 620).fixedSize(horizontal: false, vertical: true)
            .onAppear {
                automation.loadLatest(calibration)
                advanced = automation.running || automation.bridgeEnabled || automation.options != AutoCalibrationOptions()
            }
            .onChange(of: advanced) { _, enabled in if !enabled && !automation.running { automation.options = AutoCalibrationOptions() } }
    }
}

struct AutomaticCalibrationStopButton: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var automation: AutomaticCalibration
    let stop: () -> Void
    var body: some View {
        if automation.running {
            Button(L("停止自動校準", "Stop Auto Calibration", language: appLanguage), systemImage: "stop.circle.fill", action: stop).tint(.red)
        }
    }
}

private struct AutomaticMCPPermissionControls: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var mcp: CalibrationMCPController
    @ObservedObject var automation: AutomaticCalibration
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var router: RouterStore

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { controls }
            VStack(alignment: .leading, spacing: 10) { controls }
        }
    }

    @ViewBuilder private var controls: some View {
        Button(L("複製 MCP 設定", "Copy MCP Config", language: appLanguage)) { mcp.copyConfiguration() }
        Picker(L("授權時間", "Authorization Duration", language: appLanguage), selection: $mcp.permissionDurationMinutes) {
            ForEach(CalibrationMCPController.permissionDurationPresetsMinutes, id: \.self) { minutes in
                Text(L("\(minutes) 分鐘", "\(minutes) min", language: appLanguage)).tag(minutes)
            }
        }
        .frame(maxWidth: 190)
        .disabled(automation.running || automation.armed != nil)
        Button(
            automation.armed == nil
                ? L("允許模型啟動本輪（\(mcp.permissionDurationMinutes) 分鐘）",
                    "Authorize Model for Session (\(mcp.permissionDurationMinutes) min)",
                    language: appLanguage)
                : L("撤回本輪授權", "Revoke Session Authorization", language: appLanguage)
        ) {
            if automation.armed != nil {
                automation.armed = nil
                mcp.revoke()
            } else {
                do {
                    mcp.maximumSignalDBFS = automation.options.probeDBFS
                    if let pair = try? automation.pair(calibration, router) {
                        mcp.maximumSubDB = automation.ceiling(calibration, low: pair.1)
                    }
                    mcp.maximumMasterDB = router.masterAttenuationDB
                    try automation.arm(
                        calibration, router,
                        durationSeconds: TimeInterval(mcp.permissionDurationMinutes * 60))
                    try mcp.grant()
                } catch {
                    automation.armed = nil
                    mcp.revoke()
                    automation.message = error.localizedDescription
                }
            }
        }.disabled(automation.running)
    }
}

