import AudioMatrixDSP
@testable import AudioMatrixCore
import Testing

@Suite("Dynamic Matrix DSP")
struct MatrixDSPTests {
    @Test("Identity matrix preserves every channel")
    func identityMatrix() {
        let frames: UInt32 = 3
        let channels: UInt32 = 16
        let input = (0..<Int(frames * channels)).map { Float($0) / 100 }
        var output = Array(repeating: Float.zero, count: input.count)
        let gains = RouterConfiguration.identityMatrix(inputCount: 16, outputCount: 16)

        input.withUnsafeBufferPointer { inputBuffer in
            output.withUnsafeMutableBufferPointer { outputBuffer in
                gains.withUnsafeBufferPointer { gainBuffer in
                    AMRMatrixProcessInterleaved(
                        inputBuffer.baseAddress!,
                        outputBuffer.baseAddress!,
                        frames,
                        channels,
                        channels,
                        gainBuffer.baseAddress!
                    )
                }
            }
        }

        #expect(output == input)
    }

    @Test("Crosspoints sum multiple inputs into one output")
    func crosspointSum() {
        let input: [Float] = [
            1, 2, 3, 4,
            5, 6, 7, 8
        ]
        var output = Array(repeating: Float.zero, count: 4)
        var gains = Array(repeating: Float.zero, count: 2 * 4)
        gains[0 * 4 + 0] = 0.5
        gains[0 * 4 + 1] = 0.25
        gains[1 * 4 + 2] = -1

        input.withUnsafeBufferPointer { inputBuffer in
            output.withUnsafeMutableBufferPointer { outputBuffer in
                gains.withUnsafeBufferPointer { gainBuffer in
                    AMRMatrixProcessInterleaved(
                        inputBuffer.baseAddress!,
                        outputBuffer.baseAddress!,
                        2,
                        4,
                        2,
                        gainBuffer.baseAddress!
                    )
                }
            }
        }

        #expect(abs(output[0] - 1.0) < 0.0001)
        #expect(abs(output[1] + 3.0) < 0.0001)
        #expect(abs(output[2] - 4.0) < 0.0001)
        #expect(abs(output[3] + 7.0) < 0.0001)
    }

    @Test("dB conversion handles silence, unity and phase inversion")
    func decibelScale() {
        #expect(GainScale.linear(fromDecibels: -60) == 0)
        #expect(abs(GainScale.linear(fromDecibels: 0) - 1) < 0.0001)
        #expect(abs(GainScale.linear(fromDecibels: 6) - 1.995_262) < 0.0001)
        #expect(GainScale.linear(fromDecibels: 0, inverted: true) == -1)
        #expect(GainScale.decibels(fromLinear: 0) == -60)
    }

    @Test("Configuration normalizes to its dynamic dimensions")
    func configurationNormalization() {
        var configuration = RouterConfiguration(
            matrixInputCount: 3,
            matrixOutputCount: 2,
            matrixGains: [.nan, 99, -99]
        )
        configuration.normalize()

        #expect(configuration.matrixGains.count == 6)
        #expect(configuration.matrixGains[0] == 0)
        #expect(configuration.matrixGains[1] == 2)
        #expect(configuration.matrixGains[2] == -2)
    }

    @Test("Configuration resizes to a 104 by 96 topology")
    func largeTopology() {
        var configuration = RouterConfiguration()
        configuration.resizeMatrix(inputCount: 104, outputCount: 96)
        #expect(configuration.matrixInputCount == 104)
        #expect(configuration.matrixOutputCount == 96)
        #expect(configuration.matrixGains.count == 9_984)
        #expect(configuration.matrixGains[95 * 104 + 95] == 1)
    }

    @Test("App routes normalize duplicate bundle and output identifiers")
    func appRouteNormalization() {
        var configuration = RouterConfiguration(appRoutes: [
            AppRouteConfiguration(
                bundleID: "com.example.player",
                displayName: "Player",
                outputDeviceUIDs: ["output-a", "output-a"],
                gainTrimDB: 99
            ),
            AppRouteConfiguration(bundleID: "com.example.player", displayName: "Duplicate")
        ])
        configuration.normalize()
        #expect(configuration.appRoutes.count == 1)
        #expect(configuration.appRoutes[0].outputDeviceUIDs == ["output-a"])
        #expect(configuration.appRoutes[0].gainTrimDB == 12)
    }

    @Test("Calibration keeps sample-rate-specific endpoints and clamps unsafe values")
    func calibrationNormalization() {
        let endpoint48 = CalibrationEndpointID(deviceUID: "speaker-a", channel: 1, sampleRate: 48_000)
        let endpoint96 = CalibrationEndpointID(deviceUID: "speaker-a", channel: 1, sampleRate: 96_000)
        var profile = CalibrationProfile(channels: [
            CalibrationChannel(endpoint: endpoint48, deviceName: "Speaker", channelName: "Out 1", levelTrimDB: 6),
            CalibrationChannel(endpoint: endpoint96, deviceName: "Speaker", channelName: "Out 1", delayMilliseconds: -3)
        ])
        profile.normalize()

        #expect(profile.channels.count == 2)
        #expect(profile.channels[0].id != profile.channels[1].id)
        #expect(profile.channels[0].levelTrimDB == 0)
        #expect(profile.channels[1].delayMilliseconds == 0)
    }

