import AudioMatrixDSP
import AudioToolbox
import CoreAudio
import Foundation

private func audioMatrixProcessorOverloadListener(
    _ objectID: AudioObjectID,
    _ addressCount: UInt32,
    _ addresses: UnsafePointer<AudioObjectPropertyAddress>,
    _ clientData: UnsafeMutableRawPointer?
) -> OSStatus {
    _ = objectID
    guard let clientData else { return noErr }
    for index in 0..<Int(addressCount)
    where addresses[index].mSelector == kAudioDeviceProcessorOverload {
        AMRDeviceGraphRecordProcessorOverload(OpaquePointer(clientData))
    }
    return noErr
}

public struct AudioInputRuntimeDiagnostics: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let sourceSampleRate: Double
    public let engineSampleRate: Double
    public let callbackCount: UInt64
    public let capturedFrameCount: UInt64
    public let nonSilentCallbackCount: UInt64
    public let droppedFrameCount: UInt64
    public let underrunCount: UInt64
    public let availableFrameCount: UInt64
    public let ringCapacityFrameCount: UInt64
    public let lastRenderStatus: Int32
    public let lastConverterStatus: Int32
    public let capturedPeakLinear: Float
    public let capturedHeldPeakLinear: Float
    public let enginePeakLinear: Float
    public let engineHeldPeakLinear: Float
    public let capturedOverRangeCount: UInt64
    public let capturedNonFiniteCount: UInt64
    public let engineOverRangeCount: UInt64
    public let engineNonFiniteCount: UInt64

    public var capturedPeakDecibels: Double {
        capturedPeakLinear > 0 ? 20 * log10(Double(capturedPeakLinear)) : -.infinity
    }

    public var capturedHeldPeakDecibels: Double {
        capturedHeldPeakLinear > 0 ? 20 * log10(Double(capturedHeldPeakLinear)) : -.infinity
    }

    public var enginePeakDecibels: Double {
        enginePeakLinear > 0 ? 20 * log10(Double(enginePeakLinear)) : -.infinity
    }

    public var engineHeldPeakDecibels: Double {
        engineHeldPeakLinear > 0 ? 20 * log10(Double(engineHeldPeakLinear)) : -.infinity
    }

    public var summary: String {
        if callbackCount == 0 { return L("沒有輸入回呼", "No input callbacks") }
        if lastRenderStatus != noErr { return L("讀取錯誤 \(lastRenderStatus)", "Read error \(lastRenderStatus)") }
        if lastConverterStatus != noErr { return L("ASRC 錯誤 \(lastConverterStatus)", "ASRC error \(lastConverterStatus)") }
        if droppedFrameCount > 0 { return "buffer overflow · drop \(droppedFrameCount)" }
        if nonSilentCallbackCount == 0 { return L("回呼正常 · 裝置送來全靜音", "Callbacks active · Device sending silence") }
        if underrunCount > 0 { return L("收到音訊 · underrun \(underrunCount)", "Receiving audio · underrun \(underrunCount)") }
        return L("收到音訊", "Receiving audio")
    }
}

public struct AudioDeviceControlRuntimeDiagnostics: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let uid: String
    public let selectedAsInput: Bool
    public let selectedAsOutput: Bool
    public let isDefaultOutput: Bool
    public let nominalSampleRate: Double?
    public let actualSampleRate: Double?
    public let virtualMainOutputVolume: Float?
    public let mainOutputVolume: Float?
    public let mainOutputMuted: Bool?
}

public enum AudioIncidentCaptureState: String, Sendable {
    case unavailable
    case idle
    case recording
    case freezeRequested
    case frozen
}

public struct AudioIncidentCaptureDiagnostics: Sendable {
    public let state: AudioIncidentCaptureState
    public let inputChannel: Int
    public let outputChannel: Int
    public let capacityFrames: Int
    public let validFrames: Int
    public let sampleRate: Double
    public let outputCapturedFromHardwareBuffer: Bool
}

public struct AudioIncidentCaptureSnapshot: Sendable {
    public let sampleRate: Double
    public let inputChannel: Int
    public let outputChannel: Int
    public let outputCapturedFromHardwareBuffer: Bool
    public let inputSamples: [Float]
    public let outputSamples: [Float]
}

public struct AudioOutputRuntimeDiagnostics: Equatable, Sendable {
    public let sampleRate: Double
    public let callbackCount: UInt64
    public let renderedFrameCount: UInt64
    public let deadlineMissCount: UInt64
    public let lastFrameCount: UInt32
    public let lastCallbackNanoseconds: UInt64
    public let peakCallbackNanoseconds: UInt64
    public let totalCallbackNanoseconds: UInt64
    public let lastDeadlineUtilizationPPM: UInt64
    public let peakDeadlineUtilizationPPM: UInt64
    public let processorOverloadCount: UInt64
    public let processorOverloadMonitoringAvailable: Bool
    public let lastCallbackIntervalNanoseconds: UInt64
    public let lastCallbackIntervalDeviationNanoseconds: UInt64
    public let peakCallbackIntervalDeviationNanoseconds: UInt64
    public let lastInputStageNanoseconds: UInt64
    public let peakInputStageNanoseconds: UInt64
    public let lastMatrixStageNanoseconds: UInt64
    public let peakMatrixStageNanoseconds: UInt64
    public let lastFIRStageNanoseconds: UInt64
    public let peakFIRStageNanoseconds: UInt64
    public let lastPrimaryCopyStageNanoseconds: UInt64
    public let peakPrimaryCopyStageNanoseconds: UInt64
    public let lastShadowStageNanoseconds: UInt64
    public let peakShadowStageNanoseconds: UInt64
    public let lastSecondaryStageNanoseconds: UInt64
    public let peakSecondaryStageNanoseconds: UInt64

    public init(
        sampleRate: Double,
        callbackCount: UInt64,
        renderedFrameCount: UInt64,
        deadlineMissCount: UInt64,
        lastFrameCount: UInt32,
        lastCallbackNanoseconds: UInt64,
        peakCallbackNanoseconds: UInt64,
        totalCallbackNanoseconds: UInt64,
        lastDeadlineUtilizationPPM: UInt64,
        peakDeadlineUtilizationPPM: UInt64,
        processorOverloadCount: UInt64 = 0,
        processorOverloadMonitoringAvailable: Bool = false,
        lastCallbackIntervalNanoseconds: UInt64 = 0,
        lastCallbackIntervalDeviationNanoseconds: UInt64 = 0,
        peakCallbackIntervalDeviationNanoseconds: UInt64 = 0,
        lastInputStageNanoseconds: UInt64 = 0,
        peakInputStageNanoseconds: UInt64 = 0,
        lastMatrixStageNanoseconds: UInt64 = 0,
        peakMatrixStageNanoseconds: UInt64 = 0,
        lastFIRStageNanoseconds: UInt64 = 0,
        peakFIRStageNanoseconds: UInt64 = 0,
        lastPrimaryCopyStageNanoseconds: UInt64 = 0,
        peakPrimaryCopyStageNanoseconds: UInt64 = 0,
        lastShadowStageNanoseconds: UInt64 = 0,
        peakShadowStageNanoseconds: UInt64 = 0,
        lastSecondaryStageNanoseconds: UInt64 = 0,
        peakSecondaryStageNanoseconds: UInt64 = 0
    ) {
        self.sampleRate = sampleRate
        self.callbackCount = callbackCount
        self.renderedFrameCount = renderedFrameCount
        self.deadlineMissCount = deadlineMissCount
        self.lastFrameCount = lastFrameCount
        self.lastCallbackNanoseconds = lastCallbackNanoseconds
        self.peakCallbackNanoseconds = peakCallbackNanoseconds
        self.totalCallbackNanoseconds = totalCallbackNanoseconds
        self.lastDeadlineUtilizationPPM = lastDeadlineUtilizationPPM
        self.peakDeadlineUtilizationPPM = peakDeadlineUtilizationPPM
        self.processorOverloadCount = processorOverloadCount
        self.processorOverloadMonitoringAvailable = processorOverloadMonitoringAvailable
        self.lastCallbackIntervalNanoseconds = lastCallbackIntervalNanoseconds
        self.lastCallbackIntervalDeviationNanoseconds = lastCallbackIntervalDeviationNanoseconds
        self.peakCallbackIntervalDeviationNanoseconds = peakCallbackIntervalDeviationNanoseconds
        self.lastInputStageNanoseconds = lastInputStageNanoseconds
        self.peakInputStageNanoseconds = peakInputStageNanoseconds
        self.lastMatrixStageNanoseconds = lastMatrixStageNanoseconds
        self.peakMatrixStageNanoseconds = peakMatrixStageNanoseconds
        self.lastFIRStageNanoseconds = lastFIRStageNanoseconds
        self.peakFIRStageNanoseconds = peakFIRStageNanoseconds
        self.lastPrimaryCopyStageNanoseconds = lastPrimaryCopyStageNanoseconds
        self.peakPrimaryCopyStageNanoseconds = peakPrimaryCopyStageNanoseconds
        self.lastShadowStageNanoseconds = lastShadowStageNanoseconds
        self.peakShadowStageNanoseconds = peakShadowStageNanoseconds
        self.lastSecondaryStageNanoseconds = lastSecondaryStageNanoseconds
        self.peakSecondaryStageNanoseconds = peakSecondaryStageNanoseconds
    }

