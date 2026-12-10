import CoreAudio
import Foundation

public struct AppRouteRuntimeStatus: Equatable, Sendable {
    public let isRunning: Bool
    public let message: String

    public init(isRunning: Bool, message: String) {
        self.isRunning = isRunning
        self.message = message
    }
}

/// Captures each directly-routed application, mutes its original path, and
/// replays the stereo signal to one selected hardware output.
public final class AppDirectRoutingController: @unchecked Sendable {
    private struct Signature: Hashable {
        let processObjectIDs: [AudioObjectID]
        let outputUIDs: [String]
        let sampleRate: Double
        let bufferFrames: Int
        let gainTrimDB: Double
    }

    private final class Session {
        let signature: Signature
        private let tapController = ProcessTapController()
        private let tapInputController = TapInputDeviceController()
        private let dsp: MatrixDSP
        private let router: AUHALRouter
        private var lastAudibleTime: TimeInterval = 0
        private var lastObservedRenderCount: UInt64 = 0
        private var captureSampleRate: Double = 0
        private var playbackSampleRate: Double = 0
        private let routeGain: Float
        private let routeTrimDB: Double

        init(
            route: AppRouteConfiguration,
            process: AudioProcessDescriptor,
            outputs: [AudioDeviceDescriptor],
            sampleRate: Double,
            bufferFrames: Int
        ) throws {
            signature = Signature(
                processObjectIDs: process.processObjectIDs,
                outputUIDs: outputs.map(\.uid),
                sampleRate: sampleRate,
                bufferFrames: bufferFrames,
                gainTrimDB: min(12, max(-24, route.gainTrimDB))
            )
            dsp = try MatrixDSP()
            router = AUHALRouter(dsp: dsp)
            routeTrimDB = min(12, max(-24, route.gainTrimDB))
            routeGain = Float(pow(10, routeTrimDB / 20))
            playbackSampleRate = sampleRate

            do {
                let taps = try tapController.createTaps(
                    selectedBundleIDs: [route.bundleID],
                    availableProcesses: [process],
                    redirect: true
                )
                guard let input = try tapInputController.create(taps: taps) else {
                    throw AudioRouterError.tapCreationFailed(process.name)
                }
                captureSampleRate = try input.device.nominalSampleRate
                let endpoints = try outputs.map { descriptor in
                    guard let device = try AudioHardwareSystem.shared.device(forUID: descriptor.uid) else {
                        throw AudioRouterError.noMatchingDevice(descriptor.uid)
                    }
                    return (device: device, descriptor: descriptor)
                }
                let inputCount = min(routerMaximumChannelCount, input.channelCount)
                let outputCount = min(
                    routerMaximumChannelCount,
                    outputs.reduce(0) { $0 + $1.outputChannelCount }
                )
                try dsp.configure(inputCount: inputCount, outputCount: outputCount)
                dsp.setAllGains(
                    Self.stereoMirrorGains(
                        inputCount: inputCount,
                        outputs: outputs,
                        outputCount: outputCount,
                        routeGain: routeGain
                    ),
                    inputCount: inputCount,
                    outputCount: outputCount,
                    maximumLinearGain: Float(pow(10.0, 12.0 / 20.0))
                )
                _ = try router.start(
                    inputs: [input],
                    outputs: endpoints,
                    // The selected playback device owns the engine clock. When
                    // the tap rate differs, AUHALRouter inserts one AUConverter
                    // on the capture side before the matrix.
                    engineSampleRate: playbackSampleRate,
                    requestedBufferFrames: bufferFrames
                )
            } catch {
                stop()
                throw error
            }
        }

        func stop() {
            router.stop()
            tapInputController.destroy()
            tapController.destroyTaps()
        }

        var status: AppRouteRuntimeStatus {
            let renderCount = dsp.renderCount
            let peak = max(dsp.inputPeak(channel: 0), dsp.inputPeak(channel: 1))
            if renderCount == 0 {
                return .init(isRunning: false, message: L("等待 output callback", "Waiting for output callback"))
            }
            if renderCount != lastObservedRenderCount {
                lastObservedRenderCount = renderCount
                if peak >= 0.000_01 {
                    lastAudibleTime = ProcessInfo.processInfo.systemUptime
                }
            }
            if ProcessInfo.processInfo.systemUptime - lastAudibleTime > 1.5 {
                return .init(isRunning: false, message: L("Tap 已啟動，但目前收到靜音", "Tap active, currently receiving silence"))
            }
            let heldPeak = max(peak, 0.000_01)
            let rateText = String(format: "%.1f", captureSampleRate / 1_000)
            let playbackRateText = String(format: "%.1f", playbackSampleRate / 1_000)
            let ratePath = abs(captureSampleRate - playbackSampleRate) > 0.5
                ? "\(rateText)→\(playbackRateText) kHz"
                : "\(rateText) kHz"
            let trimText = abs(routeTrimDB) >= 0.05
                ? " · Trim \(String(format: "%+.1f", routeTrimDB)) dB"
                : " · Trim 0 dB"
            let peakDBFS = Int(20 * log10(Double(heldPeak)))
            return .init(
                isRunning: true,
                message: L(
                    "正在輸出 · \(ratePath)\(trimText) · Tap \(peakDBFS) dBFS",
                    "Outputting · \(ratePath)\(trimText) · Tap \(peakDBFS) dBFS"
                )
            )
        }

