import CoreAudio
import Foundation

final class TapInputDeviceController {
    private let system = AudioHardwareSystem.shared
    private var device: AudioHardwareAggregateDevice?

    func create(
        taps: [ProcessTapHandle],
        requestedSampleRate: Double? = nil
    ) throws -> AudioInputEndpoint? {
        destroy()
        guard !taps.isEmpty else { return nil }

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AudioMatrix Tap Input",
            kAudioAggregateDeviceUIDKey: "com.example.AudioMatrixRouter.tapinput.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: NSNumber(value: true),
            // Without this key HAL can create and start the aggregate while the
            // attached tap continues returning silent buffers.
            kAudioAggregateDeviceTapAutoStartKey: NSNumber(value: true)
        ]
        guard let aggregate = try system.makeAggregateDevice(description: description) else {
            throw AudioRouterError.aggregateCreationFailed
        }
        do {
            try aggregate.setSubtaps(taps.map(\.tap))
            try waitUntilAlive(aggregate)
            let expectedChannels = taps.reduce(0) { $0 + $1.channelCount }
            try waitForInputChannels(
                aggregate,
                expected: expectedChannels
            )
            if let requestedSampleRate {
                try aggregate.setNominalSampleRate(requestedSampleRate)
                try waitForSampleRate(aggregate, expected: requestedSampleRate)
            }
            device = aggregate
            return AudioInputEndpoint(
                device: aggregate,
                name: "App / System Tap",
                channelCount: expectedChannels,
                usesDeviceIOProc: true
            )
        } catch {
            try? system.destroyAggregateDevice(aggregate)
            throw error
        }
    }

    func destroy() {
        if let device {
            try? system.destroyAggregateDevice(device)
            self.device = nil
        }
    }

    private func waitForInputChannels(
        _ aggregate: AudioHardwareAggregateDevice,
        expected: Int,
        timeout: TimeInterval = 4
    ) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var actual = 0
        repeat {
            actual = try aggregate.inputStreamConfiguration.reduce(0) {
                $0 + Int($1.mNumberChannels)
            }
            if actual == expected { return }
            Thread.sleep(forTimeInterval: 0.025)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw AudioRouterError.invalidConfiguration(
            L(
                "Process Tap input 在 \(Int(timeout * 1_000)) ms 內未就緒（預期 \(expected)，實際 \(actual)）。",
                "Process Tap input was not ready within \(Int(timeout * 1_000)) ms (expected \(expected), got \(actual))."
            )
        )
    }

    private func waitUntilAlive(
        _ aggregate: AudioHardwareAggregateDevice,
        timeout: TimeInterval = 3
    ) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if (try? aggregate.isAlive) == true { return }
            Thread.sleep(forTimeInterval: 0.025)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw AudioRouterError.invalidConfiguration(
            L(
                "Process Tap aggregate 在 \(Int(timeout * 1_000)) ms 內未啟用。",
                "Process Tap aggregate did not become active within \(Int(timeout * 1_000)) ms."
            )
        )
    }

    private func waitForSampleRate(
        _ aggregate: AudioHardwareAggregateDevice,
        expected: Double,
        timeout: TimeInterval = 2
    ) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if let actual = try? aggregate.nominalSampleRate,
               abs(actual - expected) <= 0.5 { return }
            Thread.sleep(forTimeInterval: 0.025)
        } while ProcessInfo.processInfo.systemUptime < deadline
        let actual = (try? aggregate.nominalSampleRate) ?? 0
        throw AudioRouterError.invalidConfiguration(
            L(
                "Process Tap aggregate 無法切換至 \(Int(expected)) Hz（實際 \(Int(actual)) Hz）。",
                "Process Tap aggregate could not switch to \(Int(expected)) Hz (actual \(Int(actual)) Hz)."
            )
        )
    }

    deinit {
        destroy()
    }
}
