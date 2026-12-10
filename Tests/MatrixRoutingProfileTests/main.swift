import AudioMatrixCore
import Foundation

var checks = 0
func require(_ value: @autoclosure () throws -> Bool, _ message: String) {
    checks += 1
    do {
        if try !value() { fputs("MatrixRoutingProfileTests: \(message)\n", stderr); exit(1) }
    } catch { fputs("MatrixRoutingProfileTests: \(message): \(error)\n", stderr); exit(1) }
}
func rejects(_ message: String, _ body: () throws -> Void) {
    do { try body(); require(false, message) } catch { checks += 1 }
}
func port(_ kind: MatrixRoutingPort.Kind, _ uid: String, _ ch: Int) -> MatrixRoutingPort {
    .init(kind: kind, sourceID: uid, channel: ch, label: "Same display name")
}
let topology = MatrixRoutingTopology(
    inputs: [port(.deviceInput, "input", 1), port(.deviceInput, "input", 2)],
    outputs: [port(.deviceOutput, "output", 1), port(.deviceOutput, "output", 2)])
let original: [Float] = [0.25, -0.5, 0, 1]
let profile = try MatrixRoutingProfile(name: "  電影   5.1.4  ", topology: topology, gains: original, safeSumEnabled: true)
require(profile.name == "電影 5.1.4", "name normalization")
require(profile.connections.count == 3, "zeros must remain sparse")
require(try profile.resolvedGains(for: topology) == original, "signed gain roundtrip")
var library = MatrixRoutingProfileLibrary()
library.profiles = [profile]
let encoded = try library.encoded()
require(try MatrixRoutingProfileLibrary.decode(encoded) == library, "complete JSON library roundtrip")
let preferences: [String: Any] = [MatrixRoutingProfileLibrary.preferencesKey: encoded,
                                MatrixRoutingProfileLibrary.selectionKey: profile.id.uuidString]
let plist = try PropertyListSerialization.data(fromPropertyList: preferences, format: .xml, options: 0)
let reread = try PropertyListSerialization.propertyList(from: plist, format: nil) as! [String: Any]
require(try MatrixRoutingProfileLibrary.decode(reread[MatrixRoutingProfileLibrary.preferencesKey] as! Data) == library,
        "backup property-list Data preservation")

let reordered = MatrixRoutingTopology(inputs: Array(topology.inputs.reversed()), outputs: Array(topology.outputs.reversed()))
require(try profile.resolvedGains(for: reordered) == [1, 0, -0.5, 0.25], "must remap both axes by identity")
var enlarged = topology
enlarged.inputs.append(port(.applicationInput, "com.example.player", 1))
enlarged.outputs.append(port(.deviceOutput, "other-output", 1))
require(try profile.resolvedGains(for: enlarged) == [0.25, -0.5, 0, 0, 1, 0, 0, 0, 0], "extra current ports must mute, not merge")
var missing = topology
missing.outputs[0].id.sourceID = "replacement-device"
rejects("same label/ordinal must never substitute for missing device") { _ = try profile.resolvedGains(for: missing) }
missing = topology; missing.inputs.removeLast()
rejects("missing original input even when present routes could partially resolve") { _ = try profile.resolvedGains(for: missing) }
var duplicate = topology; duplicate.inputs[1] = duplicate.inputs[0]
rejects("ambiguous input identity") { try duplicate.validate() }
duplicate = topology; duplicate.outputs[1] = duplicate.outputs[0]
rejects("ambiguous output identity") { try duplicate.validate() }
var direction = topology; direction.inputs[0].id.kind = .deviceOutput
rejects("invalid direction") { try direction.validate() }

