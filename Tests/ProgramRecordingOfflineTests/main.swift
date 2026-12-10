import AudioMatrixCore
import AudioMatrixDSP
import CryptoKit
import Foundation

func require(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError("Program recording: \(message)") }
}
func tone(rate: Double, seconds: Double = 3, frequency: Double = 63, amplitude: Double = 0.1) -> [Float] {
    (0..<Int(rate * seconds)).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / rate)) }
}
func marks(rate: Double, count: Int, start: Double, driftPPM: Double = 0) -> [ProgramRecordingTimeMark] {
    stride(from: 0, to: count, by: 256).map { frame in
        .init(frameIndex: UInt64(frame), hostTime: UInt64((start + Double(frame) / (rate * (1 + driftPPM / 1e6))) * 1e9),
            sampleTime: Double(frame + 1_000_000), frameCount: UInt32(min(256, count - frame)), timestampFlags: 3)
    }
}
let correction = try MicrophoneCalibrationCurve(contents: "20 3\n20000 3")
for rate in [44100.0, 48000, 96000] {
    let samples = tone(rate: rate)
    let track = try ProgramRecordingAnalyzer.analyzeTrack(samples, range: 0..<samples.count,
        sampleRate: rate, id: "tone", kind: "test", output: 3, microphone: nil)
    let band = track.bands.first { $0.frequencyHz == 63 }!
    require(abs((band.rmsDBFS ?? -100) - (-23.0103)) < 0.09, "Hann/Parseval 63 Hz power at \(rate)")
    require(abs(band.normalizedDB ?? -100) < 0.09, "single band normalization")
    let corrected = try ProgramRecordingAnalyzer.analyzeTrack(samples, range: 0..<samples.count,
        sampleRate: rate, id: "mic", kind: "mic", output: nil, microphone: correction)
    require(abs((corrected.bands[5].rmsDBFS ?? 0) - (band.rmsDBFS ?? 0) + 3) < 0.001, "microphone correction sign")
}
var raw = AMRProgramRecordingDiagnostics()
raw.outputFrames = 144000; raw.outputCapacityFrames = 144000
raw.microphoneFrames = 132300; raw.microphoneCapacityFrames = 132300
raw.detached = true; raw.microphoneStopped = true; raw.hardwareOutputMask = 1
let plan = ProgramRecordingPlan(requestedSeconds: 3, outputSampleRate: 48000, microphoneSampleRate: 44100,
    outputs: [3], microphoneUID: "synthetic-microphone", microphoneChannel: 0, startedHostTime: 10_000_000_000)
let snapshot = ProgramRecordingSnapshot(plan: plan, diagnostics: .init(raw),
    outputSamples: [tone(rate: 48000)], microphoneSamples: tone(rate: 44100, amplitude: 0.01),
    outputTimeMarks: marks(rate: 48000, count: 144000, start: 10),
    microphoneTimeMarks: marks(rate: 44100, count: 132300, start: 10.02))
let analysis = try ProgramRecordingAnalyzer.analyze(snapshot, microphone: correction, secondsPerTick: 1e-9)
require(analysis.usedCommonTimeWindow && abs((analysis.commonTimeWindowSeconds ?? 0) - 2.98) < 0.001,
    "native rates must use common host-time window")
require(analysis.tracks[0].analyzedStartFrame == 960 && analysis.tracks[1].analyzedStartFrame == 0,
    "host-time trim must retain track identities")
require(!analysis.acousticCalibrationPassed && analysis.tracks.count == 3, "no fabricated acoustic PASS")
let drift = ProgramClockFit.fit(marks: marks(rate: 48000, count: 144000, start: 10, driftPPM: 120),
    nominalRate: 48000, secondsPerTick: 1e-9)
require(drift.usableForTimeWindow && abs((drift.apparentDriftPPM ?? 0) - 120) < 0.1, "independent clock estimate")
var discontinuous = snapshot.outputTimeMarks
let m = discontinuous[10]
discontinuous[10] = .init(frameIndex: m.frameIndex, hostTime: m.hostTime + 5_000_000,
    sampleTime: m.sampleTime, frameCount: m.frameCount, timestampFlags: m.timestampFlags)
require(!ProgramClockFit.fit(marks: discontinuous, nominalRate: 48000, secondsPerTick: 1e-9).usableForTimeWindow,
    "timestamp jump must prevent misleading synchronization")
let noTime = ProgramRecordingSnapshot(plan: plan, diagnostics: .init(raw), outputSamples: snapshot.outputSamples,
    microphoneSamples: snapshot.microphoneSamples, outputTimeMarks: [], microphoneTimeMarks: [])
