import Foundation

/// Strict, bounded commands: JSON numbers/strings cannot masquerade as toggles.
public enum LANQuickCommand: Decodable, Equatable, Sendable {
    case loudness(Bool), retryLoudness, bass(Bool), bassComparison(Bool)
    case dolby(Bool), dolbyMode(DolbyLFEHeadroomMode), emergencySub
    case subEnabled(Bool), subAttenuation(Double)
    case routingProfile(UUID)

    private enum Keys: String, CodingKey { case action, enabled, mode, db, id }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(String.self, forKey: .action) {
        case "loudness": self = .loudness(try c.decode(Bool.self, forKey: .enabled))
        case "retryLoudness": self = .retryLoudness
        case "bass": self = .bass(try c.decode(Bool.self, forKey: .enabled))
        case "bassComparison": self = .bassComparison(try c.decode(Bool.self, forKey: .enabled))
        case "dolby": self = .dolby(try c.decode(Bool.self, forKey: .enabled))
        case "dolbyMode": self = .dolbyMode(try c.decode(DolbyLFEHeadroomMode.self, forKey: .mode))
        case "emergencySub": self = .emergencySub
        case "subEnabled": self = .subEnabled(try c.decode(Bool.self, forKey: .enabled))
        case "routingProfile": self = .routingProfile(try c.decode(UUID.self, forKey: .id))
        case "subAttenuation":
            let value = try c.decode(Double.self, forKey: .db)
            guard let db = OutputSafetyGainPolicy.normalizedAttenuation(value) else {
                throw DecodingError.dataCorruptedError(forKey: .db, in: c, debugDescription: "SUB attenuation must be -48...0 dB")
            }
            self = .subAttenuation(db)
        default:
            throw DecodingError.dataCorruptedError(forKey: .action, in: c, debugDescription: "Unknown LAN action")
        }
    }
}