    @Test("Calibration phase controls clamp and workspace migrates")
    func calibrationPhaseNormalization() {
        let endpoint = CalibrationEndpointID(deviceUID: "speaker-a", channel: 1, sampleRate: 48_000)
        var workspace = CalibrationWorkspace(schemaVersion: 1, profiles: [
            CalibrationProfile(channels: [
                CalibrationChannel(
                    endpoint: endpoint,
                    deviceName: "Speaker",
                    channelName: "Out 1",
                    phaseAlignmentEnabled: true,
                    phaseReferenceFrequencyHz: 100_000,
                    phaseLagDegrees: 300
                )
            ])
        ])
        workspace.normalize()

        #expect(workspace.schemaVersion == 8)
        #expect(workspace.profiles[0].channels[0].phaseReferenceFrequencyHz == 20_000)
        #expect(workspace.profiles[0].channels[0].phaseLagDegrees == 179)
        #expect(workspace.physicalSpeakers.count == 1)
        #expect(workspace.measurementPositions.count == 1)
    }

    @Test("Calibration distinguishes an LFE content bus from a physical subwoofer")
    func calibrationChannelRoles() {
        #expect(CalibrationChannelRole.lfe.isLowFrequency)
        #expect(CalibrationChannelRole.subwoofer.isLowFrequency)
        #expect(!CalibrationChannelRole.center.isLowFrequency)
        #expect(CalibrationChannelRole.lfe.shortLabel == "LFE")
        #expect(CalibrationChannelRole.subwoofer.shortLabel == "SUB")
    }

