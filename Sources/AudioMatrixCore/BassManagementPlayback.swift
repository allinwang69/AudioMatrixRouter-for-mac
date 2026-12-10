import Foundation

public struct BassManagedMain: Codable, Equatable, Sendable, Identifiable {
    public var endpoint: CalibrationEndpointID
    public var crossoverHz: Double
    public var id: String { endpoint.id }
    public init(endpoint: CalibrationEndpointID, crossoverHz: Double = 80) {
        self.endpoint = endpoint; self.crossoverHz = crossoverHz
    }
}

/// Endpoint identities survive device reordering; indices are resolved afresh
/// against the current selected-device order before every graph start.
public struct BassManagementPlaybackSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var integratedHeadroom = false
    /// Retain the same per-path reserve when crossover/redirect is bypassed.
    public var comparisonLevelMatch = false
    public var requiresPlaybackStage: Bool { enabled || comparisonLevelMatch }
    public var subEndpoint: CalibrationEndpointID?
    public var mains: [BassManagedMain] = []
    public var highPassOrder = BassManagementCrossoverOrder.linkwitzRiley4
    public var lowPassOrder = BassManagementCrossoverOrder.linkwitzRiley4
    public var lfeCutoffHz = 120.0
    public var routeLFE = true
    public var redirectedGainDB = 0.0
    public var lfeGainDB = 0.0
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, integratedHeadroom, comparisonLevelMatch, subEndpoint, mains, highPassOrder, lowPassOrder
        case lfeCutoffHz, routeLFE, redirectedGainDB, lfeGainDB
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        integratedHeadroom = try c.decodeIfPresent(Bool.self, forKey: .integratedHeadroom) ?? false
        comparisonLevelMatch = try c.decodeIfPresent(Bool.self, forKey: .comparisonLevelMatch) ?? false
        subEndpoint = try c.decodeIfPresent(CalibrationEndpointID.self, forKey: .subEndpoint)
        mains = try c.decode([BassManagedMain].self, forKey: .mains)
        highPassOrder = try c.decode(BassManagementCrossoverOrder.self, forKey: .highPassOrder)
        lowPassOrder = try c.decode(BassManagementCrossoverOrder.self, forKey: .lowPassOrder)
        lfeCutoffHz = try c.decode(Double.self, forKey: .lfeCutoffHz)
        routeLFE = try c.decode(Bool.self, forKey: .routeLFE)
        redirectedGainDB = try c.decode(Double.self, forKey: .redirectedGainDB)
        lfeGainDB = try c.decode(Double.self, forKey: .lfeGainDB)
    }
}

public struct BassManagementPlaybackPlan: Equatable, Sendable {
    public let sampleRate: Double
    public let subOutput: Int
    public let mainOutputs: [Int]
    public let crossoverHz: [Double]
    public let settings: BassManagementPlaybackSettings
    public let dolbyLFEGainDB: Double

    public init(settings: BassManagementPlaybackSettings, sampleRate: Double,
                outputEndpoints: [CalibrationEndpointID], dolbyLFEGainDB: Double) throws {
        guard settings.requiresPlaybackStage, sampleRate.isFinite, (32_000...192_000).contains(sampleRate),
              outputEndpoints.count <= routerMaximumChannelCount,
              settings.mains.count <= 32, let sub = settings.subEndpoint,
              Set(outputEndpoints).count == outputEndpoints.count,
              outputEndpoints.allSatisfy({ $0.sampleRate.isFinite && abs($0.sampleRate - sampleRate) < 0.5 }),
              let subIndex = outputEndpoints.firstIndex(of: sub),
              settings.lfeCutoffHz.isFinite, (30...200).contains(settings.lfeCutoffHz),
              settings.redirectedGainDB.isFinite, (-24...12).contains(settings.redirectedGainDB),
              settings.lfeGainDB.isFinite, (-24...12).contains(settings.lfeGainDB),
              dolbyLFEGainDB == 0 || dolbyLFEGainDB == 10 else {
            throw AudioRouterError.invalidConfiguration(L("Bass Management：SUB endpoint、取樣率或增益設定不符；請重新選擇。", "Bass Management: SUB endpoint, sample rate, or gain settings are invalid; please reselect."))
        }
        var mains: [Int] = []
        for main in settings.mains {
            guard main.crossoverHz.isFinite, (30...200).contains(main.crossoverHz),
                  let output = outputEndpoints.firstIndex(of: main.endpoint), output != subIndex,
                  !mains.contains(output) else {
                throw AudioRouterError.invalidConfiguration(L("Bass Management：主聲道已失效、重複，或分頻點超出 30–200 Hz。", "Bass Management: A main channel is unavailable or duplicated, or its crossover frequency is outside 30–200 Hz."))
            }
            mains.append(output)
        }
        self.sampleRate = sampleRate; subOutput = subIndex; mainOutputs = mains
        crossoverHz = settings.mains.map(\.crossoverHz); self.settings = settings
        self.dolbyLFEGainDB = dolbyLFEGainDB
    }

    public var signature: String {
        "bass/\(sampleRate)/\(subOutput)/\(mainOutputs)/\(crossoverHz)/\(settings.highPassOrder.rawValue)/\(settings.lowPassOrder.rawValue)/\(settings.lfeCutoffHz)/\(settings.routeLFE)/\(settings.redirectedGainDB)/\(settings.lfeGainDB)/dolby=\(dolbyLFEGainDB)"
            + (settings.enabled ? "" : "/comparison-dry")
            + (settings.integratedHeadroom ? "/integrated-headroom-v1" : "")
    }
}

public enum BassManagementRouting {
    public static func lfeRowIsExclusive(gains: [Float], inputCount: Int, outputCount: Int, sub: Int) -> Bool {
        guard inputCount > 0, outputCount > 0, gains.count == inputCount * outputCount,
              (0..<outputCount).contains(sub) else { return false }
        for input in 0..<inputCount where abs(gains[sub * inputCount + input]) > 0.001 {
            for output in 0..<outputCount where output != sub {
                if abs(gains[output * inputCount + input]) > 0.001 { return false }
            }
        }
        return gains.allSatisfy(\.isFinite)
    }
}