        private static func stereoMirrorGains(
            inputCount: Int,
            outputs: [AudioDeviceDescriptor],
            outputCount: Int,
            routeGain: Float
        ) -> [Float] {
            var gains = Array(repeating: Float.zero, count: inputCount * outputCount)
            var outputOffset = 0
            for device in outputs where outputOffset < outputCount {
                let channels = min(device.outputChannelCount, outputCount - outputOffset)
                if channels == 1 {
                    gains[outputOffset * inputCount] = (inputCount > 1 ? 0.5 : 1) * routeGain
                    if inputCount > 1 { gains[outputOffset * inputCount + 1] = 0.5 * routeGain }
                } else if channels > 1 {
                    gains[outputOffset * inputCount] = routeGain
                    gains[(outputOffset + 1) * inputCount + min(1, inputCount - 1)] = routeGain
                }
                outputOffset += channels
            }
            return gains
        }

        deinit { stop() }
    }

    private let queue = DispatchQueue(label: "com.example.AudioMatrixRouter.app-routing", qos: .userInitiated)
    private let generationLock = NSLock()
    private var generation = 0
    private var sessions: [String: Session] = [:]

    public init() {}

    public func apply(
        routes: [AppRouteConfiguration],
        processes: [AudioProcessDescriptor],
        devices: [AudioDeviceDescriptor],
        sampleRate _: Double,
        bufferFrames: Int,
        completion: @escaping ([String: AppRouteRuntimeStatus]) -> Void
    ) {
        generationLock.lock()
        generation += 1
        let requestGeneration = generation
        generationLock.unlock()

        queue.async { [weak self] in
            guard let self, self.isCurrent(requestGeneration) else { return }
            var statuses: [String: AppRouteRuntimeStatus] = [:]
            let directRoutes = routes.filter { $0.isEnabled && $0.mode == .direct }
            let desiredIDs = Set(directRoutes.map(\.bundleID))

            for bundleID in self.sessions.keys where !desiredIDs.contains(bundleID) {
                self.sessions.removeValue(forKey: bundleID)?.stop()
            }

            for route in directRoutes {
                guard self.isCurrent(requestGeneration) else { return }
                guard let process = processes.first(where: { $0.bundleID == route.bundleID }) else {
                    self.sessions.removeValue(forKey: route.bundleID)?.stop()
                    statuses[route.bundleID] = .init(isRunning: false, message: L("等待 App 播放音訊", "Waiting for app audio"))
                    continue
                }
                guard let outputUID = route.outputDeviceUIDs.first,
                      let output = devices.first(where: {
                          $0.uid == outputUID && $0.outputChannelCount > 0
                      }) else {
                    self.sessions.removeValue(forKey: route.bundleID)?.stop()
                    statuses[route.bundleID] = .init(isRunning: false, message: L("請選擇一個輸出", "Please select an output"))
                    continue
                }
                let outputs = [output]
                let signature = Signature(
                    processObjectIDs: process.processObjectIDs,
                    outputUIDs: [output.uid],
                    sampleRate: output.nominalSampleRate,
                    bufferFrames: bufferFrames,
                    gainTrimDB: min(12, max(-24, route.gainTrimDB))
                )
                if self.sessions[route.bundleID]?.signature == signature {
                    statuses[route.bundleID] = .init(isRunning: true, message: L("播放至 \(output.name)", "Playing to \(output.name)"))
                    continue
                }
                self.sessions.removeValue(forKey: route.bundleID)?.stop()
                do {
                    self.sessions[route.bundleID] = try Session(
                        route: route,
                        process: process,
                        outputs: outputs,
                        sampleRate: output.nominalSampleRate,
                        bufferFrames: bufferFrames
                    )
                    statuses[route.bundleID] = .init(isRunning: true, message: L("播放至 \(output.name)", "Playing to \(output.name)"))
                } catch {
                    statuses[route.bundleID] = .init(isRunning: false, message: error.localizedDescription)
                }
            }

            guard self.isCurrent(requestGeneration) else { return }
            DispatchQueue.main.async { completion(statuses) }
        }
    }

    public func stop() {
        generationLock.lock()
        generation += 1
        generationLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            for session in self.sessions.values { session.stop() }
            self.sessions.removeAll()
        }
    }

    public func refreshStatuses(
        completion: @escaping ([String: AppRouteRuntimeStatus]) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let values = self.sessions.mapValues(\.status)
            DispatchQueue.main.async { completion(values) }
        }
    }

    private func isCurrent(_ value: Int) -> Bool {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generation == value
    }

    deinit {
        for session in sessions.values { session.stop() }
    }
}