    @Test("Output safety composes calibration, night, and LFE attenuation")
    func outputSafetyGainComposition() {
        #expect(OutputSafetyGainPolicy.composedDecibels(
            calibration: -13,
            master: -12,
            night: -6,
            lowFrequencySafety: -18,
            isLowFrequency: false
        ) == -31)
        #expect(OutputSafetyGainPolicy.composedDecibels(
            calibration: 0,
            master: -12,
            night: 0,
            lowFrequencySafety: -18,
            isLowFrequency: true
        ) == -30)
        #expect(OutputSafetyGainPolicy.composedDecibels(
            calibration: -30,
            night: -24,
            lowFrequencySafety: -18,
            isLowFrequency: true
        ) == -48)
        #expect(OutputSafetyGainPolicy.composedDecibels(
            calibration: 1,
            night: 0,
            lowFrequencySafety: -18,
            isLowFrequency: true
        ) == nil)
        #expect(OutputSafetyGainPolicy.normalizedAttenuation(.nan) == nil)
        #expect(OutputSafetyGainPolicy.composedDecibels(
            calibration: 0,
            master: 1,
            night: 0,
            lowFrequencySafety: -18,
            isLowFrequency: false
        ) == nil)
    }

    @Test("Equal-loudness preview remains neutral at reference and reserves headroom")
    func equalLoudnessPreviewSafety() {
        let neutral = EqualLoudnessPreviewModel.profile(
            referencePhon: 80,
            targetPhon: 80,
            maximumBassBoostDecibels: 10,
            maximumTrebleBoostDecibels: 3
        )
        #expect(neutral.allSatisfy { abs($0.compensationDecibels) < 0.000_001 })

        let quiet = EqualLoudnessPreviewModel.profile(
            referencePhon: 80,
            targetPhon: 50,
            maximumBassBoostDecibels: 10,
            maximumTrebleBoostDecibels: 3
        )
        let oneKilohertz = quiet.first { $0.frequencyHz == 1_000 }
        #expect(abs(oneKilohertz?.compensationDecibels ?? 1) < 0.000_001)
        #expect((quiet.first?.compensationDecibels ?? 0) > 0)
        #expect(EqualLoudnessPreviewModel.safePreampDecibels(for: quiet) < 0)
        #expect(quiet.allSatisfy { $0.compensationDecibels.isFinite })
    }

    @Test("ISO 226:2023 formula preserves the 1 kHz phon anchor")
    func iso2262023Contour() throws {
        #expect(ISO2262023.parameters.count == 29)
        #expect(ISO2262023.preferredFrequenciesHz.count == 29)
        #expect(abs((ISO2262023.soundPressureLevel(
            frequencyHz: 1_000,
            loudnessPhon: 80
        ) ?? .nan) - 80) < 0.000_001)

        let contour = ISO2262023.contour(loudnessPhon: 80)
        #expect(contour.count == 29)
        #expect(contour.first?.frequencyHz == 20)
        #expect(contour.last?.frequencyHz == 12_500)

        let relative = ISO2262023.relativeContourDifference(
            frequencyHz: 20,
            referencePhon: 80,
            targetPhon: 50
        )
        #expect((relative ?? 0) > 10)
        #expect(abs(ISO2262023.relativeContourDifference(
            frequencyHz: 1_000,
            referencePhon: 80,
            targetPhon: 50
        ) ?? .nan) < 0.000_001)
        #expect(ISO2262023.isWithinNominalRange(
            frequencyHz: 1_000,
            loudnessPhon: 80
        ))
        #expect(!ISO2262023.isWithinNominalRange(
            frequencyHz: 8_000,
            loudnessPhon: 90
        ))
    }

    @Test("Null classification separates recoverable, deep, and unstable dips")
    func nullClassification() {
        let response = [
            (80.0, 0.0), (100, 0), (125, -4), (160, 0),
            (200, 0), (250, -10), (315, 0), (400, 0),
            (500, -4), (630, 0), (800, 0)
        ].map {
            CalibrationFrequencyPoint(
                frequencyHz: $0.0,
                magnitudeDB: $0.1,
                phaseDegrees: 0
            )
        }
        let report = DRCNullClassifier.classify(
            response: response,
            targetCurve: .flat,
            spatialStandardDeviationsDB: [0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0]
        )

        #expect(report.isValid)
        #expect(report.recoverablePointCount > 0)
        #expect(report.deepNullPointCount > 0)
        #expect(report.spatiallyUnstablePointCount > 0)
        #expect(report.points.first { $0.frequencyHz == 250 }?.suppressesBoost == true)
    }

    @Test("Headroom planner caps automatic boost using attenuation and Matrix sum")
    func drcHeadroomPlanner() {
        let budget = DRCHeadroomPlanner.evaluate(
            routerMasterAttenuationDB: -15,
            matrixAbsoluteGainSum: 2,
            reservedSafetyDB: 1,
            requestedMaximumBoostDB: 12
        )

        #expect(budget != nil)
        #expect(abs((budget?.matrixGainDB ?? 0) - 6.020_599_9) < 0.001)
        #expect(abs((budget?.availableBoostDB ?? 0) - 7.979_400_1) < 0.001)
        #expect(abs((budget?.permittedMaximumBoostDB ?? 0) - 7.979_400_1) < 0.001)
        #expect(budget?.canDesign == true)
        #expect(budget?.canSupportRequestedBoost == false)
    }

    @Test("Equal-loudness target keeps the 1 kHz anchor")
    func equalLoudnessTargetCurve() {
        let target = EqualLoudnessPreviewModel.targetCurve(
            base: .flat,
            configuration: .init(
                enabled: true,
                referencePhon: 80,
                targetPhon: 50,
                maximumBassBoostDB: 10,
                maximumTrebleBoostDB: 3
            )
        )

        #expect(abs(target.gainDB(at: 1_000)) < 0.000_001)
        #expect(target.gainDB(at: 20) > 0)
        #expect(target.points.allSatisfy { $0.frequencyHz.isFinite && $0.gainDB.isFinite })
    }

    @Test("Automatic FIR optimization returns a bounded finite candidate")
    func automaticMinimumPhaseOptimization() throws {
        let frequencies: [Double] = [
            20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250,
            315, 400, 500, 630, 800, 1_000, 1_250, 1_600, 2_000,
            2_500, 3_150, 4_000, 5_000, 6_300, 8_000, 10_000, 12_500,
            16_000, 20_000
        ]
        let response = frequencies.map { frequency in
            let logDistance = log2(frequency / 125)
            let dip = 10 * exp(-pow(logDistance / 0.22, 2))
            return CalibrationFrequencyPoint(
                frequencyHz: frequency,
                magnitudeDB: -dip,
                phaseDegrees: 0
            )
        }
        var configuration = MinimumPhaseDRCConfiguration(
            sampleRate: 48_000,
            tapCount: 2_048,
            lowerCorrectionFrequencyHz: 20,
            upperCorrectionFrequencyHz: 10_000,
            maximumBoostDB: 8,
            maximumCutDB: 10,
            deepNullDepthDB: 8,
            targetCurve: .flat
        )
        configuration.regularization = .init(
            lowFrequencyStrength: 1,
            highFrequencyStrength: 0.25
        )
        let headroom = try #require(DRCHeadroomPlanner.evaluate(
            routerMasterAttenuationDB: -15,
            matrixAbsoluteGainSum: 1,
            reservedSafetyDB: 1,
            requestedMaximumBoostDB: 8
        ))

        let optimized = try DRCAutoFIROptimizer.design(
            measuredResponse: response,
            baseConfiguration: configuration,
            headroom: headroom
        )

        #expect(optimized.configuration.maximumBoostDB <= 8)
        #expect(optimized.configuration.maximumBoostDB >= 0)
        #expect(optimized.result.coefficients.allSatisfy { $0.isFinite })
        #expect(optimized.result.nullClassification.isValid)
        #expect(!optimized.candidateSummaries.isEmpty)
        #expect(optimized.selectedScoreDB.isFinite)
    }
}
