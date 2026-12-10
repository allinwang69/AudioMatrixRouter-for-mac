import AppKit
import AudioMatrixCore
import SwiftUI

struct ProgramRecordingView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var router: RouterStore
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var recorder: ProgramRecordingStore
    @Environment(\.dismiss) private var dismiss
    @State private var microphoneUID = ""
    @State private var microphoneChannel = 1
    @State private var seconds = 10
    @State private var allOutputs = true
    @State private var selectedOutput = -1
    @State private var note = ""

    private var microphones: [AudioDeviceDescriptor] { router.catalog.devices.filter { $0.inputChannelCount > 0 } }
    private var microphone: AudioDeviceDescriptor? { microphones.first { $0.uid == microphoneUID } }
    private var outputNames: [Int: String] {
        Dictionary(uniqueKeysWithValues: router.routedOutputIndices.map { index in
            let role = router.playbackCorrection(forOutput: index)?.role.shortLabel ?? ""
            return (index, "OUT \(index + 1)\(role.isEmpty ? "" : " · \(role)")")
        })
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(L("同步錄音／分析", "Program Recording / Analysis", language: appLanguage), systemImage: "waveform.and.mic").font(.interfaceTitle2.bold())
                Spacer()
                Button(L("關閉", "Close", language: appLanguage)) { dismiss() }
                    .help(L("關閉視窗不會停止錄音；主視窗工具列仍可停止。", "Closing this window does not stop recording; you can still stop it from the main toolbar.", language: appLanguage))
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(L("錄下目前的聲音，保留 AMR 數位輸出、麥克風與設定，供比較或交給 LLM 分析。", "Record current playback, capturing the AMR digital output, microphone audio, and settings for comparison or LLM analysis.", language: appLanguage))
                        .font(.interfaceCallout).fixedSize(horizontal: false, vertical: true)
                    Label(L("按開始只啟動錄音，不會播放測試音，也不會更動播放音量或效果。", "Starting only begins recording; it plays no test tones and changes no playback volume or processing.", language: appLanguage), systemImage: "info.circle")
                        .font(.interfaceCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    GroupBox(L("1 · 錄音條件", "1 · Recording Setup", language: appLanguage)) {
                        VStack(alignment: .leading, spacing: 12) {
                            Picker(L("量測麥克風", "Measurement Microphone", language: appLanguage), selection: $microphoneUID) {
                                Text(L("請選擇輸入", "Select Input", language: appLanguage)).tag("")
                                ForEach(microphones) { Text("\($0.name) · \(Int($0.nominalSampleRate)) Hz").tag($0.uid) }
                            }
                            Stepper(value: $microphoneChannel, in: 1...max(1, microphone?.inputChannelCount ?? 1)) {
                                Text(L("麥克風輸入通道 \(microphoneChannel)", "Microphone Input Channel \(microphoneChannel)", language: appLanguage))
                            }.help(L("麥克風獨立收錄，不會送回喇叭。預設沿用 Profile 的輸入；若改用別支麥克風，不會套錯校正檔。", "The microphone is recorded independently and never routed back to speakers. Defaults to the Profile's input; switching to another microphone avoids applying the wrong calibration file.", language: appLanguage))
                            HStack {
                                Text(L("錄音秒數", "Duration", language: appLanguage))
                                TextField(L("秒", "sec", language: appLanguage), value: $seconds, format: .number).frame(width: 65)
                                Stepper("", value: $seconds, in: 1...30).labelsHidden()
                                Text(L("1–30 秒", "1–30 s", language: appLanguage)).foregroundStyle(.secondary)
                            }.help(L("使用預先配置的有限緩衝，停止後才寫檔與分析。若聲道數和長度超過記憶體預算，請縮短或改錄單一輸出。", "Uses a preallocated bounded buffer and writes/analyzes only after stopping. If channel count and duration exceed the memory budget, shorten the duration or record a single output.", language: appLanguage))
                            Toggle(L("錄下全部有 routing 的輸出（\(router.routedOutputIndices.count) 個）", "Record all routed outputs (\(router.routedOutputIndices.count))", language: appLanguage), isOn: $allOutputs)
                            if !allOutputs {
                                Picker(L("數位輸出", "Digital Output", language: appLanguage), selection: $selectedOutput) {
                                    ForEach(router.routedOutputIndices, id: \.self) { Text(outputNames[$0] ?? "OUT \($0 + 1)").tag($0) }
                                }
                            }
                            Text(L("只選一軌不會讓其他喇叭靜音。比較單一喇叭時，請自行準備只有該聲道發聲的內容；比較 Bass 開／關時，保持同一段內容、Master、麥克風和硬體音量。", "Selecting one track does not mute other speakers. To compare a single speaker, play content routed only to that channel; when comparing Bass On/Off, keep the same track, Master, microphone placement, and hardware volume.", language: appLanguage))
                                .font(.interfaceCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            TextField(L("備註，例如：Bass 80 Hz 開啟、座位 Main、播放片段", "Notes, e.g., Bass 80 Hz on, Main seat, track excerpt", language: appLanguage), text: $note, axis: .vertical)
                                .lineLimit(2...4)
                        }.padding(6)
                    }.disabled(recorder.isBusy)
                    HStack {
                        Button(L("開始同步錄音", "Start Program Recording", language: appLanguage)) {
                            guard let microphone else { return }
                            recorder.start(router: router, calibration: calibration, microphone: microphone,
                                microphoneChannel: microphoneChannel - 1,
                                outputs: allOutputs ? router.routedOutputIndices : [selectedOutput],
                                seconds: Double(seconds), note: note)
                        }.buttonStyle(.borderedProminent)
                            .disabled(recorder.isBusy || microphone == nil || !(1...30).contains(seconds)
                                || !router.state.isRunning || router.calibrationAudioActive || calibration.isAnyCalibrationActive
                                || (!allOutputs && !router.routedOutputIndices.contains(selectedOutput)))
                        if recorder.isRecording {
                            Button(L("停止並保存", "Stop & Save", language: appLanguage), role: .destructive) { recorder.requestStop(router: router) }
                        }
                    }
                    if recorder.isBusy { ProgressView(value: recorder.progress) }
                    Text(recorder.status).font(.interfaceCallout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if !router.state.isRunning { Text(L("請先在 Matrix 頁啟動 Router。", "Start the Router in the Matrix view first.", language: appLanguage)).foregroundStyle(.orange) }
                    if let directory = recorder.latestDirectory {
                        GroupBox(L("2 · 最近錄音／交給 LLM", "2 · Latest Recording / Share with LLM", language: appLanguage)) {
                            VStack(alignment: .leading, spacing: 10) {
                                ViewThatFits(in: .horizontal) {
                                    HStack { folderButtons(directory) }
                                    VStack(alignment: .leading) { folderButtons(directory) }
                                }
                                Text(L("資料夾含兩個 WAV、頻譜 CSV、時戳、設定時間軸、FIR／Loudness 係數及 README。請連同整個資料夾一起提供，單張曲線不足以判讀原因。", "The folder contains two WAV files, spectrum CSV, timestamps, parameter timeline, FIR/Loudness coefficients, and a README. Share the entire folder—a single curve alone is not enough to diagnose causes.", language: appLanguage))
                                    .font(.interfaceCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Text(directory.path).font(.interfaceCaption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }.padding(6)
                        }
                    }
                    if let analysis = recorder.analysis { ProgramRecordingAnalysisView(analysis: analysis, outputNames: outputNames) }
                    DisclosureGroup(L("錄音位置與判讀方式", "Tap Points & How to Interpret", language: appLanguage)) {
                        Text(L("數位軌在 FIR、Loudness、Final gain 與峰值保護之後。主裝置取 AUHAL client buffer；次裝置取送入其 ring／重採樣前的邏輯輸出。App Direct 獨立路由不在數位軌內。麥克風保留原取樣率，裝置時戳用於共同時段與時鐘檢查；不會假設聲傳播延遲已消失。普通音樂的兩條頻譜不等於聲學傳遞函數，也不會因此宣告校準通過。", "The digital track is tapped after FIR, Loudness, final gain, and peak protection. The primary device taps the AUHAL client buffer; secondary devices tap the logical output before their ring buffer / resampling. App Direct routes are excluded from the digital track. The microphone keeps its native sample rate, and device timestamps are used for common-window and clock checks without assuming acoustic propagation delay is removed. Two spectra of regular music are not an acoustic transfer function and never constitute a calibration PASS.", language: appLanguage))
                            .font(.interfaceCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(20)
            }
        }.frame(minWidth: 600, idealWidth: 850, minHeight: 600, idealHeight: 850)
            .onAppear {
                microphoneUID = calibration.activeProfile.measurementInputDeviceUID ?? ""
                microphoneChannel = 1
                selectedOutput = router.routedOutputIndices.first ?? -1
                recorder.loadLatestAnalysis()
            }
            .onChange(of: microphoneUID) { _, _ in microphoneChannel = 1 }
    }
    @ViewBuilder private func folderButtons(_ directory: URL) -> some View {
        Button(L("開啟錄音資料夾", "Open Recording Folder", language: appLanguage), systemImage: "folder") { NSWorkspace.shared.open(directory) }
        Button(L("複製 LLM 分析說明", "Copy LLM Analysis Prompt", language: appLanguage), systemImage: "doc.on.clipboard") {
            let prompt = L(
                "請閱讀這份 AMR 同步錄音資料夾的 README.md、manifest.json、analysis.json、spectrum.csv、parameter-timeline.json 與 control-commands.json，再依需要分析 WAV、時戳及 FIR／Loudness 係數。先檢查錄音品質與設定是否改變，再區分電平與頻響形狀；不要把多喇叭麥克風錄音當成單一輸出傳遞函數，亦不要把 dBFS 直接當 SPL。請針對備註中的問題提出有證據且可回復的調整。資料夾：\(directory.path)",
                "Please read README.md, manifest.json, analysis.json, spectrum.csv, parameter-timeline.json, and control-commands.json in this AMR Program Recording folder, then inspect the WAV files, timestamps, and FIR/Loudness coefficients as needed. First check recording quality and whether settings changed, then distinguish level differences from spectral shape; do not treat a multi-speaker microphone capture as a single-output transfer function, and do not treat dBFS as SPL. Propose evidence-backed, reversible adjustments addressing the user notes. Folder: \(directory.path)",
                language: appLanguage
            )
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(prompt, forType: .string)
        }
    }
}
