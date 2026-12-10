import AppKit
import AudioMatrixCore
import SwiftUI

/// Headless preview of the production timing view; no RouterStore, audio
/// controller, microphone, playback, or application settings are instantiated.
@main
struct TimingPreview {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 2 else { fatalError("Pass the preview output directory") }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        var channel = CalibrationChannel(
            endpoint: .init(deviceUID: "preview-output", channel: 4, sampleRate: 96_000),
            deviceName: "Preview", channelName: "Out 4", role: .lfe
        )
        channel.timingCorrectionResetAt = Date()
        for name in ["neutral-reset", "manual-delay-phase"] {
            if name == "manual-delay-phase" {
                channel.delayMilliseconds = 98.56
                channel.phaseAlignmentEnabled = true
                channel.phaseReferenceFrequencyHz = 80
                channel.phaseLagDegrees = 79.6
            }
            let view = OutputTimingVisualizationView(
                channel: channel, profileEnabled: true, outputIsRouted: true,
                sourceID: nil, sourceMatchesProfile: false, report: nil,
                repeatabilityPassed: false, sampleRate: 96_000, measurementActive: false
            )
            .padding(20).frame(width: 960, height: 650, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .dark)
            // ImageRenderer omits macOS-native GroupBox/DisclosureGroup
            // contents. Host the real control hierarchy in an unshown window.
            let hosting = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 960, height: 650),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                fatalError("Native timing preview could not allocate bitmap")
            }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                fatalError("Native timing preview could not encode PNG")
            }
            try data.write(to: directory.appendingPathComponent(name + ".png"))
            window.orderOut(nil)
        }
        let roles: [CalibrationChannelRole] = [.frontLeft, .frontRight, .center, .lfe,
            .rearLeft, .rearRight, .topFrontLeft, .topFrontRight, .topRearLeft, .topRearRight]
        let channelNumbers = [1, 2, 3, 4, 17, 18, 21, 22, 23, 24]
        let overviewChannels = zip(roles, channelNumbers).map { role, number in
            CalibrationChannel(
                endpoint: .init(deviceUID: "preview-output", channel: number, sampleRate: 96_000),
                deviceName: "Preview", channelName: "Out \(number)", role: role,
                automaticESSMeasurementSessionID: .init(rawValue: "fixture-\(number)")
            )
        }
        let overview = OutputTimingOverviewView(channels: overviewChannels, selectedChannelID: .constant(nil))
            .padding(20).frame(width: 960, height: 420, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark)
        let overviewHosting = NSHostingView(rootView: overview)
        let overviewWindow = NSWindow(contentRect: .init(x: 0, y: 0, width: 960, height: 420),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
        overviewWindow.contentView = overviewHosting
        overviewHosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        overviewHosting.layoutSubtreeIfNeeded()
        guard let overviewBitmap = overviewHosting.bitmapImageRepForCachingDisplay(in: overviewHosting.bounds)
        else { fatalError("Overview preview could not allocate bitmap") }
        overviewHosting.cacheDisplay(in: overviewHosting.bounds, to: overviewBitmap)
        guard let overviewData = overviewBitmap.representation(using: .png, properties: [:])
        else { fatalError("Overview preview could not encode PNG") }
        try overviewData.write(to: directory.appendingPathComponent("all-channel-overview.png"))
        overviewWindow.orderOut(nil)
        let fixtureTargets: [LevelCalibrationTarget] = [
            .init(channelID: "L", displayName: "L · Out 1", outputIndex: 0, role: .frontLeft),
            .init(channelID: "R", displayName: "R · Out 2", outputIndex: 1, role: .frontRight),
            .init(channelID: "Ltr", displayName: "Ltr · Out 23", outputIndex: 22, role: .topRearLeft),
            .init(channelID: "LFE", displayName: "LFE · Out 4", outputIndex: 3, role: .lfe)
        ]
        let fixtureTakes = fixtureTargets.enumerated().flatMap { index, target in
            (0...1).map { take in
                var value = CommonTimingTake(channelID: target.channelID, relativeArrivalMS: Double(index) + Double(take) * 0.02,
                    phaseResponse: (0...12).map {
                        .init(frequencyHz: 80 * pow(2, Double($0 - 6) / 12), magnitudeDB: 0, phaseDegrees: 0)
                    }, earlyImpulse: target.channelID == "Ltr" ? [1, 0, 0] : [0, 1, 0],
                    signalToNoiseDB: 30, confidence: 0.9, driftPPM: 0, rawAssetIDs: [UUID(), UUID(), UUID()])
                value.arrivalEvidence = .init(version: CommonTimingArrivalLocator.version,
                    method: target.role.isLowFrequency ? "band-limited-envelope" : "band-limited-noise-aware-onset",
                    bandStartHz: target.role.isLowFrequency ? 20 : 300,
                    bandEndHz: target.role.isLowFrequency ? 120 : 16_000,
                    peakToNoiseDB: 33, thresholdToNoiseRatio: 6)
                return value
            }
        }
        let suggestions = try CommonTimingAlignment.adjustments(targets: fixtureTargets, takes: fixtureTakes,
            referenceChannelID: "L", crossoverHz: 80, sampleRate: 96_000)
        let newControls = VStack(alignment: .leading, spacing: 22) {
            GroupBox("單一聲道／補量（不發聲的介面預覽）") {
                SingleOutputESSPicker(targets: fixtureTargets, channelID: .constant("Ltr")).padding(8)
            }
            CommonTimingPlanPreview(adjustments: suggestions)
        }.padding(20).frame(width: 960, height: 650, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark)
        let newHosting = NSHostingView(rootView: newControls)
        let newWindow = NSWindow(contentRect: .init(x: 0, y: 0, width: 960, height: 650),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
        newWindow.contentView = newHosting
        newHosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        newHosting.layoutSubtreeIfNeeded()
        guard let bitmap = newHosting.bitmapImageRepForCachingDisplay(in: newHosting.bounds) else {
            fatalError("New controls preview failed to allocate bitmap")
        }
        newHosting.cacheDisplay(in: newHosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            fatalError("New controls preview failed")
        }
        try data.write(to: directory.appendingPathComponent("single-retake-common-timing.png"))
        newWindow.orderOut(nil)
        let retryTargets = fixtureTargets.map { target in
            target.channelID == "Ltr"
                ? LevelCalibrationTarget(channelID: "Rrs", displayName: "Rrs · Out 18", outputIndex: 17, role: .rearRight)
                : target
        }
        let retryContext = CommonTimingCaptureContext(profileID: UUID(), positionID: .init(rawValue: "fixture-mlp"),
            microphoneUID: "fixture-mic", microphoneAssetID: UUID(), orientation: .ninetyDegrees,
            sampleRate: 96_000, bankSignature: "fixture-bank", referenceChannelID: "L", channels: [],
            targets: retryTargets, crossoverHz: 80, levelDBFS: -30, verificationPlanID: nil)
        var retryBatch = CommonTimingCaptureBatch(context: retryContext)
        let program = try ESSClockSyncPilot.makeProgram(sweep: Array(repeating: 0, count: 384_000),
            sampleRate: 96_000, guardDurationSeconds: 0.5)
        for take in fixtureTakes.filter({ $0.channelID == "L" || $0.channelID == "R" }) {
            retryBatch.accept(take)
            var attempt = CommonTimingCaptureAttempt(channelID: take.channelID,
                number: (retryBatch.attemptCounts[take.channelID] ?? 0) + 1,
                preRollFrames: 192_000, program: program, rawAssetIDs: take.rawAssetIDs)
            attempt.singleTakePassed = true
            attempt.detail = "單次合格：SNR 30.00 / 20 dB；殘差 +0.00 / ±20 ppm；信心90%；兩次配對一致（非 After 驗收）。"
            retryBatch.record(attempt)
        }
        for number in 1...6 {
            var attempt = CommonTimingCaptureAttempt(channelID: "Rrs", number: number,
                preRollFrames: 192_000, program: program, rawAssetIDs: [UUID(), UUID()])
            attempt.detail = "SNR 18.70 < 20.00 dB（背景 -69.50／掃頻 -50.80 dBFS）；未採納此錄音。"
            attempt.metrics = ["snrDB": 18.7]
            retryBatch.record(attempt)
        }
        let retryView = VStack(alignment: .leading, spacing: 10) {
            Text("合成介面預覽：不是實機結果，不量測／不發聲／不載入使用者設定。")
                .foregroundStyle(.orange).font(.headline)
            CommonTimingAttemptLimitInput(maximumAttempts: .constant(6), blocked: false)
            CommonTimingBatchResultsView(batch: retryBatch, current: true, blocked: false,
                maximumAttempts: 6, resume: { _ in })
        }.padding(20).frame(width: 1080, height: 900, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark)
        let retryHosting = NSHostingView(rootView: retryView)
        let retryWindow = NSWindow(contentRect: .init(x: 0, y: 0, width: 1080, height: 900),
            styleMask: [.borderless], backing: .buffered, defer: false)
        retryWindow.contentView = retryHosting
        retryHosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        retryHosting.layoutSubtreeIfNeeded()
        guard let retryBitmap = retryHosting.bitmapImageRepForCachingDisplay(in: retryHosting.bounds) else {
            fatalError("Retry controls preview failed to allocate bitmap")
        }
        retryHosting.cacheDisplay(in: retryHosting.bounds, to: retryBitmap)
        guard let retryData = retryBitmap.representation(using: .png, properties: [:]) else {
            fatalError("Retry controls preview failed")
        }
        try retryData.write(to: directory.appendingPathComponent("bounded-retry-results.png"))
        retryWindow.orderOut(nil)
        print("Rendered timing, single-retake, common-reference and bounded-retry fixtures (no audio)")
    }
}
