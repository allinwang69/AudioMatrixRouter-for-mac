import AudioMatrixCore
import Foundation

let profile = UUID().uuidString
let tools = AMRControlProtocol.tools
let names = tools.compactMap { $0["name"] as? String }
precondition(names.count == Set(names).count)
precondition(Set(AMRControlProtocol.legacyNames).isSubset(of: Set(names)))
precondition(names.count == 24)
for tool in CalibrationMCPTools.tools {
    guard let name = tool["name"] as? String, let schema = tool["inputSchema"] as? [String: Any],
        let properties = schema["properties"] as? [String: Any]
    else { fatalError("Malformed tool schema") }
    precondition(schema["additionalProperties"] as? Bool == false)
    precondition(!AMRControlProtocol.valid(name, arguments: ["unexpected": true]))
    precondition(Set(schema["required"] as? [String] ?? []).isSubset(of: Set(properties.keys)))
}
let measurement: [String: Any] = [
    "profileID": profile, "positionID": "MLP", "purpose": "before", "channelIDs": ["Out1"],
    "signalDBFS": -35.0, "subAttenuationDB": -51.22, "maximumAttempts": 4,
]
for purpose in MeasurementPurpose.allCases {
    var args = measurement
    args["purpose"] = purpose.rawValue
    precondition(AMRControlProtocol.valid("amr_calibration_measure", arguments: args))
}
for (key, value) in [
    ("signalDBFS", Double.nan as Any), ("signalDBFS", true as Any), ("signalDBFS", -10 as Any),
    ("maximumAttempts", 2.4 as Any), ("maximumAttempts", 21 as Any),
    ("channelIDs", ["Out1", "Out1"] as Any), ("positionID", NSNull() as Any), ("unknown", 1 as Any),
] {
    var args = measurement
    args[key] = value
    precondition(
        !AMRControlProtocol.valid("amr_calibration_measure", arguments: args), "Accepted invalid \(key)"
    )
}
let nested: [String: Any] = [
    "profileID": profile, "action": "apply",
    "settings": ["mains": [["channelID": "Out1", "crossoverHz": 80]], "enabled": true],
]
precondition(AMRControlProtocol.valid("amr_calibration_bass", arguments: nested))
for invalid: [String: Any] in [
    ["enabled": 1], ["mains": [["channelID": "Out1", "crossoverHz": 300]]],
    ["mains": [["channelID": "Out1", "crossoverHz": 80, "gain": 20]]],
    ["enabled": true, "eraseFiles": true],
] {
    precondition(
        !AMRControlProtocol.valid(
            "amr_calibration_bass",
            arguments: ["profileID": profile, "action": "apply", "settings": invalid]))
}
precondition(
    AMRControlProtocol.valid(
        "amr_calibration_drc",
        arguments: [
            "action": "preview", "profileID": profile,
            "settings": ["tapCount": 131072, "maximumBoostDB": 12.0],
        ]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_drc",
        arguments: ["action": "preview", "profileID": profile, "settings": ["tapCount": 131073]]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_drc",
        arguments: ["action": "preview", "profileID": profile, "settings": ["maximumBoostDB": 13.0]]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_position",
        arguments: ["action": "create", "profileID": profile, "name": "P", "pose": ["pitch": 95.0]]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_measure",
        arguments: [
            "profileID": profile, "positionID": "MLP", "purpose": "before", "channelIDs": ["Out1"],
            "maximumAttempts": 13,
        ]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_profile", arguments: ["action": "delete", "profileID": profile, "confirm": 1]))
let session = "MLP-test"
let raw = try JSONSerialization.data(withJSONObject: [
    "profileID": profile, "sessionID": session, "action": "repeatability",
])
let decoded = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
precondition(AMRControlProtocol.valid("amr_calibration_analysis", arguments: decoded))
precondition(
    AMRControlProtocol.valid(
        "amr_calibration_analysis",
        arguments: [
            "profileID": profile, "action": "broadband_levels", "includeActiveFIR": true,
            "channelIDs": ["Out1", "Out2"],
        ]))
precondition(
    AMRControlProtocol.valid(
        "amr_calibration_analysis",
        arguments: [
            "profileID": profile, "action": "crossover_optimize", "channelID": "Out1",
            "searchSpanMS": 25.0,
        ]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_analysis",
        arguments: ["profileID": profile, "action": "broadband_levels", "includeActiveFIR": 1]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_analysis",
        arguments: ["profileID": profile, "action": "crossover_optimize", "searchSpanMS": 0.5]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_analysis",
        arguments: ["profileID": profile, "action": "crossover_optimize", "searchSpanMS": 105.0]))
// Build 213: optional manual mains-hum exclusion & explicit context matching on crossover_optimize / bassAfter.
precondition(
    AMRControlProtocol.valid(
        "amr_calibration_measure",
        arguments: [
            "profileID": profile, "positionID": "MLP", "purpose": "bassAfter",
            "channelIDs": ["Out1"], "signalDBFS": -18.0, "mainsHumExclusion": "hz60",
        ]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_measure",
        arguments: [
            "profileID": profile, "positionID": "MLP", "purpose": "bassAfter",
            "channelIDs": ["Out1"], "mainsHumExclusion": "hz120",
        ]))
precondition(
    AMRControlProtocol.valid(
        "amr_calibration_analysis",
        arguments: [
            "profileID": profile, "action": "crossover_optimize", "channelID": "Out1",
            "signalDBFS": -18.0, "referenceID": "Out3", "mainsHumExclusion": "hz50",
        ]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_analysis",
        arguments: [
            "profileID": profile, "action": "crossover_optimize", "signalDBFS": -10.0,
        ]))
// Build 215: optional compensatePreTrim boolean on amr_calibration_measure
precondition(
    AMRControlProtocol.valid(
        "amr_calibration_measure",
        arguments: [
            "profileID": profile, "positionID": "MLP", "purpose": "firAfter",
            "channelIDs": ["Out17"], "compensatePreTrim": true,
        ]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_measure",
        arguments: [
            "profileID": profile, "positionID": "MLP", "purpose": "firAfter",
            "channelIDs": ["Out17"], "compensatePreTrim": "yes",
        ]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_drc",
        arguments: ["action": "multi_preview", "profileID": profile, "speakerID": "spk-1", "campaignID": profile]))
precondition(
    !AMRControlProtocol.valid(
        "amr_calibration_campaign",
        arguments: ["action": "create", "profileID": profile, "preset": "five"]))
precondition(
    AMRControlProtocol.valid(
        "amr_calibration_campaign",
        arguments: ["action": "create", "profileID": profile, "preset": "one"]))
print(
    "Calibration MCP catalogue, eight measurement purposes, strict nested schema and non-finite/boolean/integer rejection passed"
)
