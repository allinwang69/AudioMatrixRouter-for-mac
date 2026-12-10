import AudioMatrixCore
import Foundation

let rate = 96000.0
let response = (0...120).map { i in
    CalibrationFrequencyPoint(frequencyHz: 16 * pow(8.0, Double(i)/120), magnitudeDB: 0, phaseDegrees: 0)
}
func band(_ f: Double, _ delta: Double, snr: Double = 25) -> LFEInBandCalibration.Band {
    .init(frequencyHz: f, referenceMicDBFS: -55, lowMicDBFS: -55 + delta, minimumSNRDB: snr, repeatSpreadDB: 0.3)
}
func db(_ coefficients: [Float], _ f: Double) -> Double {
    let w = 2 * Double.pi * f / rate
    var real = 0.0, imaginary = 0.0
    for (i, h) in coefficients.enumerated() {
        real += Double(h) * cos(w * Double(i))
        imaginary -= Double(h) * sin(w * Double(i))
    }
    return 20 * log10(hypot(real, imaginary))
}
let bands = [band(50, 7), band(63, 0), band(80, -4)]
for previous: [Float] in [[1], [0.5]] {
    let (_, solved) = try AdaptiveLFEFilter.design(before: response, bands: bands, existing: previous,
                                                  sampleRate: rate, taps: 32768, cutLimitDB: 12)
    let after = bands.map { $0.deltaDB + db(solved.coefficients, $0.frequencyHz) - db(previous, $0.frequencyHz) }
    precondition(after.max()! - after.min()! < 1.5, "wrong sign or doubled prior FIR")
    precondition(solved.maximumDesignedBoostDB < 0.01 && solved.maximumDesignedCutDB <= 18)
}
do {
    _ = try AdaptiveLFEFilter.design(before: response, bands: [band(50, 4, snr: 3), band(63, 1), band(80, 0)],
        existing: [1], sampleRate: rate, taps: 32768, cutLimitDB: 12)
    fatalError("low-SNR source accepted")
} catch {}
let quiet = SweepMeasurementConfiguration(sampleRate: 48000, levelDBFS: -86).excitation()
precondition(quiet.map { abs($0) }.max()! <= Float(pow(10.0, -86.0 / 20)) * 1.0001)
let uid = UUID().uuidString
precondition(AMRControlProtocol.valid("amr_start", arguments: ["planId": uid, "cutLimitDB": 4]))
for invalid: [String: Any] in [["cutLimitDB": 4], ["planId": uid, "cutLimitDB": 13], ["planId": uid, "masterDB": 0],
                               ["planId": uid, "cutLimitDB": true], ["planId": "stale"]] {
    precondition(!AMRControlProtocol.valid("amr_start", arguments: invalid))
}
precondition(!AMRControlProtocol.valid("amr_stop", arguments: [:]))
precondition(!AMRControlProtocol.valid("run_shell", arguments: [:]))
let readings = LFEInBandCalibration.bandCenters.map { _ in LFEInBandCalibration.Reading(micDBFS: -50, snrDB: 25) }
let alignment = try LFEInBandCalibration.report(reference: [readings, readings], low: [readings, readings],
    referenceChannelID: "c", lowChannelID: "sub", probeRMSDBFS: -35, referenceTrimDB: 0,
    trialTrimDB: -40, installedFIR: false, wetFIR: false, alignmentBandCenters: [50,63,80])
var profile = CalibrationProfile()
var channel = CalibrationChannel(endpoint: .init(deviceUID: "test", channel: 4, sampleRate: 96000),
                                 deviceName: "test", channelName: "LFE", role: .lfe, levelTrimDB: -5)
profile.channels = [channel]
profile.automaticTrialUndo = .init(job: UUID(), channel: channel, applied: alignment, profile: profile, timing: false)
channel.lfeInBandAlignment = alignment
channel.levelTrimDB = 0
channel.notes = "later unrelated change"
profile.channels[0] = channel
var recovered = try JSONDecoder().decode(CalibrationProfile.self, from: JSONEncoder().encode(profile))
precondition(recovered.restoreAutomaticTrial() && recovered.channels[0].levelTrimDB == -5)
precondition(recovered.channels[0].lfeInBandAlignment == nil && recovered.channels[0].notes == channel.notes)
precondition(!recovered.restoreAutomaticTrial())
let (_, reclaimed) = try AdaptiveLFEFilter.design(before: response, bands: bands, existing: [1],
    sampleRate: rate, taps: 32768, cutLimitDB: 12, inheritedTrimDB: -10, availableBoostDB: 9)
precondition(db(reclaimed.coefficients, 80) > 2 && db(reclaimed.coefficients, 50) < -4)
precondition(reclaimed.requiredInputTrimDB >= -10)
print("Adaptive FIR, reused headroom, protected ESS, crash recovery and model command validation passed")