    public var averageDeadlineUtilizationPercent: Double {
        guard renderedFrameCount > 0, sampleRate > 0 else { return 0 }
        let audioNanoseconds = Double(renderedFrameCount) / sampleRate * 1_000_000_000
        return Double(totalCallbackNanoseconds) / audioNanoseconds * 100
    }

    public var peakDeadlineUtilizationPercent: Double {
        Double(peakDeadlineUtilizationPPM) / 10_000
    }

    public var lastDeadlineUtilizationPercent: Double {
        Double(lastDeadlineUtilizationPPM) / 10_000
    }
}

public struct AudioOutputDeadlineMissEvent: Equatable, Sendable {
    public let sequence: UInt64
    public let callbackIndex: UInt64
    public let callbackStartHostTime: UInt64
    public let callbackNanoseconds: UInt64
    public let deadlineNanoseconds: UInt64
    public let utilizationPPM: UInt64
    public let inputStageNanoseconds: UInt64
    public let matrixStageNanoseconds: UInt64
    public let firStageNanoseconds: UInt64
    public let primaryCopyStageNanoseconds: UInt64
    public let shadowStageNanoseconds: UInt64
    public let secondaryStageNanoseconds: UInt64

    public var utilizationPercent: Double { Double(utilizationPPM) / 10_000 }
}

struct AudioInputEndpoint {
    let device: AudioHardwareDevice
    let name: String
    let channelCount: Int
    let usesDeviceIOProc: Bool

    init(
        device: AudioHardwareDevice,
        name: String,
        channelCount: Int,
        usesDeviceIOProc: Bool = false
    ) {
        self.device = device
        self.name = name
        self.channelCount = channelCount
        self.usesDeviceIOProc = usesDeviceIOProc
    }
}

final class AUHALRouter {
    private struct RunningUnit {
        let unit: AudioUnit
        let isPrimaryOutput: Bool
    }

    private struct RunningDeviceInput {
        let device: AudioHardwareDevice
        let ioProcID: AudioDeviceIOProcID
    }

    private struct RunningConverter {
        let unit: AudioUnit
    }

    private struct InputDiagnosticSource {
        let id: String
        let name: String
        let bridge: OpaquePointer
        let sourceSampleRate: Double
        let engineSampleRate: Double
    }

    private struct DeviceDiagnosticSource {
        let device: AudioHardwareDevice
        let name: String
        let uid: String
        var selectedAsInput: Bool
        var selectedAsOutput: Bool
    }

    private let dsp: MatrixDSP
    private var graph: OpaquePointer?
    private var programRecorder: OpaquePointer?
    private var programMicrophoneUnit: AudioUnit?
    private var programRecordingPlan: ProgramRecordingPlan?
    private var runningUnits: [RunningUnit] = []
    private var runningDeviceInputs: [RunningDeviceInput] = []
    private var runningConverters: [RunningConverter] = []
    private var inputDiagnosticSources: [InputDiagnosticSource] = []
    private var deviceDiagnosticSources: [DeviceDiagnosticSource] = []
    private var primaryOverloadListenerDeviceID: AudioObjectID?
    private var primaryOverloadListenerAddress: AudioObjectPropertyAddress?
    private(set) var lastLoudnessApplyFailure: String?
    private(set) var lastLoudnessCommittedBank: UInt32?

    init(dsp: MatrixDSP) {
        self.dsp = dsp
    }