for invalid: Float in [.nan, .infinity, -.infinity, 2.01, -2.01] {
    rejects("nonfinite/out-of-range gains must reject rather than clamp") {
        _ = try MatrixRoutingProfile(name: "invalid", topology: topology, gains: [invalid, 0, 0, 1], safeSumEnabled: false)
    }
}
rejects("incomplete dense matrix") { _ = try MatrixRoutingProfile(name: "bad", topology: topology, gains: [1], safeSumEnabled: false) }
rejects("Safe Sum promise must hold") { _ = try MatrixRoutingProfile(name: "bad", topology: topology, gains: [0.6, 0.6, 0, 0], safeSumEnabled: true) }
let unsafe = try MatrixRoutingProfile(name: "Explicit unsafe sum", topology: topology, gains: [1, 1, 0, 0], safeSumEnabled: false)
require(!unsafe.safeSumEnabled, "intentional Safe Sum off must remain off")
var corrupted = profile; corrupted.connections.append(corrupted.connections[0])
rejects("duplicate crosspoint") { try corrupted.validate() }
corrupted = profile; corrupted.connections[0].output = 2
rejects("out-of-bounds output") { try corrupted.validate() }
corrupted = profile; corrupted.connections[0].input = -1
rejects("negative input") { try corrupted.validate() }
corrupted = profile; corrupted.createdAt = Date(timeIntervalSince1970: .infinity)
rejects("invalid timestamp") { try corrupted.validate() }
rejects("empty name") { _ = try MatrixRoutingProfileLibrary.normalizedName(" \n ") }
rejects("too long name") { _ = try MatrixRoutingProfileLibrary.normalizedName(String(repeating: "x", count: 81)) }
rejects("control name") { _ = try MatrixRoutingProfileLibrary.normalizedName("bad\u{0000}name") }
var duplicatedLibrary = library
var copy = profile; copy.id = UUID(); copy.name = "電影 5.1.4"
duplicatedLibrary.profiles.append(copy)
rejects("duplicate normalized profile name") { _ = try duplicatedLibrary.encoded() }
copy.name = "Other"; copy.id = profile.id; duplicatedLibrary.profiles[1] = copy
rejects("duplicate UUID") { _ = try duplicatedLibrary.encoded() }
duplicatedLibrary = library; duplicatedLibrary.schemaVersion = 999
rejects("unknown library schema") { _ = try duplicatedLibrary.encoded() }
rejects("oversized library") { _ = try MatrixRoutingProfileLibrary.decode(Data(repeating: 0, count: MatrixRoutingProfileLibrary.maximumDataBytes + 1)) }
rejects("truncated library") { _ = try MatrixRoutingProfileLibrary.decode(encoded.dropLast()) }
rejects("extra triplet values") { _ = try JSONDecoder().decode(MatrixRoutingConnection.self, from: Data("[0,0,1,1]".utf8)) }
duplicatedLibrary.profiles = (0...MatrixRoutingProfileLibrary.maximumProfileCount).map { index in
    var p = profile; p.id = UUID(); p.name = "Profile \(index)"; return p
}
duplicatedLibrary.schemaVersion = 1
rejects("profile count limit") { _ = try duplicatedLibrary.encoded() }

func device(_ uid: String, inputs: Int, outputs: Int) -> AudioDeviceDescriptor {
    .init(id: 123, uid: uid, name: "Same name", manufacturer: "Test", inputChannelCount: inputs,
          outputChannelCount: outputs, nominalSampleRate: 96_000, availableSampleRates: [],
          isDefaultInput: false, isDefaultOutput: false)
}
var configuration = RouterConfiguration(selectedInputDeviceUIDs: ["input"], selectedOutputDeviceUIDs: ["output"],
    appRoutes: [.init(bundleID: "com.example.player", displayName: "Player", mode: .matrix, isEnabled: true),
                .init(bundleID: "com.example.direct", displayName: "Direct", mode: .direct, isEnabled: true)],
    sampleRate: 96_000, bufferFrameSize: 256, matrixInputCount: 4, matrixOutputCount: 2,
    matrixGains: [1, 0, 0, 0, 0, 1, 0, 0])
let devices = [device("output", inputs: 0, outputs: 2), device("input", inputs: 2, outputs: 0)]
let expandedTopology = try MatrixRoutingTopology(configuration: configuration, devices: devices)
require(expandedTopology.inputs.map(\.id.kind) == [.deviceInput, .deviceInput, .applicationInput, .applicationInput], "device then stereo tap order")
require(expandedTopology.inputs[2].id.sourceID == "com.example.player" && expandedTopology.inputs[3].id.channel == 2, "stable app identity, no tap aggregate UUID")
require(try MatrixRoutingTopology(configuration: configuration, devices: Array(devices.reversed())) == expandedTopology, "catalog enumeration order must not change routing")
rejects("missing hardware") { _ = try MatrixRoutingTopology(configuration: configuration, devices: [devices[0]]) }
var changedConfig = configuration; changedConfig.matrixInputCount = 3
rejects("geometry drift") { _ = try MatrixRoutingTopology(configuration: changedConfig, devices: devices) }
let snapshot = try MatrixRoutingProfile(name: "Undo", topology: expandedTopology, gains: configuration.matrixGains, safeSumEnabled: true)
var candidate = configuration
candidate.matrixGains = try profile.resolvedGains(for: expandedTopology)
candidate.safeSumEnabled = profile.safeSumEnabled
require(candidate.sampleRate == configuration.sampleRate && candidate.bufferFrameSize == configuration.bufferFrameSize
        && candidate.appRoutes == configuration.appRoutes && candidate.selectedInputDeviceUIDs == configuration.selectedInputDeviceUIDs
        && candidate.selectedOutputDeviceUIDs == configuration.selectedOutputDeviceUIDs, "profile must not change unrelated configuration")