let unaligned = try ProgramRecordingAnalyzer.analyze(noTime, microphone: nil)
require(!unaligned.usedCommonTimeWindow, "missing timestamp fallback")
let silence = try ProgramRecordingAnalyzer.analyzeTrack(Array(repeating: 0, count: 48000), range: 0..<48000,
    sampleRate: 48000, id: "silent", kind: "test", output: nil, microphone: nil)
require(silence.bands.allSatisfy { $0.rmsDBFS == nil && $0.normalizedDB == nil }, "silence is unavailable, not zero dB")
let short = try ProgramRecordingAnalyzer.analyzeTrack([.nan, .infinity, -1.2, 0.1], range: 0..<4,
    sampleRate: 48000, id: "short", kind: "test", output: nil, microphone: nil)
require(short.nonFiniteSamples == 2 && short.clippedSamples == 1 && short.windowCount == 0,
    "nonfinite/clipped/short track diagnostics")
_ = try JSONEncoder().encode(short)

let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("amr-recording-tests-\(UUID())")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
let wav = root.appendingPathComponent("interleaved.wav")
try Float32WAVWriter.writePlanar([[0.25, -0.5], [1, .nan]], sampleRate: 48000, to: wav)
let bytes = try Data(contentsOf: wav)
func u32(_ offset: Int) -> UInt32 { bytes[offset..<offset+4].enumerated().reduce(0) { $0 | UInt32($1.element) << ($1.offset * 8) } }
require(bytes.count == 60 && u32(24) == 48000 && u32(40) == 16, "WAV size/rate header")
require(u32(44) == Float(0.25).bitPattern && u32(48) == Float(1).bitPattern
    && u32(52) == Float(-0.5).bitPattern && Float(bitPattern: u32(56)).isNaN, "WAV channel ordering and raw preservation")
try Float32WAVWriter.writePlanar([[]], sampleRate: 44100, to: root.appendingPathComponent("empty.wav"))
do {
    try Float32WAVWriter.writePlanar([[1], []], sampleRate: 48000, to: root.appendingPathComponent("bad.wav"))
    fatalError("unequal WAV tracks accepted")
} catch {}
let directory = root.appendingPathComponent("test.amrrecording")
let bank = FIRPlaybackDeployment(sampleRate: 48000, bufferFrames: 256, outputDeviceUIDs: ["synthetic-output"],
    maximumTapCount: 8192, partitionSize: 256, headroomGain: 0.5, evidenceID: UUID(), evidenceChecksum: "synthetic",
    lanes: [.init(logicalOutputIndex: 3, lane: .init(speakerID: .init(rawValue: "sub"), speakerName: "Synthetic SUB",
        role: .lfe, endpointBinding: .init(deviceUID: "synthetic-output", channel: 4), mode: .correction,
        headroomTrimDB: -6), coefficients: [1] + Array(repeating: 0, count: 8191), dryReferenceGainDB: -3)])
let result = try ProgramRecordingExporter.export(snapshot: snapshot, microphone: correction,
    parameterFrames: [.init(elapsedSeconds: 0, hostTime: plan.startedHostTime, json: Data("{\"masterDB\":-31}".utf8))],
    attachments: [.init("control-commands.json", data: Data("[]".utf8)),
        .init("loudness/test.json", data: Data("{\"generation\":1}".utf8))], banks: [bank],
    stopReason: "synthetic-test", directory: directory)
let manifestData = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
let manifest = try decoder.decode(ProgramRecordingManifest.self, from: manifestData)
require(result.analysis != nil && manifest.parameterFrameCount == 1 && manifest.diagnostics.hardwareOutputMask == 1,
    "bundle analysis, parameter identity, tap provenance")
require(manifest.files.contains { $0.path == "amr-output.wav" }
    && manifest.files.contains { $0.path == "timing-microphone.csv" }
    && manifest.files.contains { $0.path == "loudness/test.json" }, "LLM assets retained")
require(manifest.files.contains { $0.path == "fir/\(bank.id)/output-4.amfir" }
    && manifest.files.contains { $0.path == "fir/\(bank.id)/bank.json" }, "actual FIR coefficient asset retained")
for receipt in manifest.files {
    let data = try Data(contentsOf: directory.appendingPathComponent(receipt.path))
    require(receipt.byteCount == data.count && receipt.sha256 == SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
        "receipt checksum \(receipt.path)")
}
let afterExport = try ProgramRecordingAnalyzer.analyze(snapshot, microphone: correction, secondsPerTick: 1e-9)
require(afterExport == analysis,
    "analysis/export must not mutate raw samples")
print("Program recording spectrum, clock, WAV and export tests passed: \(directory.path)")
