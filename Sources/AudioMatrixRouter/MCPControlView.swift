import AppKit
import AudioMatrixCore
import SwiftUI

struct MCPControlView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var control: CalibrationMCPController
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var router: RouterStore
    @State private var error: String?
    @State private var selected: EventFilter = .all
    @State private var showTools = false
    @State private var expandedEvents: Set<UUID> = []
    @State private var expandedJobs: Set<UUID> = []

    private enum EventFilter: Hashable {
        case all
        case mutations
        case failures
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 7) {
                        Label(L("MCP 模型控制", "MCP Model Control", language: appLanguage), systemImage: "terminal").font(.title.bold())
                        Text(L("模型操作 Calibration 的進度、參數與結果，會在這裡與 LAN 同步顯示。", "Progress, parameters, and results from model-driven Calibration actions are synced here and on the LAN web view.", language: appLanguage))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("複製 MCP 設定", "Copy MCP Config", language: appLanguage), systemImage: "doc.on.doc") { control.copyConfiguration() }
                        .help(L("複製目前 App 隨附 amrctl 的完整路徑，貼入模型客戶端的 MCP 設定。App 移動後請重新複製。", "Copy the full path to the bundled amrctl helper to paste into your model client's MCP configuration. Copy again if you move the app.", language: appLanguage))
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(
                            L("本機模型連線", "Local Model Connection", language: appLanguage), isOn: Binding(get: { control.enabled }, set: { control.setEnabled($0) })
                        )
                        .font(.headline).help(L("允許同一個 macOS 登入帳號的模型客戶端查詢及操作 AMR。發聲與播放變更另外依下方本輪授權。", "Allow model clients under the same macOS login account to query and control AMR. Sound emission and playback changes still require session authorization below.", language: appLanguage))
                        Label(
                            control.enabled
                                ? L("本機 MCP 已開啟", "Local MCP Enabled", language: appLanguage)
                                : L("本機 MCP 已關閉", "Local MCP Disabled", language: appLanguage),
                            systemImage: control.enabled ? "checkmark.circle.fill" : "circle"
                        )
                        .foregroundStyle(control.enabled ? Color.green : .secondary)
                        Text(control.status).foregroundStyle(
                            control.events.last?.state == "failed" ? Color.orange : .secondary)
                        Text(L("目前 Profile　\(calibration.activeProfile.name)", "Active Profile: \(calibration.activeProfile.name)", language: appLanguage)).textSelection(.enabled)
                        if let url = viewerURL {
                            Link(L("在 LAN 網頁查看 MCP", "View MCP on LAN Web", language: appLanguage), destination: url)
                                .help(L("開啟與 App 同步的紀錄頁，可查看工具、工作與參數，並停止模型啟動的工作。", "Open the synced LAN activity page to inspect tools, jobs, and parameters, or stop model-initiated jobs.", language: appLanguage))
                        } else {
                            Text(L("在上方 LAN 按鈕開啟內網控制後，即可從 LAN 的 MCP 連結查看。", "Enable LAN control via the LAN button above to open the MCP viewer link.", language: appLanguage))
                                .foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                GroupBox(L("本輪發聲與播放權限", "Session Playback & Measurement Authorization", language: appLanguage)) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L("核對座位、麥克風方向與硬體音量。模型可在以下上限內依序量測、套用校正及驗證。", "Verify seating position, microphone orientation, and hardware volume. The model can measure, apply corrections, and verify within the limits below.", language: appLanguage))
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            VStack(alignment: .leading, spacing: 12) {
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 24) { limits }
                                    VStack(alignment: .leading, spacing: 12) { limits }
                                }.disabled(control.permissionIsCurrent(at: context.date) || control.isBusy)
                                HStack(spacing: 12) {
                                    if let permission = control.currentPermission(at: context.date) {
                                        Label(
                                            L(
                                                "已允許（\(permission.durationMinutes) 分鐘），剩餘 \(remainingDurationText(max(0, Int(ceil(permission.expires.timeIntervalSince(context.date)))), language: appLanguage))",
                                                "Authorized (\(permission.durationMinutes) min), \(remainingDurationText(max(0, Int(ceil(permission.expires.timeIntervalSince(context.date)))), language: appLanguage)) remaining",
                                                language: appLanguage
                                            ),
                                            systemImage: "speaker.wave.2.fill"
                                        ).foregroundStyle(.orange)
                                        Button(L("撤回後續操作權限", "Revoke Further Authorization", language: appLanguage)) { control.revoke() }
                                    } else {
                                        Button(
                                            L(
                                                "允許模型操作播放與量測（\(control.permissionDurationMinutes) 分鐘）",
                                                "Authorize Playback & Measurement (\(control.permissionDurationMinutes) min)",
                                                language: appLanguage
                                            )
                                        ) {
                                            do {
                                                try control.grant()
                                                error = nil
                                            } catch { self.error = error.localizedDescription }
                                        }.buttonStyle(.borderedProminent).disabled(
                                            !control.enabled || control.isBusy
                                                || calibration.isAnyCalibrationActive
                                                || router.programRecording.isBusy)
                                    }
                                }
                            }
                        }
                        Text(L("已開始的工作會執行到完成或你按停止。更換 Profile、位置、麥克風或硬體條件後，需重新確認本輪上限。", "Jobs already started will run until completion or until you click Stop. Reconfirm the session limits after changing the Profile, listening position, microphone, or hardware setup.", language: appLanguage))
                            .foregroundStyle(.secondary)
                        if let error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                GroupBox(L("目前工作", "Active Jobs", language: appLanguage)) {
                    VStack(alignment: .leading, spacing: 12) {
                        MCPAutomaticProgress(automatic: calibration.automatic)
                        if calibration.workbenchBusy {
                            Text(calibration.workbenchStatus).foregroundStyle(.blue)
                        }
                        if control.jobs.isEmpty { Text(L("尚無模型啟動的 Calibration 工作", "No model-initiated Calibration jobs yet", language: appLanguage)).foregroundStyle(.secondary) }
                        ForEach(Array(control.jobs.suffix(10).reversed())) { job in
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    Text(job.title).font(.headline)
                                    Spacer()
                                    Text(stateTitle(job.state, language: appLanguage)).foregroundStyle(stateColor(job.state))
                                    if ["running", "stopping"].contains(job.state) {
                                        Button(L("停止", "Stop", language: appLanguage), systemImage: "stop.circle") { try? control.stop(job.id) }
                                            .disabled(job.state == "stopping")
                                    }
                                }
                                Text(job.progress).textSelection(.enabled)
                                Text(job.id.uuidString).font(.caption.monospaced()).foregroundStyle(
                                    .secondary)
                                if !job.result.isEmpty {
                                    DisclosureGroup(
                                        L("工作結果與證據", "Job Result & Evidence", language: appLanguage), isExpanded: expansion(job.id, selection: $expandedJobs)
                                    ) {
                                        if expandedJobs.contains(job.id) { jsonText(job.result) }
                                    }
                                }
                            }.padding(.vertical, 6)
                            Divider()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(L("操作紀錄", "Activity Log", language: appLanguage)).font(.headline)
                            Spacer()
                            Picker(L("顯示", "Filter", language: appLanguage), selection: $selected) {
                                Text(L("全部", "All", language: appLanguage)).tag(EventFilter.all)
                                Text(L("更改／量測", "Changes / Measurements", language: appLanguage)).tag(EventFilter.mutations)
                                Text(L("失敗／中斷", "Failed / Interrupted", language: appLanguage)).tag(EventFilter.failures)
                            }.frame(maxWidth: 300)
                        }
                        Text(L("保存最近 200 筆呼叫及 100 筆工作。連續相同查詢會合併次數，重開 App 後仍可查看。", "Keeps the most recent 200 tool calls and 100 jobs. Consecutive identical reads are collapsed, and history persists across app restarts.", language: appLanguage))
                            .foregroundStyle(.secondary)
                        if let historyError = control.historyError {
                            Text(historyError).foregroundStyle(.orange)
                        }
                        if filteredEvents.isEmpty { Text(L("目前沒有符合的紀錄", "No matching activity entries", language: appLanguage)).foregroundStyle(.secondary) }
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(filteredEvents) { event in
                                DisclosureGroup(isExpanded: expansion(event.id, selection: $expandedEvents)) {
                                    if expandedEvents.contains(event.id) {
                                        VStack(alignment: .leading, spacing: 10) {
                                            Text(event.tool).font(.callout.monospaced()).textSelection(
                                                .enabled)
                                            Text(L("呼叫參數", "Arguments", language: appLanguage)).font(.headline)
                                            jsonText(event.arguments)
                                            Text(L("回覆與結果", "Response & Result", language: appLanguage)).font(.headline)
                                            jsonText(event.result)
                                            if let jobID = event.jobID {
                                                Text(L("工作 \(jobID.uuidString)", "Job \(jobID.uuidString)", language: appLanguage)).textSelection(.enabled)
                                            }
                                        }.padding(.vertical, 8)
                                    }
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Text(event.updated, style: .time).monospacedDigit().foregroundStyle(
                                            .secondary)
                                        Text(event.title).font(.headline)
                                        if event.count > 1 {
                                            Text("×\(event.count)").foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(stateTitle(event.state, language: appLanguage)).foregroundStyle(stateColor(event.state))
                                    }
                                }.padding(10).background(
                                    Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                DisclosureGroup(L("可用工具與參數", "Available Tools & Schemas", language: appLanguage), isExpanded: $showTools) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(AMRControlProtocol.tools.indices, id: \.self) { i in
                            let tool = AMRControlProtocol.tools[i]
                            DisclosureGroup(tool["title"] as? String ?? tool["name"] as? String ?? "") {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(tool["name"] as? String ?? "").monospaced().textSelection(.enabled)
                                    Text(tool["description"] as? String ?? "").foregroundStyle(.secondary)
                                    jsonText((try? MCPJSON.text(tool["inputSchema"] ?? [:])) ?? "")
                                }.padding(.vertical, 8)
                            }
                        }
                    }.padding(.vertical, 10)
                }
            }.padding(24).frame(maxWidth: 1300, alignment: .leading).frame(maxWidth: .infinity)
        }.font(.system(size: 16)).background(Color(nsColor: .windowBackgroundColor))
    }
    @ViewBuilder private var limits: some View {
        Stepper(
            L(
                "測試音上限 \(Int(control.maximumSignalDBFS)) dBFS",
                "Test Signal Limit \(Int(control.maximumSignalDBFS)) dBFS",
                language: appLanguage
            ),
            value: $control.maximumSignalDBFS,
            in: -60 ... -18
        )
        .help(L("限制模型量測時的名義音量。參考聲道的小幅增益也包含在此上限。", "Caps the nominal test signal level during model measurements, including any small reference-channel boost.", language: appLanguage))
        Stepper(
            String(
                format: L("SUB 試測上限 %.1f dB", "SUB Probe Limit %.1f dB", language: appLanguage),
                control.maximumSubDB
            ),
            value: $control.maximumSubDB,
            in: -66...0, step: 1
        )
        .help(L("限制 SUB／LFE 的基礎試測衰減。越接近 0 dB，測試音越大。", "Caps the base probe attenuation for SUB/LFE channels. Closer to 0 dB means a louder test signal.", language: appLanguage))
        Stepper(
            L(
                "Master 上限 \(Int(control.maximumMasterDB)) dB",
                "Master Limit \(Int(control.maximumMasterDB)) dB",
                language: appLanguage
            ),
            value: $control.maximumMasterDB,
            in: -48...router.masterUpperLimitDB
        )
        .help(L("限制模型量響度基準時的 Router Master。一般聲道量測也會核對目前 Master。", "Caps Router Master during loudness reference measurements. Standard channel measurements also verify the current Master level.", language: appLanguage))
        Picker(L("授權時間", "Auth Duration", language: appLanguage), selection: $control.permissionDurationMinutes) {
            ForEach(CalibrationMCPController.permissionDurationPresetsMinutes, id: \.self) { minutes in
                Text(L("\(minutes) 分鐘", "\(minutes) min", language: appLanguage)).tag(minutes)
            }
        }
        .frame(maxWidth: 240)
        .help(L("設定本輪允許模型發聲與更改播放的授權時長（5 至 120 分鐘）；隨時可按「撤回後續操作權限」提早結束。", "Sets how long the model is authorized for sound emission and playback changes (5 to 120 minutes). Click \"Revoke Further Authorization\" at any time to end it early.", language: appLanguage))
    }
    private var filteredEvents: [MCPActivityEntry] {
        control.events.reversed().filter {
            switch selected {
            case .failures:
                return ["failed", "cancelled", "interrupted"].contains($0.state)
            case .mutations:
                return ![
                    "amr_status", "amr_plan", "amr_report", "amr_recording_analysis", "amr_calibration_read",
                ].contains($0.tool)
            case .all:
                return true
            }
        }
    }
    private func expansion(_ id: UUID, selection: Binding<Set<UUID>>) -> Binding<Bool> {
        Binding(
            get: { selection.wrappedValue.contains(id) },
            set: { expanded in
                if expanded { selection.wrappedValue.insert(id) } else { selection.wrappedValue.remove(id) }
            })
    }
    private var viewerURL: URL? {
        guard let raw = router.lanControlURLs.first, var url = URLComponents(string: raw) else {
            return nil
        }
        url.path = "/mcp"
        return url.url
    }
    private func jsonText(_ text: String) -> some View {
        Text(pretty(text)).font(.system(size: 14, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }
    private func pretty(_ text: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
            let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return text }
        return String(decoding: data, as: UTF8.self)
    }
}
private struct MCPAutomaticProgress: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var automatic: AutomaticCalibration
    var body: some View {
        if automatic.running {
            Label(automatic.message, systemImage: "waveform").foregroundStyle(.blue)
        }
    }
}
private func remainingDurationText(_ totalSeconds: Int, language: AppLanguage) -> String {
    let clamped = max(0, totalSeconds)
    if clamped >= 60 {
        let minutes = clamped / 60
        let seconds = clamped % 60
        return seconds == 0
            ? L("\(minutes) 分", "\(minutes)m", language: language)
            : L("\(minutes) 分 \(seconds) 秒", "\(minutes)m \(seconds)s", language: language)
    }
    return L("\(clamped) 秒", "\(clamped)s", language: language)
}
private func stateTitle(_ value: String, language: AppLanguage) -> String {
    switch value {
    case "running": return L("執行中", "Running", language: language)
    case "stopping": return L("停止中", "Stopping", language: language)
    case "succeeded": return L("已完成", "Completed", language: language)
    case "failed": return L("失敗", "Failed", language: language)
    case "cancelled": return L("已停止", "Stopped", language: language)
    case "interrupted": return L("上次中斷", "Interrupted", language: language)
    default: return value
    }
}
private func stateColor(_ value: String) -> Color {
    switch value {
    case "succeeded": return .green
    case "failed", "interrupted": return .orange
    case "running", "stopping": return .blue
    default: return .secondary
    }
}
