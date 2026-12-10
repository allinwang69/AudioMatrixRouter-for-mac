import AudioMatrixCore
import Foundation
import SwiftUI

struct RoutingSidebar: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var store: RouterStore
    @ObservedObject private var runtimeUI: RouterRuntimeUIStore

    init(store: RouterStore) {
        self.store = store
        runtimeUI = store.runtimeUI
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                engineSection
                deviceSection(
                    title: L("硬體輸入", "Hardware Inputs", language: appLanguage),
                    devices: store.catalog.devices.filter { $0.inputChannelCount > 0 },
                    inputDirection: true
                )
                deviceSection(
                    title: L("硬體輸出", "Hardware Outputs", language: appLanguage),
                    devices: store.catalog.devices.filter { $0.outputChannelCount > 0 },
                    inputDirection: false
                )
                diagnosticsSection
            }
            .padding(14)
        }
        .frame(minWidth: 290, idealWidth: 320)
        .background(.ultraThinMaterial)
    }

    private var engineSection: some View {
        GroupBox("ENGINE") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Sample Rate")
                    Spacer()
                    Picker("", selection: Binding(
                        get: { store.configuration.sampleRate },
                        set: { store.setSampleRate($0) }
                    )) {
                        Text("44.1 kHz").tag(44_100.0)
                        Text("48 kHz").tag(48_000.0)
                        Text("96 kHz").tag(96_000.0)
                    }
                    .labelsHidden()
                    .frame(width: 110)
                }

                HStack {
                    Text("Buffer")
                    Spacer()
                    Picker("", selection: Binding(
                        get: { store.configuration.bufferFrameSize },
                        set: { store.setBufferFrames($0) }
                    )) {
                        ForEach([64, 128, 256, 512, 1024], id: \.self) { value in
                            Text("\(value)").tag(value)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                }
            }
            .padding(.top, 4)
            .disabled(store.topologyLocked)
        }
    }

    private func deviceSection(
        title: String,
        devices: [AudioDeviceDescriptor],
        inputDirection: Bool
    ) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 8) {
                if devices.isEmpty {
                    Text(L("沒有可用裝置", "No Available Devices", language: appLanguage))
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                }
                ForEach(devices) { device in
                    let selected = inputDirection
                        ? store.isInputSelected(device.uid)
                        : store.isOutputSelected(device.uid)
                    Button {
                        if inputDirection {
                            store.toggleInputDevice(device.uid)
                        } else {
                            store.toggleOutputDevice(device.uid)
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: selected ? "checkmark.square.fill" : "square")
                                .foregroundStyle(selected ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(device.name)
                                        .lineLimit(1)
                                    if inputDirection ? device.isDefaultInput : device.isDefaultOutput {
                                        Text("DEFAULT")
                                            .font(.system(size: 8, weight: .bold))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 2)
                                            .background(.secondary.opacity(0.16), in: Capsule())
                                    }
                                }
                                Text("\(inputDirection ? device.inputChannelCount : device.outputChannelCount) ch · \(String(format: "%.1f", device.nominalSampleRate / 1_000)) kHz")
                                    .font(.interfaceCaption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.topologyLocked)
                }
            }
            .padding(.top, 4)
        }
    }

    private var diagnosticsSection: some View {
        GroupBox("DIAGNOSTICS") {
            VStack(alignment: .leading, spacing: 5) {
                Text("Callbacks  \(store.controller.matrixDSP.renderCount)")
                Text("Clipped samples  \(store.controller.matrixDSP.clippedSampleCount)")
                if let output = runtimeUI.outputDiagnostics {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("主輸出 IOProc", "Primary Output IOProc", language: appLanguage))
                            .fontWeight(.semibold)
                        Text(String(
                            format: L("平均 %.1f%% · peak %.1f%% · last %.1f%%", "Avg %.1f%% · peak %.1f%% · last %.1f%%", language: appLanguage),
                            output.averageDeadlineUtilizationPercent,
                            output.peakDeadlineUtilizationPercent,
                            output.lastDeadlineUtilizationPercent
                        ))
                        .foregroundStyle(output.deadlineMissCount == 0 ? .green : .orange)
                        Text("out cb \(output.callbackCount) · frames \(output.renderedFrameCount) · miss \(output.deadlineMissCount)")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
                ForEach(runtimeUI.inputDiagnostics) { diagnostic in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(diagnostic.name)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                        Text(diagnostic.summary)
                            .foregroundStyle(diagnostic.nonSilentCallbackCount > 0 ? .green : .orange)
                        Text("in cb \(diagnostic.callbackCount) · frames \(diagnostic.capturedFrameCount) · ring \(diagnostic.availableFrameCount)/\(diagnostic.ringCapacityFrameCount)")
                            .foregroundStyle(.secondary)
                        if abs(diagnostic.sourceSampleRate - diagnostic.engineSampleRate) > 0.5 {
                            Text("ASRC \(Int(diagnostic.sourceSampleRate)) → \(Int(diagnostic.engineSampleRate)) Hz")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                }
                if let error = store.catalog.lastError {
                    Text(error)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.interfaceCaption.monospacedDigit())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }
}
