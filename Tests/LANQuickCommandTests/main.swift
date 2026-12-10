import AudioMatrixCore
import Foundation

var checks = 0
func decode(_ json: String) throws -> LANQuickCommand {
    try JSONDecoder().decode(LANQuickCommand.self, from: Data(json.utf8))
}
for (action, make) in [
    ("loudness", LANQuickCommand.loudness), ("bass", LANQuickCommand.bass),
    ("bassComparison", LANQuickCommand.bassComparison), ("dolby", LANQuickCommand.dolby),
    ("subEnabled", LANQuickCommand.subEnabled)
] {
    for enabled in [true, false] {
        let actual = try decode("{\"action\":\"\(action)\",\"enabled\":\(enabled)}")
        precondition(actual == make(enabled))
        checks += 1
    }
    for bad in ["0", "1", "\"true\"", "null", "{}", "[]"] {
        do { _ = try decode("{\"action\":\"\(action)\",\"enabled\":\(bad)}"); fatalError("Non-bool accepted") }
        catch { checks += 1 }
    }
    do { _ = try decode("{\"action\":\"\(action)\"}"); fatalError("Missing bool accepted") }
    catch { checks += 1 }
}
for mode in DolbyLFEHeadroomMode.allCases {
    let actual = try decode("{\"action\":\"dolbyMode\",\"mode\":\"\(mode.rawValue)\"}")
    precondition(actual == .dolbyMode(mode))
    checks += 1
}
for (action, value) in [("retryLoudness", LANQuickCommand.retryLoudness), ("emergencySub", .emergencySub)] {
    let actual = try decode("{\"action\":\"\(action)\"}")
    precondition(actual == value); checks += 1
}
for bad in ["{}", "[]", "null", "{\"action\":\"unknown\"}", "{\"action\":\"dolbyMode\",\"mode\":\"unsafe\"}", "{\"action\":\"dolbyMode\"}"] {
    do { _ = try decode(bad); fatalError("Invalid command accepted") }
    catch { checks += 1 }
}
for db in [-48.0, -23.5, -1, 0] {
    let actual = try decode("{\"action\":\"subAttenuation\",\"db\":\(db)}")
    precondition(actual == .subAttenuation(db)); checks += 1
}
for bad in ["-49", "0.1", "true", "null", "\"-20\"", "1e999", "{}"] {
    do { _ = try decode("{\"action\":\"subAttenuation\",\"db\":\(bad)}"); fatalError("Invalid SUB dB accepted") }
    catch { checks += 1 }
}
do { _ = try decode("{\"action\":\"subAttenuation\"}"); fatalError("Missing dB accepted") }
catch { checks += 1 }
print("LANQuickCommandTests: \(checks) checks passed; no network, preferences or audio access")
let profileID = UUID(uuidString: "12345678-1234-1234-1234-123456789abc")!
let profileCommand = try decode("{\"action\":\"routingProfile\",\"id\":\"\(profileID.uuidString)\"}")
precondition(profileCommand == .routingProfile(profileID))
for bad in ["null", "true", "123", "\"\"", "\"not-a-uuid\""] {
    do { _ = try decode("{\"action\":\"routingProfile\",\"id\":\(bad)}"); fatalError("Bad profile ID accepted") }
    catch { }
}
do { _ = try decode("{\"action\":\"routingProfile\"}"); fatalError("Missing profile ID accepted") }
catch { }
print("LAN routing profile command: 7 UUID decoding checks passed")
