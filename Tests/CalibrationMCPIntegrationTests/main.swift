import AppKit
import AudioMatrixCore
import SwiftUI

@main struct CalibrationMCPIntegrationTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "amr-mcp-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let control = CalibrationMCPController(
            historyURL: root.appendingPathComponent("Control/activity.json"))
        let c = CalibrationWorkspaceStore(
            persistence: .init(
                fileURL: root.appendingPathComponent("calibration.json"),
                assetsDirectoryURL: root.appendingPathComponent("assets")), mcp: control)
        let r = RouterStore(persistence: .init(fileURL: root.appendingPathComponent("router.json")))
        let drc = DRCWorkspaceSession()
        control.attach(calibration: c, router: r, drcWorkspace: drc)
        defer { control.setEnabled(false) }
        c.updateActiveProfile { profile in
            profile.channels = [
                .init(
                    endpoint: .init(deviceUID: "fixture", channel: 1, sampleRate: 96000),
                    deviceName: "Fixture", channelName: "Out 1", role: .frontLeft),
                .init(
                    endpoint: .init(deviceUID: "fixture", channel: 4, sampleRate: 96000),
                    deviceName: "Fixture", channelName: "Out 4", role: .lfe),
            ]
        }
        try c.saveNow()
        control.setEnabled(true)
        precondition(control.enabled, control.status)
        let pid = c.activeProfile.id.uuidString
        let original = c.activeProfile
        _ = try control.handle("amr_calibration_read", ["section": "overview"])
        _ = try control.handle("amr_calibration_read", ["section": "overview"])
        precondition(control.events.last?.count == 2)
        do {
            _ = try control.handle(
                "amr_calibration_output",
                [
                    "profileID": pid, "action": "update", "channelID": original.channels[0].id,
                    "delayMS": 12.3,
                ])
            fatalError("Unauthorised playback change")
        } catch {}
        precondition(c.activeProfile == original)
        control.maximumMasterDB = r.masterAttenuationDB
        // Reject out-of-range permission durations.
        for badMinutes in [0, 121] {
            control.permissionDurationMinutes = badMinutes
            do {
                try control.grant()
                fatalError("Accepted out-of-range permission duration \(badMinutes)")
            } catch {}
        }
        control.permissionDurationMinutes = 30
        try control.grant()
        guard let grantedPermission = control.currentPermission() else {
            fatalError("Expected active permission after grant")
        }
        precondition(grantedPermission.durationMinutes == 30)
        let remaining = grantedPermission.expires.timeIntervalSinceNow
        precondition((1750...1810).contains(remaining), "Unexpected remaining duration \(remaining)")
        let grantedOverview =
            try control.handle("amr_calibration_read", ["section": "overview"]) as! [String: Any]
        let modelInfo = grantedOverview["model"] as! [String: Any]
        precondition(modelInfo["permissionCurrent"] as? Bool == true)
        precondition(modelInfo["permissionDurationMinutes"] as? Int == 30)
        let permInfo = modelInfo["permission"] as! [String: Any]
        precondition(permInfo["durationMinutes"] as? Int == 30)
        precondition((permInfo["remainingSeconds"] as? Int ?? 0) > 1700)
        precondition(permInfo["maximumSignalDBFS"] as? Double == control.maximumSignalDBFS)
        precondition(permInfo["maximumSubDB"] as? Double == control.maximumSubDB)
        precondition(permInfo["maximumMasterDB"] as? Double == control.maximumMasterDB)
        let configuredLimits = modelInfo["configuredLimits"] as! [String: Any]
        precondition(configuredLimits["permissionDurationMinutes"] as? Int == 30)
        let lanSnap = control.snapshot()
        precondition(lanSnap["permissionDurationMinutes"] as? Int == 30)
        precondition((lanSnap["permission"] as? [String: Any])?["durationMinutes"] as? Int == 30)
        // Verify signature() is deterministic even when CalibrationWorkspace contains multi-key Dictionaries.
        c.mutateWorkspace { workspace in
            var campaign = MultiPositionCaptureCampaign(
                profileID: c.activeProfile.id, name: "Deterministic Sig Test",
                preset: .five,
                physicalSpeakerIDs: [.init(rawValue: "spk-1")],
                measurementPositionIDs: [
                    .init(rawValue: "pos-a"), .init(rawValue: "pos-b"),
                    .init(rawValue: "pos-c"), .init(rawValue: "pos-d"),
                ],
                mainListeningPositionID: .init(rawValue: "pos-a"),
                sampleRate: 96000, microphoneInputDeviceUID: "mic-1",
                microphoneCalibrationAssetID: nil,
                microphoneOrientation: .ninetyDegrees)
            campaign.positionWeights = ["pos-a": 1.0, "pos-b": 0.5, "pos-c": 0.25, "pos-d": 0.75]
            workspace.multiPositionCaptureCampaigns.append(campaign)
        }
        let baselineSig = try control.signature(c, r)
        for _ in 0..<25 {
            let nextSig = try control.signature(c, r)
            precondition(nextSig == baselineSig, "Non-deterministic workspace signature")
        }
        for request: (Double?, Double?) in [(-15, nil), (nil, -20)] {
            do {
                try control.requirePermission(signal: request.0, sub: request.1)
                fatalError("Accepted over-limit signal")
            } catch {}
        }
        _ = try control.handle(
            "amr_calibration_output",
            [
                "profileID": pid.lowercased(), "action": "update", "channelID": original.channels[0].id,
                "delayMS": 12.3, "invertPolarity": true,
            ])
        precondition(
            c.activeProfile.channels[0].delayMilliseconds == 12.3
                && c.activeProfile.channels[0].invertPolarity)
        precondition(
            c.activeProfile.channels[1].delayMilliseconds == original.channels[1].delayMilliseconds)
        let group =
            try control.handle(
                "amr_calibration_group", ["profileID": pid, "action": "create", "name": "MCP 補量測試"])
            as! [String: Any]
        let groupID = group["groupID"] as! String
        _ = try control.handle(
            "amr_calibration_group", ["profileID": pid, "action": "select", "id": groupID])
        precondition(c.workbenchGroup?.name == "MCP 補量測試")
        // Verify malformed rewURL is rejected and two unbound speakers can still be edited.
        do {
            _ = try control.handle(
                "amr_calibration_profile",
                ["profileID": pid, "action": "update", "rewURL": "http://bad url with spaces"])
            fatalError("Accepted malformed REW URL")
        } catch {}
        let unboundA = PhysicalSpeaker(id: .init(rawValue: "unbound-a"), name: "Unbound A")
        let unboundB = PhysicalSpeaker(id: .init(rawValue: "unbound-b"), name: "Unbound B")
        c.mutateWorkspace { workspace in
            workspace.physicalSpeakers.append(contentsOf: [unboundA, unboundB])
            if let active = workspace.profiles.firstIndex(where: { $0.id == workspace.activeProfileID }) {
                workspace.profiles[active].channels.append(contentsOf: [
                    .init(endpoint: .init(deviceUID: "u-a", channel: 1, sampleRate: 96000),
                          physicalSpeakerID: unboundA.id, deviceName: "UA", channelName: "Out A"),
                    .init(endpoint: .init(deviceUID: "u-b", channel: 1, sampleRate: 96000),
                          physicalSpeakerID: unboundB.id, deviceName: "UB", channelName: "Out B"),
                ])
            }
        }
        _ = try control.handle(
            "amr_calibration_speaker",
            ["profileID": pid, "id": unboundA.id.rawValue, "name": "Unbound A Renamed"])
        precondition(
            c.workspace.physicalSpeakers.first(where: { $0.id == unboundA.id })?.name == "Unbound A Renamed")
        // Verify playback routing rejects missing enabled and unknown bankID.
        do {
            _ = try control.handle("amr_calibration_playback", ["profileID": pid, "action": "routing"])
            fatalError("Accepted playback routing without explicit enabled")
        } catch {}
        do {
            _ = try control.handle(
                "amr_calibration_playback",
                ["profileID": pid, "action": "routing", "enabled": true, "bankID": UUID().uuidString])
            fatalError("Accepted unknown bankID in playback routing")
        } catch {}
        let receipt =
            try control.handle("amr_calibration_diagnostics", ["profileID": pid, "action": "reference"])
            as! [String: Any]
        do {
            _ = try control.handle("amr_calibration_profile", ["profileID": pid, "action": "duplicate"])
            fatalError("Concurrent mutation accepted")
        } catch {}
        while control.isBusy { try await Task.sleep(for: .milliseconds(50)) }
        let job = control.jobs.first { $0.id.uuidString == receipt["jobId"] as? String }!
        precondition(job.state == "succeeded", job.result)
        let report = try JSONSerialization.jsonObject(with: Data(job.result.utf8)) as! [String: Any]
        precondition(report["passed"] as? Bool == true)
        precondition(control.events.first { $0.jobID == job.id }?.state == "succeeded")
        let full =
            try control.handle("amr_calibration_read", ["section": "jobs", "id": job.id.uuidString])
            as! [String: Any]
        precondition(full["result"] is [String: Any])
        // Verify new build 212 offline analysis actions dispatch cleanly without permission or audio.
        do {
            _ = try control.handle(
                "amr_calibration_analysis",
                ["profileID": pid, "action": "broadband_levels", "includeActiveFIR": true])
            fatalError("Expected failure when no raw ESS sessions exist")
        } catch {
            precondition(!error.localizedDescription.isEmpty)
        }
        do {
            _ = try control.handle(
                "amr_calibration_analysis",
                ["profileID": pid, "action": "crossover_optimize", "channelID": original.channels[0].id])
            fatalError("Expected failure when Bass Management is disabled")
        } catch {
            precondition(!error.localizedDescription.isEmpty)
        }
        // Build 213: Verify new optional MCP crossover_optimize parameters dispatch cleanly without touching UserDefaults or audio.
        do {
            _ = try control.handle(
                "amr_calibration_analysis",
                [
                    "profileID": pid, "action": "crossover_optimize",
                    "channelID": original.channels[0].id,
                    "signalDBFS": -18.0, "referenceID": original.channels[0].id,
                    "mainsHumExclusion": "hz60",
                ])
            fatalError("Expected failure when Bass Management is disabled")
        } catch {
            precondition(!error.localizedDescription.isEmpty)
        }
        _ = try control.handle(
            "amr_calibration_profile", ["profileID": pid, "action": "duplicate", "name": "MCP 測試複本"])
        precondition(control.permission == nil && c.activeProfile.id.uuidString != pid)
        do {
            _ = try control.handle(
                "amr_calibration_output",
                ["profileID": pid, "action": "reset_timing", "channelID": original.channels[0].id])
            fatalError("Stale profile accepted")
        } catch {}
        try c.saveNow()
        let saved = CalibrationConfigurationStore(
            fileURL: root.appendingPathComponent("calibration.json"),
            assetsDirectoryURL: root.appendingPathComponent("assets")
        ).load()
        precondition(saved.profiles.count == c.workspace.profiles.count)
        try await Task.sleep(for: .milliseconds(600))
        let recovered = CalibrationMCPController(
            historyURL: root.appendingPathComponent("Control/activity.json"))
        precondition(recovered.jobs.contains(where: { $0.id == job.id && $0.state == "succeeded" }))
        precondition(recovered.events.contains(where: { $0.state == "failed" }))
        if let output = CommandLine.arguments.dropFirst().first {
            let folder = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            func renderSnapshot<V: View>(_ name: String, width: Double, height: Double, dark: Bool, view: V) async throws {
                let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                NSApp.appearance = appearance
                let boxed = view
                    .frame(width: width, height: height, alignment: .topLeading)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: boxed)
                host.frame = NSRect(x: 0, y: 0, width: width, height: height)
                let window = NSWindow(
                    contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.appearance = appearance
                window.backgroundColor = .windowBackgroundColor
                host.appearance = appearance
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
                if let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: image)
                    try image.representation(using: .png, properties: [:])!.write(
                        to: folder.appendingPathComponent(name + ".png"))
                }
                window.orderOut(nil)
            }
            for (name, width, dark) in [
                ("mcp-light-wide", 1100.0, false), ("mcp-dark-narrow", 850.0, true),
            ] {
                try await renderSnapshot(name, width: width, height: 1500, dark: dark,
                    view: MCPControlView(control: control, calibration: c, router: r))
            }
            let sampleTargets: [LevelCalibrationTarget] = [
                .init(channelID: original.channels[0].id, displayName: "L · Out 1",
                      outputIndex: 0, role: .frontLeft),
                .init(channelID: "fixture-R", displayName: "R · Out 2",
                      outputIndex: 1, role: .frontRight),
            ]
            for (name, width, dark, hum) in [
                ("bass-light-wide", 1040.0, false, MainsHumFrequencyExclusion.none),
                ("bass-dark-narrow", 720.0, true, MainsHumFrequencyExclusion.hz60),
            ] {
                var opts = WorkbenchMeasurementOptions()
                opts.mainsHumExclusion = hum
                try await renderSnapshot(name, width: width, height: 900, dark: dark,
                    view: ScrollView {
                        BassWorkbenchResultsView(
                            calibration: c, router: r, targets: sampleTargets,
                            options: opts, canStart: true, showCorrection: {}
                        ).padding(16)
                    })
            }
            for (name, width, dark) in [
                ("audioflow-light-wide", 1120.0, false), ("audioflow-dark-narrow", 760.0, true),
            ] {
                try await renderSnapshot(name, width: width, height: 1500, dark: dark,
                    view: ScrollView {
                        RealtimeSignalChainView(store: r).padding(12)
                    })
            }
        }
        control.setEnabled(false)
        precondition(
            !FileManager.default.fileExists(atPath: root.appendingPathComponent("Control/endpoint").path))
        print(
            "Normal MCP dispatch, authority/volume bounds, output isolation, group reuse, async job results, concurrent/stale-write rejection and restart history passed. No audio graph was started."
        )
    }
}
