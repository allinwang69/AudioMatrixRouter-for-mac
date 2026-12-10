import AppKit
import Combine
import CoreAudio
import Foundation

public final class AudioCatalog: NSObject, ObservableObject, PropertyListenerDelegate, @unchecked Sendable {
    @Published public private(set) var devices: [AudioDeviceDescriptor] = []
    @Published public private(set) var processes: [AudioProcessDescriptor] = []
    @Published public private(set) var lastError: String?

    private let system = AudioHardwareSystem.shared
    private let observedProperties = [
        PropertyAddress(kAudioHardwarePropertyDevices),
        PropertyAddress(kAudioHardwarePropertyProcessObjectList)
    ]
    private var isObserving = false
    /// Core Audio can report several related property changes in one turn.
    /// Coalesce them before enumerating every device and process again; the
    /// next refresh reads the latest HAL state, so no intermediate list is
    /// useful to the UI.
    private var refreshScheduled = false

    public override init() {
        super.init()
        refresh()
        startObserving()
    }

    public func refresh() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return
        }

        do {
            let defaultInputID = try system.defaultInputDevice?.id
            let defaultOutputID = try system.defaultOutputDevice?.id
            let nextDevices = try system.devices.compactMap { device in
                try Self.makeDescriptor(
                    device: device,
                    defaultInputID: defaultInputID,
                    defaultOutputID: defaultOutputID
                )
            }
            .sorted {
                if $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedSame {
                    return $0.uid < $1.uid
                }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }

            let nextProcesses = try Self.makeProcessDescriptors(system: system)

            // Avoid publishing equal arrays. Audio hardware listeners may
            // fire for a property change that does not alter the descriptors;
            // publishing those equal values still invalidates every view that
            // observes the catalog (and RouterStore's forwarding publisher).
            if devices != nextDevices {
                devices = nextDevices
            }
            if processes != nextProcesses {
                processes = nextProcesses
            }
            if lastError != nil {
                lastError = nil
            }
        } catch {
            let message = error.localizedDescription
            if lastError != message {
                lastError = message
            }
        }
    }

    public func propertiesChanged(properties: [AudioObjectPropertyAddress]) {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    private func startObserving() {
        do {
            var delegates = system.delegates
            delegates.append(self)
            system.delegates = delegates
            try system.addListener(forProperties: observedProperties, dispatchQueue: .main)
            isObserving = true
        } catch {
            lastError = L(
                "無法監聽 Core Audio 裝置變更：\(error.localizedDescription)",
                "Failed to observe Core Audio device changes: \(error.localizedDescription)"
            )
        }
    }

    deinit {
        if isObserving {
            try? system.removeListener(forProperties: observedProperties, dispatchQueue: .main)
        }
    }

    private static func makeDescriptor(
        device: AudioHardwareDevice,
        defaultInputID: AudioObjectID?,
        defaultOutputID: AudioObjectID?
    ) throws -> AudioDeviceDescriptor? {
        guard try !device.isHidden, try device.isAlive else { return nil }

        let inputChannels = try device.inputStreamConfiguration.reduce(0) {
            $0 + Int($1.mNumberChannels)
        }
        let outputChannels = try device.outputStreamConfiguration.reduce(0) {
            $0 + Int($1.mNumberChannels)
        }
        guard inputChannels > 0 || outputChannels > 0 else { return nil }

        return AudioDeviceDescriptor(
            id: device.id,
            uid: try device.uid,
            name: try device.name,
            manufacturer: (try? device.manufacturer) ?? "",
            inputChannelCount: inputChannels,
            outputChannelCount: outputChannels,
            nominalSampleRate: try device.nominalSampleRate,
            availableSampleRates: try device.availableNominalSampleRates.map {
                SampleRateRange(minimum: $0.mMinimum, maximum: $0.mMaximum)
            },
            isDefaultInput: device.id == defaultInputID,
            isDefaultOutput: device.id == defaultOutputID
        )
    }

    private static func makeProcessDescriptors(system: AudioHardwareSystem) throws -> [AudioProcessDescriptor] {
        struct ProcessAccumulator {
            var name: String
            var objectIDs: [AudioObjectID]
            var pids: [pid_t]
            var outputDeviceUIDs: [String]
        }

        var grouped: [String: ProcessAccumulator] = [:]
        let ownPID = ProcessInfo.processInfo.processIdentifier

        for process in try system.processes {
            guard (try? process.isRunningOutput) == true,
                  let bundleID = try? process.bundleID,
                  !bundleID.isEmpty,
                  let pid = try? process.pid,
                  pid != ownPID else {
                continue
            }

            let application = NSRunningApplication(processIdentifier: pid)
            let displayName = application?.localizedName ?? bundleID
            if var current = grouped[bundleID] {
                current.objectIDs.append(process.id)
                current.pids.append(pid)
                current.outputDeviceUIDs.append(contentsOf: outputDeviceUIDs(for: process))
                grouped[bundleID] = current
            } else {
                grouped[bundleID] = ProcessAccumulator(
                    name: displayName,
                    objectIDs: [process.id],
                    pids: [pid],
                    outputDeviceUIDs: outputDeviceUIDs(for: process)
                )
            }
        }

        return grouped.map { bundleID, value in
            AudioProcessDescriptor(
                bundleID: bundleID,
                name: value.name,
                processObjectIDs: value.objectIDs,
                pids: value.pids,
                outputDeviceUIDs: Array(Set(value.outputDeviceUIDs)).sorted()
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func outputDeviceUIDs(for process: AudioHardwareProcess) -> [String] {
        let address = PropertyAddress(
            kAudioProcessPropertyDevices,
            scope: kAudioObjectPropertyScopeOutput
        )
        guard let data = try? process.propertyData(address: address) else { return [] }
        let ids = data.withUnsafeBytes { bytes in
            Array(bytes.bindMemory(to: AudioObjectID.self))
        }
        return ids.compactMap { id in
            try? AudioHardwareDevice(id: id).uid
        }
    }
}