    func start(
        inputs: [AudioInputEndpoint],
        outputs: [(device: AudioHardwareDevice, descriptor: AudioDeviceDescriptor)],
        engineSampleRate: Double,
        requestedBufferFrames: Int,
        firPlaybackDeployment: FIRPlaybackDeployment? = nil,
        initialOutputTrimLinearGains: [Float]? = nil,
        initialLFEPlaybackModes: [UInt32]? = nil
    ) throws -> RoutingLayout {
        stop()
        guard !inputs.isEmpty else { throw AudioRouterError.noInputSelected }
        guard !outputs.isEmpty else { throw AudioRouterError.noOutputSelected }

        let maximumFrames = UInt32(max(8_192, requestedBufferFrames * 8))
        let matrixInputCount = min(
            routerMaximumChannelCount,
            inputs.reduce(0) { $0 + $1.channelCount }
        )
        let matrixOutputCount = min(
            routerMaximumChannelCount,
            outputs.reduce(0) { $0 + $1.descriptor.outputChannelCount }
        )
        guard let graph = AMRDeviceGraphCreate(
            dsp.graphHandle,
            UInt32(matrixInputCount),
            UInt32(matrixOutputCount),
            maximumFrames
        ) else {
            throw AudioRouterError.dspAllocationFailed
        }
        self.graph = graph
        var diagnosticSources: [String: DeviceDiagnosticSource] = [:]
        for endpoint in inputs {
            let uid = (try? endpoint.device.uid) ?? "device-\(endpoint.device.id)"
            diagnosticSources[uid] = DeviceDiagnosticSource(
                device: endpoint.device,
                name: endpoint.name,
                uid: uid,
                selectedAsInput: true,
                selectedAsOutput: diagnosticSources[uid]?.selectedAsOutput ?? false
            )
        }
        for endpoint in outputs {
            let uid = endpoint.descriptor.uid
            diagnosticSources[uid] = DeviceDiagnosticSource(
                device: endpoint.device,
                name: endpoint.descriptor.name,
                uid: uid,
                selectedAsInput: diagnosticSources[uid]?.selectedAsInput ?? false,
                selectedAsOutput: true
            )
        }
        deviceDiagnosticSources = diagnosticSources.values.sorted { $0.name < $1.name }
        AMRDeviceGraphConfigureOutputDiagnostics(graph, engineSampleRate)
        _ = AMRDeviceGraphConfigureIncidentCapture(graph, engineSampleRate, 10.0)
        if let initialOutputTrimLinearGains {
            let modes = initialLFEPlaybackModes ?? Array(repeating: UInt32(0), count: initialOutputTrimLinearGains.count)
            guard modes.count == initialOutputTrimLinearGains.count else {
                throw AudioRouterError.invalidConfiguration(
                    L("啟動前 LFE 模式聲道數不符。", "Pre-start LFE mode channel count mismatch.")
                )
            }
            let primed = initialOutputTrimLinearGains.withUnsafeBufferPointer { values in
                guard let baseAddress = values.baseAddress else { return false }
                return modes.withUnsafeBufferPointer { flags in
                    AMRDeviceGraphSetLFEPlaybackSnapshot(
                        graph, baseAddress, flags.baseAddress!, UInt32(values.count), 0, true)
                }
            }
            guard primed else {
                throw AudioRouterError.invalidConfiguration(
                    L("啟動前無法安裝完整 Output trim snapshot。", "Failed to install complete output trim snapshot before start.")
                )
            }
        }
        if let deployment = firPlaybackDeployment {
            AMRDeviceGraphSetFIRQualifiedCallbackFrames(graph, UInt32(deployment.qualifiedCallbackFrames))
            guard let bank = deployment.makeBank() else {
                throw AudioRouterError.invalidConfiguration(
                    L("無法建立 staged FIR playback bank。", "Failed to create staged FIR playback bank.")
                )
            }
            let indices = deployment.logicalOutputIndices
            let installed = indices.withUnsafeBufferPointer {
                AMRDeviceGraphInstallPlaybackFIRBank(
                    graph, bank, $0.baseAddress!, UInt32($0.count))
            }
            if !installed {
                AMRFIRBankDestroy(bank)
                throw AudioRouterError.invalidConfiguration(
                    L("無法安裝 staged FIR playback boundary。", "Failed to install staged FIR playback boundary.")
                )
            }
        }

        var inputLabels: [String] = []
        var outputLabels: [String] = []
        do {
            var logicalInput = 0
            for endpoint in inputs where logicalInput < matrixInputCount {
                let sourceSampleRate = try endpoint.device.nominalSampleRate
                let logicalChannels = min(
                    endpoint.channelCount,
                    matrixInputCount - logicalInput
                )
                if endpoint.usesDeviceIOProc {
                    guard let bridge = AMRDeviceGraphAddDeviceInput(
                        graph,
                        UInt32(endpoint.channelCount),
                        UInt32(logicalInput),
                        UInt32(logicalChannels)
                    ) else {
                        throw AudioRouterError.invalidConfiguration(
                            L("無法配置 \(endpoint.name) 的 device IOProc bridge。", "Failed to allocate device IOProc bridge for \(endpoint.name).")
                        )
                    }
                    var ioProcID: AudioDeviceIOProcID?
                    try throwIfError(
                        AudioDeviceCreateIOProcID(
                            endpoint.device.id,
                            AMRDeviceInputIOProc,
                            UnsafeMutableRawPointer(bridge),
                            &ioProcID
                        ),
                        operation: L("建立 \(endpoint.name) tap IOProc", "Create tap IOProc for \(endpoint.name)")
                    )
                    guard let ioProcID else {
                        throw AudioRouterError.invalidConfiguration(
                            L("Core Audio 沒有回傳 \(endpoint.name) tap IOProc。", "Core Audio did not return a tap IOProc for \(endpoint.name).")
                        )
                    }
                    runningDeviceInputs.append(
                        RunningDeviceInput(device: endpoint.device, ioProcID: ioProcID)
                    )
                    if abs(sourceSampleRate - engineSampleRate) > 0.5 {
                        let converter = try makeInputConverter(
                            bridge: bridge,
                            channels: logicalChannels,
                            sourceSampleRate: sourceSampleRate,
                            engineSampleRate: engineSampleRate,
                            maximumFrames: maximumFrames
                        )
                        runningConverters.append(.init(unit: converter))
                    }
                    inputDiagnosticSources.append(.init(
                        id: "\(endpoint.device.id)-\(logicalInput)",
                        name: endpoint.name,
                        bridge: bridge,
                        sourceSampleRate: sourceSampleRate,
                        engineSampleRate: engineSampleRate
                    ))
                    for channel in 0..<logicalChannels {
                        inputLabels.append("\(endpoint.name) · In \(channel + 1) · Tap IOProc")
                    }
                    logicalInput += logicalChannels
                    continue
                }
                let unit = try makeInputUnit(
                    device: endpoint.device,
                    channels: endpoint.channelCount,
                    sourceSampleRate: sourceSampleRate,
                    maximumFrames: maximumFrames
                )
                guard let bridge = AMRDeviceGraphAddInput(
                    graph,
                    unit,
                    UInt32(endpoint.channelCount),
                    UInt32(logicalInput),
                    UInt32(logicalChannels)
                ) else {
                    AudioComponentInstanceDispose(unit)
                    throw AudioRouterError.invalidConfiguration(
                        L("無法配置 \(endpoint.name) 的 ASRC input bridge。", "Failed to allocate ASRC input bridge for \(endpoint.name).")
                    )
                }
                var callback = AURenderCallbackStruct(
                    inputProc: AMRInputBridgeIOProc,
                    inputProcRefCon: UnsafeMutableRawPointer(bridge)
                )
                try setProperty(
                    unit,
                    id: kAudioOutputUnitProperty_SetInputCallback,
                    scope: kAudioUnitScope_Global,
                    element: 0,
                    value: &callback,
                    operation: L("設定 \(endpoint.name) input callback", "Set input callback for \(endpoint.name)")
                )
                try throwIfError(
                    AudioUnitInitialize(unit),
                    operation: L("初始化 \(endpoint.name) input AUHAL", "Initialize input AUHAL for \(endpoint.name)")
                )
                runningUnits.append(RunningUnit(unit: unit, isPrimaryOutput: false))
                if abs(sourceSampleRate - engineSampleRate) > 0.5 {
                    let converter = try makeInputConverter(
                        bridge: bridge,
                        channels: logicalChannels,
                        sourceSampleRate: sourceSampleRate,
                        engineSampleRate: engineSampleRate,
                        maximumFrames: maximumFrames
                    )
                    runningConverters.append(.init(unit: converter))
                }
                inputDiagnosticSources.append(.init(
                    id: "\(endpoint.device.id)-\(logicalInput)",
                    name: endpoint.name,
                    bridge: bridge,
                    sourceSampleRate: sourceSampleRate,
                    engineSampleRate: engineSampleRate
                ))
                for channel in 0..<logicalChannels {
                    inputLabels.append("\(endpoint.name) · In \(channel + 1) · ASRC")
                }
                logicalInput += logicalChannels
            }

            var logicalOutput = 0
            for (index, endpoint) in outputs.enumerated() where logicalOutput < matrixOutputCount {
                let physicalChannels = endpoint.descriptor.outputChannelCount
                let logicalChannels = min(physicalChannels, matrixOutputCount - logicalOutput)
                let isPrimary = index == 0
                if isPrimary {
                    try setBufferFramesIfSupported(
                        endpoint.device,
                        frames: requestedBufferFrames
                    )
                }
                let unit = try makeOutputUnit(
                    device: endpoint.device,
                    channels: physicalChannels,
                    engineSampleRate: engineSampleRate,
                    maximumFrames: maximumFrames
                )
                guard let bridge = AMRDeviceGraphAddOutput(
                    graph,
                    unit,
                    UInt32(physicalChannels),
                    UInt32(logicalOutput),
                    UInt32(logicalChannels),
                    isPrimary
                ) else {
                    AudioComponentInstanceDispose(unit)
                    throw AudioRouterError.invalidConfiguration(
                        L("無法配置 \(endpoint.descriptor.name) 的 output bridge。", "Failed to allocate output bridge for \(endpoint.descriptor.name).")
                    )
                }
                var callback = AURenderCallbackStruct(
                    inputProc: AMROutputBridgeIOProc,
                    inputProcRefCon: UnsafeMutableRawPointer(bridge)
                )
                try setProperty(
                    unit,
                    id: kAudioUnitProperty_SetRenderCallback,
                    scope: kAudioUnitScope_Input,
                    element: 0,
                    value: &callback,
                    operation: L("設定 \(endpoint.descriptor.name) output callback", "Set output callback for \(endpoint.descriptor.name)")
                )
                try throwIfError(
                    AudioUnitInitialize(unit),
                    operation: L("初始化 \(endpoint.descriptor.name) output AUHAL", "Initialize output AUHAL for \(endpoint.descriptor.name)")
                )
                runningUnits.append(RunningUnit(unit: unit, isPrimaryOutput: isPrimary))
                if isPrimary {
                    registerProcessorOverloadListener(deviceID: endpoint.device.id, graph: graph)
                }
                for channel in 0..<logicalChannels {
                    outputLabels.append("\(endpoint.descriptor.name) · Out \(channel + 1)")
                }
                logicalOutput += logicalChannels
            }

            guard runningUnits.contains(where: \.isPrimaryOutput) else {
                throw AudioRouterError.noOutputSelected
            }

            dsp.reset()
            for item in runningUnits where !item.isPrimaryOutput {
                try throwIfError(
                    AudioOutputUnitStart(item.unit),
                    operation: L("啟動 input/secondary AUHAL", "Start input/secondary AUHAL")
                )
            }
            for item in runningDeviceInputs {
                try item.device.start(IOProcID: item.ioProcID)
            }
            for item in runningUnits where item.isPrimaryOutput {
                try throwIfError(
                    AudioOutputUnitStart(item.unit),
                    operation: L("啟動 engine-clock AUHAL", "Start engine-clock AUHAL")
                )
            }

            return RoutingLayout(
                inputLabels: inputLabels,
                outputLabels: outputLabels
            )
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        _ = stopProgramRecording()
        for item in runningUnits.reversed() {
            AudioOutputUnitStop(item.unit)
        }
        for item in runningUnits.reversed() {
            AudioUnitUninitialize(item.unit)
            AudioComponentInstanceDispose(item.unit)
        }
        runningUnits.removeAll()
        for item in runningDeviceInputs.reversed() {
            try? item.device.stop(IOProcID: item.ioProcID)
            _ = AudioDeviceDestroyIOProcID(item.device.id, item.ioProcID)
        }
        runningDeviceInputs.removeAll()
        for item in runningConverters.reversed() {
            AudioUnitUninitialize(item.unit)
            AudioComponentInstanceDispose(item.unit)
        }
        runningConverters.removeAll()
        inputDiagnosticSources.removeAll()
        deviceDiagnosticSources.removeAll()
        unregisterProcessorOverloadListener()
        if let graph {
            AMRDeviceGraphDestroy(graph)
            self.graph = nil
        }
    }

    func inputDiagnostics() -> [AudioInputRuntimeDiagnostics] {
        inputDiagnosticSources.map { source in
            var value = AMRInputBridgeDiagnostics()
            AMRInputBridgeGetDiagnostics(source.bridge, &value)
            return AudioInputRuntimeDiagnostics(
                id: source.id,
                name: source.name,
                sourceSampleRate: source.sourceSampleRate,
                engineSampleRate: source.engineSampleRate,
                callbackCount: value.callbackCount,
                capturedFrameCount: value.capturedFrameCount,
                nonSilentCallbackCount: value.nonSilentCallbackCount,
                droppedFrameCount: value.droppedFrameCount,
                underrunCount: value.underrunCount,
                availableFrameCount: value.availableFrameCount,
                ringCapacityFrameCount: value.ringCapacityFrameCount,
                lastRenderStatus: value.lastRenderStatus,
                lastConverterStatus: value.lastConverterStatus,
                capturedPeakLinear: value.capturedPeak,
                capturedHeldPeakLinear: value.capturedHeldPeak,
                enginePeakLinear: value.enginePeak,
                engineHeldPeakLinear: value.engineHeldPeak,
                capturedOverRangeCount: value.capturedOverRangeCount,
                capturedNonFiniteCount: value.capturedNonFiniteCount,
                engineOverRangeCount: value.engineOverRangeCount,
                engineNonFiniteCount: value.engineNonFiniteCount
            )
        }
    }

    func deviceControlDiagnostics() -> [AudioDeviceControlRuntimeDiagnostics] {
        let defaultOutputID = try? AudioHardwareSystem.shared.defaultOutputDevice?.id
        return deviceDiagnosticSources.map { source in
            AudioDeviceControlRuntimeDiagnostics(
                id: source.uid,
                name: source.name,
                uid: source.uid,
                selectedAsInput: source.selectedAsInput,
                selectedAsOutput: source.selectedAsOutput,
                isDefaultOutput: defaultOutputID == source.device.id,
                nominalSampleRate: Self.doubleProperty(
                    deviceID: source.device.id,
                    selector: kAudioDevicePropertyNominalSampleRate,
                    scope: kAudioObjectPropertyScopeGlobal
                ),
                actualSampleRate: Self.doubleProperty(
                    deviceID: source.device.id,
                    selector: kAudioDevicePropertyActualSampleRate,
                    scope: kAudioObjectPropertyScopeGlobal
                ),
                virtualMainOutputVolume: Self.floatProperty(
                    deviceID: source.device.id,
                    selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                    scope: kAudioObjectPropertyScopeOutput
                ),
                mainOutputVolume: Self.floatProperty(
                    deviceID: source.device.id,
                    selector: kAudioDevicePropertyVolumeScalar,
                    scope: kAudioObjectPropertyScopeOutput
                ),
                mainOutputMuted: Self.uint32Property(
                    deviceID: source.device.id,
                    selector: kAudioDevicePropertyMute,
                    scope: kAudioObjectPropertyScopeOutput
                ).map { $0 != 0 }
            )
        }
    }

    private static func floatProperty(
        deviceID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> Float? {
        var value: Float = 0
        var address = propertyAddress(selector: selector, scope: scope)
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var size = UInt32(MemoryLayout<Float>.size)
        return AudioObjectGetPropertyData(
            deviceID, &address, 0, nil, &size, &value) == noErr
            && size == UInt32(MemoryLayout<Float>.size) ? value : nil
    }

    private static func doubleProperty(
        deviceID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> Double? {
        var value: Double = 0
        var address = propertyAddress(selector: selector, scope: scope)
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var size = UInt32(MemoryLayout<Double>.size)
        return AudioObjectGetPropertyData(
            deviceID, &address, 0, nil, &size, &value) == noErr
            && size == UInt32(MemoryLayout<Double>.size) ? value : nil
    }

    private static func uint32Property(
        deviceID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var value: UInt32 = 0
        var address = propertyAddress(selector: selector, scope: scope)
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(
            deviceID, &address, 0, nil, &size, &value) == noErr
            && size == UInt32(MemoryLayout<UInt32>.size) ? value : nil
    }

    private static func propertyAddress(
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    @discardableResult
    func applyLoudness(
        configuration: LoudnessRuntimeConfiguration,
        outputRoles: [CalibrationChannelRole],
        sampleRate: Double
    ) -> Bool {
        lastLoudnessApplyFailure = nil
        guard configuration.isValid else {
            return loudnessApplyFailed(L("loudness configuration 不合法", "Invalid loudness configuration"))
        }
        let outputCount = outputRoles.count
        guard outputCount > 0 else {
            return loudnessApplyFailed(L("沒有 output lane", "No output lanes"))
        }
        guard configuration.enabled else {
            guard let graph else {
                return loudnessApplyFailed(L("AUHAL graph 不存在", "AUHAL graph does not exist"))
            }
            for channel in 0..<outputCount {
                guard AMRDeviceGraphSetLoudnessChannelEnabled(
                    graph,
                    UInt32(channel),
                    false
                ) else {
                    return loudnessApplyFailed(L("無法旁路 channel \(channel + 1)", "Failed to bypass channel \(channel + 1)"))
                }
            }
            AMRDeviceGraphSetLoudnessBackend(graph, AMRLoudnessBackendDisabled)
            return true
        }

        let roles = (0..<outputCount).map { index in
            outputRoles.indices.contains(index) ? outputRoles[index] : .fullRangeOther
        }
        let filters = LoudnessFilterDesigner.design(
            configuration: configuration,
            outputRoles: roles,
            sampleRate: sampleRate
        )
        return applyLoudness(configuration: configuration, filters: filters)
    }

    @discardableResult
    func applyLoudness(
        configuration: LoudnessRuntimeConfiguration,
        filters: LoudnessDesignedFilterSet,
        enabledOutputChannels: [Bool]? = nil
    ) -> Bool {
        lastLoudnessApplyFailure = nil
        lastLoudnessCommittedBank = nil
        guard let graph else { return loudnessApplyFailed(L("AUHAL graph 不存在", "AUHAL graph does not exist")) }
        guard configuration.isValid else {
            return loudnessApplyFailed(L("loudness configuration 不合法", "Invalid loudness configuration"))
        }
        let outputCount = filters.firCoefficientsByChannel.count
        guard outputCount > 0 else {
            return loudnessApplyFailed(L("沒有 output filter lane", "No output filter lanes"))
        }
        guard filters.sosCoefficientsByChannel.count == outputCount,
              filters.sosSectionCountsByChannel.count == outputCount else {
            return loudnessApplyFailed(L("FIR／SOS filter lane 數量不一致", "FIR/SOS filter lane count mismatch"))
        }
        let enabledChannels = enabledOutputChannels
            ?? Array(repeating: true, count: outputCount)
        guard enabledChannels.count == outputCount else {
            return loudnessApplyFailed(L("啟用聲道 mask 與 filter lane 數量不一致", "Enabled channel mask and filter lane count mismatch"))
        }
        guard filters.firTapCount >= 2,
              filters.maximumSOSSectionCount > 0,
              filters.sampleRate.isFinite else {
            return loudnessApplyFailed(L("filter taps、SOS section 或 sample rate 不合法", "Invalid filter taps, SOS sections, or sample rate"))
        }
        guard configuration.enabled else {
            for channel in 0..<outputCount {
                guard AMRDeviceGraphSetLoudnessChannelEnabled(
                    graph,
                    UInt32(channel),
                    false
                ) else {
                    return loudnessApplyFailed(L("無法旁路 channel \(channel + 1)", "Failed to bypass channel \(channel + 1)"))
                }
            }
            AMRDeviceGraphSetLoudnessBackend(graph, AMRLoudnessBackendDisabled)
            return true
        }

        switch configuration.backend {
        case .fir:
            let firBank = AMRDeviceGraphBeginLoudnessFIRConfiguration(graph)
            guard firBank != UInt32.max else {
                return loudnessApplyFailed(L("FIR bank transaction 忙碌或沒有可用 bank", "FIR bank transaction busy or no bank available"))
            }
            for channel in 0..<outputCount {
                let coefficients = filters.firCoefficientsByChannel[channel]
                let configured = coefficients.withUnsafeBufferPointer { buffer in
                    AMRDeviceGraphSetLoudnessFIRChannel(
                        graph,
                        firBank,
                        UInt32(channel),
                        buffer.baseAddress!,
                        UInt32(buffer.count)
                    )
                }
                guard configured else {
                    return loudnessApplyFailed(L("FIR channel \(channel + 1) bank 寫入失敗", "Failed to write FIR bank for channel \(channel + 1)"))
                }
            }
            guard AMRDeviceGraphCommitLoudnessFIRConfiguration(graph, firBank) else {
                return loudnessApplyFailed(L("FIR bank commit 失敗", "Failed to commit FIR bank"))
            }
            lastLoudnessCommittedBank = firBank

        case .sosBiquad:
            let sosBank = AMRDeviceGraphBeginLoudnessSOSConfiguration(graph)
            guard sosBank != UInt32.max else {
                return loudnessApplyFailed(L("SOS bank transaction 忙碌或沒有可用 bank", "SOS bank transaction busy or no bank available"))
            }
            for channel in 0..<outputCount {
                let coefficients = filters.sosCoefficientsByChannel[channel]
                let sectionCount = filters.sosSectionCountsByChannel[channel]
                let configured = coefficients.withUnsafeBufferPointer { buffer in
                    AMRDeviceGraphSetLoudnessSOSChannel(
                        graph,
                        sosBank,
                        UInt32(channel),
                        buffer.baseAddress!,
                        UInt32(sectionCount)
                    )
                }
                guard configured else {
                    return loudnessApplyFailed(L("SOS channel \(channel + 1) bank 寫入失敗", "Failed to write SOS bank for channel \(channel + 1)"))
                }
            }
            guard AMRDeviceGraphCommitLoudnessSOSConfiguration(graph, sosBank) else {
                return loudnessApplyFailed(L("SOS bank commit 失敗", "Failed to commit SOS bank"))
            }
            lastLoudnessCommittedBank = sosBank
        }

        for channel in 0..<outputCount {
            guard AMRDeviceGraphSetLoudnessChannelEnabled(
                graph,
                UInt32(channel),
                enabledChannels[channel]
            ) else {
                return loudnessApplyFailed(L("無法啟用 channel \(channel + 1)", "Failed to enable channel \(channel + 1)"))
            }
        }
        let backend: AMRLoudnessBackend = configuration.backend == .fir
            ? AMRLoudnessBackendFIR
            : AMRLoudnessBackendSOSBiquad
        AMRDeviceGraphSetLoudnessBackend(graph, backend)
        return true
    }

    @discardableResult
    private func loudnessApplyFailed(_ message: String) -> Bool {
        lastLoudnessApplyFailure = message
        return false
    }

    func loudnessDiagnostics() -> LoudnessRuntimeDiagnostics {
        guard let graph else { return .init() }
        var raw = AMRLoudnessRuntimeDiagnostics()
        AMRDeviceGraphGetLoudnessDiagnostics(graph, &raw)
        return .init(
            backendRawValue: raw.backend,
            enabledChannelCount: Int(raw.enabledChannelCount),
            currentFIRBank: Int(raw.currentFIRBank),
            currentSOSBank: Int(raw.currentSOSBank),
            targetFIRBank: Int(raw.targetFIRBank),
            targetSOSBank: Int(raw.targetSOSBank),
            pendingFIRBank: Int(raw.pendingFIRBank),
            pendingSOSBank: Int(raw.pendingSOSBank),
            freeFIRBank: Int(raw.freeFIRBank),
            freeSOSBank: Int(raw.freeSOSBank),
            firTapCount: Int(raw.firTapCount),
            sosSectionCount: Int(raw.sosSectionCount),
            transitionFramesRemaining: Int(raw.transitionFramesRemaining),
            processedBlockCount: raw.processedBlockCount,
            nonFiniteSampleCount: raw.nonFiniteSampleCount
        )
    }

    func outputDiagnostics() -> AudioOutputRuntimeDiagnostics? {
        guard let graph else { return nil }
        var value = AMROutputRuntimeDiagnostics()
        AMRDeviceGraphGetOutputDiagnostics(graph, &value)
        return .init(
            sampleRate: value.sampleRate,
            callbackCount: value.callbackCount,
            renderedFrameCount: value.renderedFrameCount,
            deadlineMissCount: value.deadlineMissCount,
            lastFrameCount: value.lastFrameCount,
            lastCallbackNanoseconds: value.lastCallbackNanoseconds,
            peakCallbackNanoseconds: value.peakCallbackNanoseconds,
            totalCallbackNanoseconds: value.totalCallbackNanoseconds,
            lastDeadlineUtilizationPPM: value.lastDeadlineUtilizationPPM,
            peakDeadlineUtilizationPPM: value.peakDeadlineUtilizationPPM,
            processorOverloadCount: value.processorOverloadCount,
            processorOverloadMonitoringAvailable: primaryOverloadListenerDeviceID != nil,
            lastCallbackIntervalNanoseconds: value.lastCallbackIntervalNanoseconds,
            lastCallbackIntervalDeviationNanoseconds:
                value.lastCallbackIntervalDeviationNanoseconds,
            peakCallbackIntervalDeviationNanoseconds:
                value.peakCallbackIntervalDeviationNanoseconds,
            lastInputStageNanoseconds: value.lastInputStageNanoseconds,
            peakInputStageNanoseconds: value.peakInputStageNanoseconds,
            lastMatrixStageNanoseconds: value.lastMatrixStageNanoseconds,
            peakMatrixStageNanoseconds: value.peakMatrixStageNanoseconds,
            lastFIRStageNanoseconds: value.lastFIRStageNanoseconds,
            peakFIRStageNanoseconds: value.peakFIRStageNanoseconds,
            lastPrimaryCopyStageNanoseconds: value.lastPrimaryCopyStageNanoseconds,
            peakPrimaryCopyStageNanoseconds: value.peakPrimaryCopyStageNanoseconds,
            lastShadowStageNanoseconds: value.lastShadowStageNanoseconds,
            peakShadowStageNanoseconds: value.peakShadowStageNanoseconds,
            lastSecondaryStageNanoseconds: value.lastSecondaryStageNanoseconds,
            peakSecondaryStageNanoseconds: value.peakSecondaryStageNanoseconds
        )
    }

    func outputDeadlineMissEvents() -> [AudioOutputDeadlineMissEvent] {
        guard let graph else { return [] }
        var raw = Array(
            repeating: AMRDeadlineMissEvent(),
            count: Int(AMR_MAX_DEADLINE_MISS_EVENTS)
        )
        let copied = raw.withUnsafeMutableBufferPointer { buffer in
            AMRDeviceGraphCopyDeadlineMissEvents(
                graph, buffer.baseAddress, UInt32(buffer.count))
        }
        return raw.prefix(Int(copied)).map {
            AudioOutputDeadlineMissEvent(
                sequence: $0.sequence,
                callbackIndex: $0.callbackIndex,
                callbackStartHostTime: $0.callbackStartHostTime,
                callbackNanoseconds: $0.callbackNanoseconds,
                deadlineNanoseconds: $0.deadlineNanoseconds,
                utilizationPPM: $0.utilizationPPM,
                inputStageNanoseconds: $0.inputStageNanoseconds,
                matrixStageNanoseconds: $0.matrixStageNanoseconds,
                firStageNanoseconds: $0.firStageNanoseconds,
                primaryCopyStageNanoseconds: $0.primaryCopyStageNanoseconds,
                shadowStageNanoseconds: $0.shadowStageNanoseconds,
                secondaryStageNanoseconds: $0.secondaryStageNanoseconds
            )
        }
    }

    func startProgramRecording(device: AudioHardwareDevice, microphoneUID: String,
                               microphoneChannels: Int, microphoneChannel: Int,
                               outputs: [Int], seconds: Double, outputRate: Double) throws -> ProgramRecordingPlan {
        guard let graph, programRecorder == nil, !outputs.isEmpty,
              outputs.allSatisfy({ (0..<64).contains($0) }), (0..<microphoneChannels).contains(microphoneChannel) else {
            throw ProgramRecordingError(
                L("請先完成上一份錄音，並確認輸出與麥克風聲道。", "Please finish the previous recording first and verify the output and microphone channels.")
            )
        }
        let microphoneRate = try device.nominalSampleRate
        let indices = outputs.map(UInt32.init)
        let recorder = indices.withUnsafeBufferPointer {
            AMRProgramRecorderCreate(outputRate, microphoneRate, seconds, $0.baseAddress!, UInt32($0.count),
                UInt32(microphoneChannels), UInt32(microphoneChannel), 8192, 128 * 1024 * 1024)
        }
        guard let recorder else {
            throw ProgramRecordingError(
                L("錄音容量超過 128 MiB 或設定無效。請減少輸出聲道或縮短時間。", "Recording buffer exceeds 128 MiB or settings are invalid. Reduce output channels or shorten duration.")
            )
        }
        var unit: AudioUnit?
        var attached = false
        do {
            let microphone = try makeInputUnit(device: device, channels: microphoneChannels,
                sourceSampleRate: microphoneRate, maximumFrames: 8192)
            unit = microphone
            AMRProgramRecorderSetMicrophoneUnit(recorder, microphone)
            var callback = AURenderCallbackStruct(inputProc: AMRProgramRecorderMicrophoneIOProc,
                inputProcRefCon: UnsafeMutableRawPointer(recorder))
            try setProperty(microphone, id: kAudioOutputUnitProperty_SetInputCallback,
                scope: kAudioUnitScope_Global, element: 0, value: &callback,
                operation: L("設定量測麥克風錄音 callback", "Set measurement microphone recording callback"))
            try throwIfError(AudioUnitInitialize(microphone), operation: L("初始化錄音麥克風", "Initialize recording microphone"))
            let plan = ProgramRecordingPlan(requestedSeconds: seconds, outputSampleRate: outputRate,
                microphoneSampleRate: microphoneRate, outputs: outputs, microphoneUID: microphoneUID,
                microphoneChannel: microphoneChannel, startedHostTime: mach_absolute_time())
            guard AMRDeviceGraphAttachProgramRecorder(graph, recorder) else {
                throw ProgramRecordingError(
                    L("目前輸出圖無法掛接錄音，請等待前一次錄音停止。", "Cannot attach recording to the current output graph; wait for the previous recording to stop.")
                )
            }
            attached = true
            try throwIfError(AudioOutputUnitStart(microphone), operation: L("開始量測麥克風錄音", "Start measurement microphone recording"))
            programRecorder = recorder; programMicrophoneUnit = microphone; programRecordingPlan = plan
            return plan
        } catch {
            AMRProgramRecorderRequestStop(recorder)
            if let unit { AudioOutputUnitStop(unit); AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit) }
            AMRProgramRecorderSetMicrophoneStopped(recorder)
            if attached { _ = AMRDeviceGraphDetachProgramRecorder(graph, recorder) }
            AMRProgramRecorderRelease(recorder)
            throw error
        }
    }

    @discardableResult func stopProgramRecording() -> Bool {
        guard let recorder = programRecorder else { return true }
        AMRProgramRecorderRequestStop(recorder)
        if let microphone = programMicrophoneUnit {
            AudioOutputUnitStop(microphone); AudioUnitUninitialize(microphone); AudioComponentInstanceDispose(microphone)
            programMicrophoneUnit = nil
        }
        AMRProgramRecorderSetMicrophoneStopped(recorder)
        return AMRDeviceGraphDetachProgramRecorder(graph, recorder)
    }
    func programRecordingDiagnostics() -> ProgramRecordingDiagnostics? {
        guard let recorder = programRecorder else { return nil }
        var raw = AMRProgramRecordingDiagnostics(); AMRProgramRecorderGetDiagnostics(recorder, &raw)
        return ProgramRecordingDiagnostics(raw)
    }
    func takeProgramRecordingBuffer() -> ProgramRecordingBuffer? {
        guard let recorder = programRecorder, let plan = programRecordingPlan,
              programRecordingDiagnostics()?.isReady == true else { return nil }
        let buffer = ProgramRecordingBuffer(handle: recorder, plan: plan)
        AMRProgramRecorderRelease(recorder)
        programRecorder = nil; programRecordingPlan = nil
        return buffer
    }

    func startIncidentCapture(inputChannel: Int, outputChannel: Int) -> Bool {
        guard let graph, inputChannel >= 0, outputChannel >= 0 else { return false }
        return AMRDeviceGraphStartIncidentCapture(
            graph, UInt32(inputChannel), UInt32(outputChannel))
    }

    func freezeIncidentCapture() -> Bool {
        guard let graph else { return false }
        return AMRDeviceGraphFreezeIncidentCapture(graph)
    }

    func incidentCaptureDiagnostics() -> AudioIncidentCaptureDiagnostics {
        var raw = AMRIncidentCaptureDiagnostics()
        AMRDeviceGraphGetIncidentCaptureDiagnostics(graph, &raw)
        let state: AudioIncidentCaptureState
        switch raw.state {
        case UInt32(AMRIncidentCaptureStateIdle.rawValue): state = .idle
        case UInt32(AMRIncidentCaptureStateRecording.rawValue): state = .recording
        case UInt32(AMRIncidentCaptureStateFreezeRequested.rawValue): state = .freezeRequested
        case UInt32(AMRIncidentCaptureStateFrozen.rawValue): state = .frozen
        default: state = .unavailable
        }
        return .init(
            state: state,
            inputChannel: Int(raw.inputChannel),
            outputChannel: Int(raw.outputChannel),
            capacityFrames: Int(raw.capacityFrames),
            validFrames: Int(raw.validFrames),
            sampleRate: raw.sampleRate,
            outputCapturedFromHardwareBuffer: raw.outputCapturedFromHardwareBuffer
        )
    }

    func copyIncidentCapture() -> AudioIncidentCaptureSnapshot? {
        guard let graph else { return nil }
        let diagnostics = incidentCaptureDiagnostics()
        guard diagnostics.state == .frozen, diagnostics.validFrames > 0 else { return nil }
        var input = Array(repeating: Float.zero, count: diagnostics.validFrames)
        var output = Array(repeating: Float.zero, count: diagnostics.validFrames)
        let copied = input.withUnsafeMutableBufferPointer { inputBuffer in
            output.withUnsafeMutableBufferPointer { outputBuffer in
                AMRDeviceGraphCopyIncidentCapture(
                    graph,
                    inputBuffer.baseAddress,
                    outputBuffer.baseAddress,
                    UInt32(diagnostics.validFrames)
                )
            }
        }
        guard copied > 0 else { return nil }
        input.removeSubrange(Int(copied)..<input.count)
        output.removeSubrange(Int(copied)..<output.count)
        return .init(
            sampleRate: diagnostics.sampleRate,
            inputChannel: diagnostics.inputChannel,
            outputChannel: diagnostics.outputChannel,
            outputCapturedFromHardwareBuffer:
                diagnostics.outputCapturedFromHardwareBuffer,
            inputSamples: input,
            outputSamples: output
        )
    }

    func startShadowIOProcProbe(
        backend: FIRShadowProbeBackend,
        targetCallbackCount: Int
    ) -> Bool {
        guard let graph, targetCallbackCount > 0, targetCallbackCount <= 8_192 else { return false }
        return AMRDeviceGraphStartShadowProbe(
            graph, backend.cValue, UInt32(targetCallbackCount))
    }

    func shadowIOProcProbeSnapshot() -> FIRShadowIOProcProbeSnapshot? {
        guard let graph else { return nil }
        var raw = AMRShadowProbeDiagnostics()
        AMRDeviceGraphGetShadowProbeDiagnostics(graph, &raw)
        let state: FIRShadowProbeRunState
        switch raw.state {
        case UInt32(AMRShadowProbeStateIdle.rawValue): state = .idle
        case UInt32(AMRShadowProbeStateRunning.rawValue): state = .running
        case UInt32(AMRShadowProbeStateComplete.rawValue): state = .complete
        default: state = .unavailable
        }
        let backend: FIRShadowProbeBackend = raw.backend
            == UInt32(AMRFIRComplexMACBackendVDSP.rawValue)
            ? .vdsp : .scalar
        var probeDurations: [UInt64] = []
        var fullDurations: [UInt64] = []
        if state == .complete && raw.completedCallbackCount > 0 {
            probeDurations = Array(repeating: 0, count: Int(raw.completedCallbackCount))
            fullDurations = Array(repeating: 0, count: Int(raw.completedCallbackCount))
            let copied = probeDurations.withUnsafeMutableBufferPointer { probeBuffer in
                fullDurations.withUnsafeMutableBufferPointer { fullBuffer in
                    AMRDeviceGraphCopyShadowProbeDurations(
                        graph,
                        probeBuffer.baseAddress,
                        fullBuffer.baseAddress,
                        raw.completedCallbackCount
                    )
                }
            }
            probeDurations = Array(probeDurations.prefix(Int(copied)))
            fullDurations = Array(fullDurations.prefix(Int(copied)))
        }
        return .init(
            state: state,
            backend: backend,
            targetCallbackCount: Int(raw.targetCallbackCount),
            completedCallbackCount: Int(raw.completedCallbackCount),
            deadlineMissCount: raw.deadlineMissCount,
            nonFiniteSampleCount: raw.nonFiniteSampleCount,
            frameCapacityExceededCount: raw.frameCapacityExceededCount,
            lastFrameCount: Int(raw.lastFrameCount),
            sampleRate: raw.sampleRate,
            probeDurationsNanoseconds: probeDurations,
            fullCallbackDurationsNanoseconds: fullDurations,
            firstFrameCount: Int(raw.firstFrameCount)
        )
    }

    func setPlaybackFIRWetMix(_ target: Float, rampFrames: Int) {
        guard let graph else { return }
        AMRDeviceGraphSetPlaybackFIRWetMix(
            graph, target, UInt32(max(0, rampFrames)))
    }

    func emergencyDryPlaybackFIR() {
        guard let graph else { return }
        AMRDeviceGraphEmergencyDryPlaybackFIR(graph)
    }

    func installPlaybackFIRCandidate(
        _ deployment: FIRPlaybackDeployment,
        crossfadeFrames: Int
    ) -> Bool {
        guard let graph, crossfadeFrames > 0,
              let bank = deployment.makeBank() else { return false }
        // A third bank supersedes the one-level rollback history. Reclamation is
        // deliberately performed here on the control thread, never in IOProc.
        if let retired = AMRDeviceGraphCollectRetiredPlaybackFIRBank(graph) {
            AMRFIRBankDestroy(retired)
        }
        let indices = deployment.logicalOutputIndices
        let installed = indices.withUnsafeBufferPointer {
            AMRDeviceGraphInstallPlaybackFIRCandidate(
                graph,
                bank,
                $0.baseAddress!,
                UInt32($0.count),
                UInt32(crossfadeFrames)
            )
        }
        if !installed { AMRFIRBankDestroy(bank) }
        return installed
    }

    func cancelPlaybackFIRHotSwap() -> Bool {
        guard let graph else { return false }
        return AMRDeviceGraphCancelPlaybackFIRHotSwap(graph)
    }

    func rollbackPlaybackFIRBank(crossfadeFrames: Int) -> Bool {
        guard let graph, crossfadeFrames > 0 else { return false }
        return AMRDeviceGraphRollbackPlaybackFIRBank(
            graph, UInt32(crossfadeFrames))
    }

    func collectRetiredPlaybackFIRBank() {
        guard let graph,
              let retired = AMRDeviceGraphCollectRetiredPlaybackFIRBank(graph) else { return }
        AMRFIRBankDestroy(retired)
    }

    func setOutputTrim(output: Int, linearGain: Float, rampFrames: Int) -> Bool {
        guard let graph, output >= 0, rampFrames > 0 else { return false }
        return AMRDeviceGraphSetOutputTrim(
            graph, UInt32(output), linearGain, UInt32(rampFrames))
    }

    func setOutputTrimSnapshot(linearGains: [Float], rampFrames: Int) -> Bool {
        guard let graph, !linearGains.isEmpty, rampFrames > 0 else { return false }
        return linearGains.withUnsafeBufferPointer { values in
            AMRDeviceGraphSetOutputTrimSnapshot(
                graph,
                values.baseAddress!,
                UInt32(values.count),
                UInt32(rampFrames)
            )
        }
    }

    func outputPeakProtectionActivity(outputs: [Int]) -> UInt64 {
        guard let graph else { return 0 }
        return outputs.reduce(UInt64(0)) { total, output in
            var limited: UInt64 = 0
            var gated: UInt64 = 0
            AMRDeviceGraphGetLFEProtectionDiagnostics(graph, UInt32(output), &limited, &gated, nil, nil)
            return total &+ limited &+ gated
        }
    }

    func outputTrimDiagnostics(outputCount: Int) -> [OutputLevelTrimRuntimeDiagnostics] {
        guard let graph, outputCount > 0 else { return [] }
        let generation = AMRDeviceGraphGetOutputTrimSnapshotGeneration(graph)
        return (0..<outputCount).map { output in
            var flow = AMRAudioFlowChannelDiagnostics()
            AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, UInt32(output), &flow)
            var limited: UInt64 = 0
            var gated: UInt64 = 0
            var reduction: Float = 0
            var mode: UInt32 = 0
            AMRDeviceGraphGetLFEProtectionDiagnostics(graph, UInt32(output), &limited, &gated, &reduction, &mode)
            return OutputLevelTrimRuntimeDiagnostics(
                currentLinearGain: AMRDeviceGraphGetOutputTrim(graph, UInt32(output), false),
                targetLinearGain: AMRDeviceGraphGetOutputTrim(graph, UInt32(output), true),
                postTrimPeakLinear: flow.postTrimPeak,
                postTrimHeldPeakLinear: flow.postTrimHeldPeak,
                snapshotGeneration: generation,
                callbackIndex: flow.callbackIndex,
                rawMatrixPeakLinear: flow.rawMatrixPeak,
                correctedMatrixPeakLinear: flow.correctedMatrixPeak,
                postFIRPeakLinear: flow.postFIRPeak,
                rawMatrixHeldPeakLinear: flow.rawMatrixHeldPeak,
                correctedMatrixHeldPeakLinear: flow.correctedMatrixHeldPeak,
                postFIRHeldPeakLinear: flow.postFIRHeldPeak,
                matrixOverRangeCount: flow.matrixOverRangeCount,
                timingOverRangeCount: flow.timingOverRangeCount,
                firBypassMismatchCount: flow.firBypassMismatchCount,
                trimViolationCount: flow.trimViolationCount,
                hardwareCopyMismatchCount: flow.hardwareCopyMismatchCount,
                hardwareOverRangeCount: flow.hardwareOverRangeCount,
                hardwareNonFiniteCount: flow.hardwareNonFiniteCount,
                outputUnderrunCount: flow.outputUnderrunCount,
                outputDroppedFrameCount: flow.outputDroppedFrameCount,
                hardwareBufferPeakLinear: flow.hardwareBufferPeak,
                hardwareBufferHeldPeakLinear: flow.hardwareBufferHeldPeak,
                lfeLimitedSampleCount: limited,
                lfeGatedBlockCount: gated,
                lfeReductionDB: reduction,
                lfeProtectionMode: mode,
                integratedBassHeadroom: flow.integratedBassHeadroom
            )
        }
    }

    func resetOutputPostTrimHeldPeaks() {
        inputDiagnosticSources.forEach { AMRInputBridgeResetFlowDiagnostics($0.bridge) }
        AMRDeviceGraphResetOutputPostTrimHeldPeaks(graph)
    }

    func setLFEPlaybackSnapshot(linearGains: [Float], modes: [UInt32], rampFrames: Int) -> Bool {
        guard let graph, linearGains.count == modes.count, !modes.isEmpty, rampFrames > 0 else { return false }
        return linearGains.withUnsafeBufferPointer { gains in
            modes.withUnsafeBufferPointer { flags in
                AMRDeviceGraphSetLFEPlaybackSnapshot(graph, gains.baseAddress!, flags.baseAddress!,
                    UInt32(gains.count), UInt32(rampFrames), false)
            }
        }
    }

    func outputTrimsSettled(outputCount: Int) -> Bool {
        guard let graph else { return false }
        return (0..<outputCount).allSatisfy {
            abs(AMRDeviceGraphGetOutputTrim(graph, UInt32($0), false)
                - AMRDeviceGraphGetOutputTrim(graph, UInt32($0), true)) < 0.000001
        }
    }

    func clearOutputTrims(rampFrames: Int) {
        guard let graph, rampFrames > 0 else { return }
        AMRDeviceGraphClearOutputTrims(graph, UInt32(rampFrames))
    }

    func playbackFIRDiagnostics() -> FIRPlaybackRuntimeDiagnostics {
        var raw = AMRPlaybackFIRDiagnostics()
        AMRDeviceGraphGetPlaybackFIRDiagnostics(graph, &raw)
        return .init(
            installed: raw.installed,
            laneCount: Int(raw.laneCount),
            latencySamples: Int(raw.latencySamples),
            currentWetMix: Double(raw.currentWetMix),
            targetWetMix: Double(raw.targetWetMix),
            automaticDryFallbackCount: raw.automaticDryFallbackCount,
            overloadSampleCount: raw.overloadSampleCount,
            nonFiniteSampleCount: raw.nonFiniteSampleCount,
            estimatedInterSampleOverloadCount:
                raw.estimatedInterSampleOverloadCount,
            protectionFallbackCount: raw.protectionFallbackCount
        )
    }

    func playbackFIRHotSwapDiagnostics() -> FIRPlaybackHotSwapRuntimeDiagnostics {
        var raw = AMRPlaybackFIRHotSwapDiagnostics()
        AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &raw)
        let state: FIRPlaybackHotSwapState
        switch raw.state {
        case UInt32(AMRPlaybackFIRHotSwapStateStable.rawValue): state = .stable
        case UInt32(AMRPlaybackFIRHotSwapStatePreparing.rawValue): state = .preparing
        case UInt32(AMRPlaybackFIRHotSwapStateWarming.rawValue): state = .warming
        case UInt32(AMRPlaybackFIRHotSwapStateCrossfading.rawValue): state = .crossfading
        case UInt32(AMRPlaybackFIRHotSwapStateCanceling.rawValue): state = .canceling
        default: state = .unavailable
        }
        return .init(
            state: state,
            activeSlot: Int(raw.activeSlot),
            candidateInstalled: raw.candidateInstalled,
            rollbackBankAvailable: raw.rollbackBankAvailable,
            rollbackTransaction: raw.rollbackTransaction,
            warmupFramesRemaining: Int(raw.warmupFramesRemaining),
            crossfadeFramesRemaining: Int(raw.crossfadeFramesRemaining),
            bankBMix: Double(raw.bankBMix),
            generation: raw.generation,
            completedSwapCount: raw.completedSwapCount,
            canceledSwapCount: raw.canceledSwapCount,
            failedSwapCount: raw.failedSwapCount
        )
    }

    private func makeInputUnit(
        device: AudioHardwareDevice,
        channels: Int,
        sourceSampleRate: Double,
        maximumFrames: UInt32
    ) throws -> AudioUnit {
        let unit = try makeHALUnit()
        do {
            var enabled: UInt32 = 1
            var disabled: UInt32 = 0
            try setProperty(unit, id: kAudioOutputUnitProperty_EnableIO, scope: kAudioUnitScope_Input, element: 1, value: &enabled, operation: L("啟用 AUHAL input", "Enable AUHAL input"))
            try setProperty(unit, id: kAudioOutputUnitProperty_EnableIO, scope: kAudioUnitScope_Output, element: 0, value: &disabled, operation: L("停用 AUHAL output", "Disable AUHAL output"))
            var deviceID = device.id
            try setProperty(unit, id: kAudioOutputUnitProperty_CurrentDevice, scope: kAudioUnitScope_Global, element: 0, value: &deviceID, operation: L("選擇 input device", "Select input device"))
            var format = Self.clientFormat(sampleRate: sourceSampleRate, channels: channels)
            try setProperty(unit, id: kAudioUnitProperty_StreamFormat, scope: kAudioUnitScope_Output, element: 1, value: &format, operation: L("設定 input 原生 client format", "Set native input client format"))
            var maxFrames = maximumFrames
            try setProperty(unit, id: kAudioUnitProperty_MaximumFramesPerSlice, scope: kAudioUnitScope_Global, element: 0, value: &maxFrames, operation: L("設定 input maximum frames", "Set input maximum frames"))
            return unit
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    private func makeInputConverter(
        bridge: OpaquePointer,
        channels: Int,
        sourceSampleRate: Double,
        engineSampleRate: Double,
        maximumFrames: UInt32
    ) throws -> AudioUnit {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_FormatConverter,
            componentSubType: kAudioUnitSubType_AUConverter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw AudioRouterError.invalidConfiguration(L("找不到 Apple AUConverter component。", "Apple AUConverter component not found."))
        }
        var converter: AudioUnit?
        try throwIfError(
            AudioComponentInstanceNew(component, &converter),
            operation: L("建立 input AUConverter", "Create input AUConverter")
        )
        guard let converter else {
            throw AudioRouterError.invalidConfiguration(L("Core Audio 沒有回傳 AUConverter instance。", "Core Audio did not return an AUConverter instance."))
        }
        do {
            var sourceFormat = Self.clientFormat(sampleRate: sourceSampleRate, channels: channels)
            try setProperty(converter, id: kAudioUnitProperty_StreamFormat, scope: kAudioUnitScope_Input, element: 0, value: &sourceFormat, operation: L("設定 AUConverter input format", "Set AUConverter input format"))
            var engineFormat = Self.clientFormat(sampleRate: engineSampleRate, channels: channels)
            try setProperty(converter, id: kAudioUnitProperty_StreamFormat, scope: kAudioUnitScope_Output, element: 0, value: &engineFormat, operation: L("設定 AUConverter output format", "Set AUConverter output format"))
            var maxFrames = maximumFrames
            try setProperty(converter, id: kAudioUnitProperty_MaximumFramesPerSlice, scope: kAudioUnitScope_Global, element: 0, value: &maxFrames, operation: L("設定 AUConverter maximum frames", "Set AUConverter maximum frames"))
            var callback = AURenderCallbackStruct(
                inputProc: AMRInputConverterPullIOProc,
                inputProcRefCon: UnsafeMutableRawPointer(bridge)
            )
            try setProperty(converter, id: kAudioUnitProperty_SetRenderCallback, scope: kAudioUnitScope_Input, element: 0, value: &callback, operation: L("設定 AUConverter pull callback", "Set AUConverter pull callback"))
            try throwIfError(AudioUnitInitialize(converter), operation: L("初始化 input AUConverter", "Initialize input AUConverter"))
            guard AMRInputBridgeSetConverter(bridge, converter) else {
                throw AudioRouterError.invalidConfiguration(L("無法連接 input AUConverter bridge。", "Failed to attach input AUConverter bridge."))
            }
            return converter
        } catch {
            AudioComponentInstanceDispose(converter)
            throw error
        }
    }

    private func makeOutputUnit(
        device: AudioHardwareDevice,
        channels: Int,
        engineSampleRate: Double,
        maximumFrames: UInt32
    ) throws -> AudioUnit {
        let unit = try makeHALUnit()
        do {
            var disabled: UInt32 = 0
            try setProperty(unit, id: kAudioOutputUnitProperty_EnableIO, scope: kAudioUnitScope_Input, element: 1, value: &disabled, operation: L("停用 output AUHAL input", "Disable output AUHAL input"))
            var deviceID = device.id
            try setProperty(unit, id: kAudioOutputUnitProperty_CurrentDevice, scope: kAudioUnitScope_Global, element: 0, value: &deviceID, operation: L("選擇 output device", "Select output device"))
            var format = Self.clientFormat(sampleRate: engineSampleRate, channels: channels)
            try setProperty(unit, id: kAudioUnitProperty_StreamFormat, scope: kAudioUnitScope_Input, element: 0, value: &format, operation: L("設定 output ASRC client format", "Set output ASRC client format"))
            var maxFrames = maximumFrames
            try setProperty(unit, id: kAudioUnitProperty_MaximumFramesPerSlice, scope: kAudioUnitScope_Global, element: 0, value: &maxFrames, operation: L("設定 output maximum frames", "Set output maximum frames"))
            return unit
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    private func makeHALUnit() throws -> AudioUnit {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw AudioRouterError.invalidConfiguration(L("找不到 Apple AUHAL component。", "Apple AUHAL component not found."))
        }
        var unit: AudioUnit?
        try throwIfError(AudioComponentInstanceNew(component, &unit), operation: L("建立 AUHAL instance", "Create AUHAL instance"))
        guard let unit else {
            throw AudioRouterError.invalidConfiguration(L("Core Audio 沒有回傳 AUHAL instance。", "Core Audio did not return an AUHAL instance."))
        }
        return unit
    }

    private static func clientFormat(sampleRate: Double, channels: Int) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: UInt32(MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
    }

    private func setBufferFramesIfSupported(_ device: AudioHardwareDevice, frames: Int) throws {
        let range = try device.bufferFrameSizeRange
        if Double(frames) >= range.mMinimum, Double(frames) <= range.mMaximum {
            try device.setBufferFrameSize(frames)
        }
    }

    private func registerProcessorOverloadListener(
        deviceID: AudioObjectID,
        graph: OpaquePointer
    ) {
        unregisterProcessorOverloadListener()
        for scope in [kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyScopeOutput] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDeviceProcessorOverload,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            let status = AudioObjectAddPropertyListener(
                deviceID,
                &address,
                audioMatrixProcessorOverloadListener,
                UnsafeMutableRawPointer(graph)
            )
            if status == noErr {
                primaryOverloadListenerDeviceID = deviceID
                primaryOverloadListenerAddress = address
                return
            }
        }
    }

    private func unregisterProcessorOverloadListener() {
        guard let deviceID = primaryOverloadListenerDeviceID,
              var address = primaryOverloadListenerAddress,
              let graph else {
            primaryOverloadListenerDeviceID = nil
            primaryOverloadListenerAddress = nil
            return
        }
        _ = AudioObjectRemovePropertyListener(
            deviceID,
            &address,
            audioMatrixProcessorOverloadListener,
            UnsafeMutableRawPointer(graph)
        )
        primaryOverloadListenerDeviceID = nil
        primaryOverloadListenerAddress = nil
    }

    private func setProperty<T>(
        _ unit: AudioUnit,
        id: AudioUnitPropertyID,
        scope: AudioUnitScope,
        element: AudioUnitElement,
        value: inout T,
        operation: String
    ) throws {
        let status = withUnsafeBytes(of: &value) { bytes in
            AudioUnitSetProperty(
                unit,
                id,
                scope,
                element,
                bytes.baseAddress,
                UInt32(bytes.count)
            )
        }
        try throwIfError(status, operation: operation)
    }

    deinit {
        stop()
        if let programRecorder { AMRProgramRecorderRelease(programRecorder) }
    }
}