candidate.matrixGains = try snapshot.resolvedGains(for: expandedTopology)
require(candidate == configuration, "undo must restore complete routing snapshot")

var liveConfig = RouterConfiguration(selectedInputDeviceUIDs: ["input"], selectedOutputDeviceUIDs: ["output"],
    matrixInputCount: 2, matrixOutputCount: 2, matrixGains: [1, 0, 0, 1])
let lanes: [FIRPlaybackLaneDeployment] = (0..<2).map { output in
    .init(logicalOutputIndex: output,
          lane: .init(speakerID: .legacy(deviceUID: "output", channel: output + 1), speakerName: "Speaker",
                      role: .fullRangeOther, endpointBinding: .init(deviceUID: "output", channel: output + 1),
                      mode: .latencyMatchedDelta, headroomTrimDB: 0), coefficients: [1])
}
let bank = FIRPlaybackDeployment(sampleRate: 48_000, bufferFrames: 256, outputDeviceUIDs: ["output"],
    maximumTapCount: 16, partitionSize: 256, headroomGain: 1, evidenceID: UUID(), evidenceChecksum: "fixture", lanes: lanes)
try MatrixRoutingPlaybackAdmission.validateFIR(configuration: liveConfig, deployments: [bank])
checks += 1
let cached = [bank.id: FIRSummedHeadroomPlanner.evaluate(deployment: bank, configuration: liveConfig)]
liveConfig.safeSumEnabled = false; liveConfig.matrixGains = [0.6, 0.6, 0, 1]
rejects("unsafe sum preflight even with cached FIR analysis") {
    try MatrixRoutingPlaybackAdmission.validateFIR(configuration: liveConfig, deployments: [bank], cachedReports: cached)
}
liveConfig.matrixGains = [1, 0, 0, 1]
var partial = bank; partial.id = UUID(); partial.lanes.removeLast()
rejects("pending bank without target lane") { try MatrixRoutingPlaybackAdmission.validateFIR(configuration: liveConfig, deployments: [bank, partial]) }
var boosted = bank; boosted.id = UUID(); boosted.lanes[0].lane.mode = .correction; boosted.lanes[0].coefficients = [2]
rejects("pending FIR insufficient trim") { try MatrixRoutingPlaybackAdmission.validateFIR(configuration: liveConfig, deployments: [bank, boosted]) }
let invalidStatic = FIRSummedHeadroomPlanner.evaluate(deployment: boosted, configuration: liveConfig)
rejects("cached static FIR failure must not be erased by matrix-only reevaluation") {
    try MatrixRoutingPlaybackAdmission.validateFIR(configuration: liveConfig, deployments: [boosted], cachedReports: [boosted.id: invalidStatic])
}
require(liveConfig.matrixGains == [1, 0, 0, 1] && bank.lanes.count == 2 && bank.lanes[0].coefficients == [1], "admission must leave routing/FIR unchanged")
let independentLFE: [Float] = [1, 0, 0, 1]
let sharedLFE: [Float] = [1, 0, 1, 0]
require(BassManagementRouting.lfeRowIsExclusive(gains: independentLFE, inputCount: 2, outputCount: 2, sub: 1), "valid Bass source")
require(!BassManagementRouting.lfeRowIsExclusive(gains: sharedLFE, inputCount: 2, outputCount: 2, sub: 1), "shared Bass source reject")
require(DolbyLFEGainPolicy.eligibleSourceInputs(gains: sharedLFE, inputCount: 2, outputRoles: [.frontLeft, .lfe]) == nil, "Dolby source conflict reject")
print("MatrixRoutingProfileTests passed (\(checks) checks; no hardware/audio/defaults access).")
