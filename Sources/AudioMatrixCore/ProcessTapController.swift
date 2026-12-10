import CoreAudio
import Foundation

final class ProcessTapHandle {
    let tap: AudioHardwareTap
    let sourceName: String
    let bundleID: String?
    let channelCount: Int

    init(tap: AudioHardwareTap, sourceName: String, bundleID: String?, channelCount: Int) {
        self.tap = tap
        self.sourceName = sourceName
        self.bundleID = bundleID
        self.channelCount = channelCount
    }
}

final class ProcessTapController {
    private let system = AudioHardwareSystem.shared
    private(set) var handles: [ProcessTapHandle] = []

    func createTaps(
        selectedBundleIDs: [String],
        availableProcesses: [AudioProcessDescriptor],
        redirect: Bool,
        preserveDeviceStream: Bool = false
    ) throws -> [ProcessTapHandle] {
        destroyTaps()

        do {
            guard !selectedBundleIDs.isEmpty else { return [] }
            let selected = try selectedBundleIDs.map { bundleID -> AudioProcessDescriptor in
                guard let process = availableProcesses.first(where: { $0.bundleID == bundleID }) else {
                    throw AudioRouterError.noMatchingProcess(bundleID)
                }
                return process
            }
            for process in selected {
                if preserveDeviceStream, let deviceUID = process.outputDeviceUIDs.first {
                    let streamDescription = CATapDescription(
                        processes: process.processObjectIDs,
                        deviceUID: deviceUID,
                        stream: 0
                    )
                    configure(
                        streamDescription,
                        name: "AudioMatrix · \(process.name)",
                        bundleIDs: [process.bundleID],
                        redirect: redirect
                    )
                    if (try? appendTap(
                        description: streamDescription,
                        sourceName: process.name,
                        bundleID: process.bundleID
                    )) != nil {
                        continue
                    }
                }
                let description = CATapDescription(
                    stereoMixdownOfProcesses: process.processObjectIDs
                )
                configure(
                    description,
                    name: "AudioMatrix · \(process.name)",
                    bundleIDs: [process.bundleID],
                    redirect: redirect
                )
                try appendTap(description: description, sourceName: process.name, bundleID: process.bundleID)
            }

            return handles
        } catch {
            destroyTaps()
            throw error
        }
    }

    private func configure(
        _ description: CATapDescription,
        name: String,
        bundleIDs: [String],
        redirect: Bool
    ) {
        description.name = name
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = redirect ? .mutedWhenTapped : .unmuted

        // These public properties arrived in macOS 26. Runtime dispatch keeps the
        // package buildable with the macOS 15 SDK while adopting them on macOS 26+.
        let bundleSelector = NSSelectorFromString("setBundleIDs:")
        if description.responds(to: bundleSelector) {
            description.setValue(bundleIDs, forKey: "bundleIDs")
            description.setValue(true, forKey: "processRestoreEnabled")
        }
    }

    private func appendTap(
        description: CATapDescription,
        sourceName: String,
        bundleID: String?
    ) throws {
        guard let tap = try system.makeProcessTap(description: description) else {
            throw AudioRouterError.tapCreationFailed(sourceName)
        }
        let channelCount = max(1, Int(try tap.format.mChannelsPerFrame))
        handles.append(
            ProcessTapHandle(
                tap: tap,
                sourceName: sourceName,
                bundleID: bundleID,
                channelCount: channelCount
            )
        )
    }

    func destroyTaps() {
        for handle in handles.reversed() {
            try? system.destroyProcessTap(handle.tap)
        }
        handles.removeAll()
    }

    deinit {
        destroyTaps()
    }
}
