import AudioMatrixCore
import SwiftUI

struct AppRoutingView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var store: RouterStore
    @ObservedObject private var runtimeUI: RouterRuntimeUIStore

    init(store: RouterStore) {
        self.store = store
        runtimeUI = store.runtimeUI
    }

    private var outputDevices: [AudioDeviceDescriptor] {
        store.catalog.devices.filter { $0.outputChannelCount > 0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.appRouteRows.isEmpty {
                ContentUnavailableView(
                    L("沒有正在播放的 App", "No Playing Apps", language: appLanguage),
                    systemImage: "speaker.slash",
                    description: Text(L("先讓 App 播放音訊，再按右上角的重新整理。已儲存的規則會在 App 再次播放時自動恢復。", "Start playing audio in an app, then click Refresh in the top-right corner. Saved rules restore automatically when the app plays again.", language: appLanguage))
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(store.appRouteRows) { row in
                            routeRow(row)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .background(
            LinearGradient(
                colors: [Color(nsColor: .windowBackgroundColor), Color.black.opacity(0.08)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("App 輸出路由", "App Output Routing", language: appLanguage))
                        .font(.interfaceTitle2.weight(.semibold))
                    Text(L("即時接管個別 App，並播放到單一硬體輸出；也可把 App 送進 Matrix。", "Tap individual apps in real time and route them to a single hardware output, or feed them into the Matrix.", language: appLanguage))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("PUBLIC CORE AUDIO TAP")
                    .font(.interfaceCaption2.monospaced().weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Label(
                L("直接輸出採單一裝置與該裝置原生時鐘；Bluetooth / AirPlay 仍會有裝置本身的額外延遲。", "Direct output uses a single device and its native clock; Bluetooth and AirPlay still add their own device latency.", language: appLanguage),
                systemImage: "exclamationmark.triangle"
            )
            .font(.interfaceCaption)
            .foregroundStyle(.orange)
        }
        .padding(18)
        .background(.bar)
    }

    private func routeRow(_ row: AppRouteRow) -> some View {
        let route = store.appRoute(for: row)
        let status = runtimeUI.appRouteStatuses[row.bundleID]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { store.appRoute(for: row).isEnabled },
                        set: { store.setAppRouteEnabled($0, row: row) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(row.name)
                            .font(.interfaceHeadline)
                        Text(row.isProducingAudio
                            ? L("播放中", "Playing", language: appLanguage)
                            : L("已儲存", "Saved", language: appLanguage))
                            .font(.interfaceCaption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (row.isProducingAudio ? Color.green : Color.secondary).opacity(0.15),
                                in: Capsule()
                            )
                    }
                    Text(row.bundleID)
                        .font(.interfaceCaption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if route.isEnabled {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(routeStatusColor(route: route, status: status))
                                .frame(width: 6, height: 6)
                            Text(routeStatusText(route: route, status: status))
                                .lineLimit(2)
                        }
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Picker(
                    L("模式", "Mode", language: appLanguage),
                    selection: Binding(
                        get: { store.appRoute(for: row).mode },
                        set: { store.setAppRoutingMode($0, row: row) }
                    )
                ) {
                    ForEach(AppRoutingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)

                outputMenu(row: row, route: route)
                    .frame(width: 220)
                    .disabled(route.mode == .matrix)
            }
            .disabled(store.calibrationAudioActive)

            if route.mode == .direct {
                HStack(spacing: 10) {
                    Text(L("輸出 Trim", "Output Trim", language: appLanguage))
                        .font(.interfaceCaption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { store.appRoute(for: row).gainTrimDB },
                            set: { store.setAppGainTrimDB($0, row: row) }
                        ),
                        in: -24...12,
                        step: 0.5
                    )
                    .frame(maxWidth: 300)
                    Text(String(format: "%+.1f dB", route.gainTrimDB))
                        .font(.interfaceCaption.monospacedDigit())
                        .frame(width: 72, alignment: .trailing)
                    Button(L("歸零", "Reset", language: appLanguage)) { store.setAppGainTrimDB(0, row: row) }
                        .font(.interfaceCaption)
                        .disabled(abs(route.gainTrimDB) < 0.05)
                    Spacer()
                }
                .padding(.leading, 58)
                .disabled(store.calibrationAudioActive)
            }
        }
        .padding(14)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.07))
        )
    }

    private func outputMenu(row: AppRouteRow, route: AppRouteConfiguration) -> some View {
        Menu {
            if outputDevices.isEmpty {
                Text(L("沒有可用的硬體輸出", "No Hardware Outputs Available", language: appLanguage))
            }
            ForEach(outputDevices) { device in
                Button {
                    store.selectAppOutput(device.uid, row: row)
                } label: {
                    Label(
                        "\(device.name) · \(device.outputChannelCount) ch",
                        systemImage: store.isAppOutputSelected(device.uid, row: row)
                            ? "checkmark.circle.fill"
                            : "circle"
                    )
                }
            }
        } label: {
            HStack {
                Image(systemName: "speaker.wave.2")
                Text(L("播放至：\(outputLabel(route))", "Play to: \(outputLabel(route))", language: appLanguage))
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.interfaceCaption2)
            }
        }
        .menuStyle(.borderlessButton)
    }

    private func outputLabel(_ route: AppRouteConfiguration) -> String {
        guard route.mode == .direct else { return "Matrix outputs" }
        if route.outputDeviceUIDs.isEmpty { return L("選擇輸出…", "Select Output…", language: appLanguage) }
        if let uid = route.outputDeviceUIDs.first,
           let device = outputDevices.first(where: { $0.uid == uid }) {
            return device.name
        }
        return L("選擇輸出…", "Select Output…", language: appLanguage)
    }

    private func routeStatusColor(
        route: AppRouteConfiguration,
        status: AppRouteRuntimeStatus?
    ) -> Color {
        if route.mode == .matrix { return store.state.isRunning ? .green : .orange }
        return status?.isRunning == true ? .green : .orange
    }

    private func routeStatusText(
        route: AppRouteConfiguration,
        status: AppRouteRuntimeStatus?
    ) -> String {
        if route.mode == .matrix {
            return store.state.isRunning
                ? L("由 Matrix 引擎接管", "Routed by Matrix engine", language: appLanguage)
                : L("等待啟動 Matrix 引擎", "Waiting for Matrix engine to start", language: appLanguage)
        }
        return status?.message ?? L("準備路由", "Preparing route", language: appLanguage)
    }
}
