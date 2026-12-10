import CoreAudio
import Foundation

public let routerMaximumChannelCount = 1_024

public struct SampleRateRange: Codable, Hashable, Sendable {
    public let minimum: Double
    public let maximum: Double

    public init(minimum: Double, maximum: Double) {
        self.minimum = minimum
        self.maximum = maximum
    }

    public func contains(_ sampleRate: Double) -> Bool {
        sampleRate >= minimum && sampleRate <= maximum
    }
}

public struct AudioDeviceDescriptor: Identifiable, Hashable, Sendable {
    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let manufacturer: String
    public let inputChannelCount: Int
    public let outputChannelCount: Int
    public let nominalSampleRate: Double
    public let availableSampleRates: [SampleRateRange]
    public let isDefaultInput: Bool
    public let isDefaultOutput: Bool

    public init(
        id: AudioObjectID,
        uid: String,
        name: String,
        manufacturer: String,
        inputChannelCount: Int,
        outputChannelCount: Int,
        nominalSampleRate: Double,
        availableSampleRates: [SampleRateRange],
        isDefaultInput: Bool,
        isDefaultOutput: Bool
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.manufacturer = manufacturer
        self.inputChannelCount = inputChannelCount
        self.outputChannelCount = outputChannelCount
        self.nominalSampleRate = nominalSampleRate
        self.availableSampleRates = availableSampleRates
        self.isDefaultInput = isDefaultInput
        self.isDefaultOutput = isDefaultOutput
    }

    public func supports(sampleRate: Double) -> Bool {
        availableSampleRates.isEmpty || availableSampleRates.contains { $0.contains(sampleRate) }
    }
}

public struct AudioProcessDescriptor: Identifiable, Hashable, Sendable {
    public var id: String { bundleID }
    public let bundleID: String
    public let name: String
    public let processObjectIDs: [AudioObjectID]
    public let pids: [pid_t]
    public let outputDeviceUIDs: [String]

    public init(
        bundleID: String,
        name: String,
        processObjectIDs: [AudioObjectID],
        pids: [pid_t],
        outputDeviceUIDs: [String] = []
    ) {
        self.bundleID = bundleID
        self.name = name
        self.processObjectIDs = processObjectIDs
        self.pids = pids
        self.outputDeviceUIDs = outputDeviceUIDs
    }
}

public enum AppRoutingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case direct
    case matrix

    public var id: String { rawValue }
    public var title: String { self == .direct ? L("直接輸出", "Direct Output") : L("送入 Matrix", "Route to Matrix") }
}

public struct AppRouteConfiguration: Codable, Equatable, Identifiable, Sendable {
    public var id: String { bundleID }
    public var bundleID: String
    public var displayName: String
    public var mode: AppRoutingMode
    public var outputDeviceUIDs: [String]
    public var isEnabled: Bool
    public var gainTrimDB: Double

    public init(
        bundleID: String,
        displayName: String,
        mode: AppRoutingMode = .direct,
        outputDeviceUIDs: [String] = [],
        isEnabled: Bool = false,
        gainTrimDB: Double = 0
    ) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.mode = mode
        self.outputDeviceUIDs = outputDeviceUIDs
        self.isEnabled = isEnabled
        self.gainTrimDB = gainTrimDB
        normalize()
    }

    public mutating func normalize() {
        gainTrimDB = min(12, max(-24, gainTrimDB.isFinite ? gainTrimDB : 0))
        var seen = Set<String>()
        outputDeviceUIDs = outputDeviceUIDs.filter { seen.insert($0).inserted }
        outputDeviceUIDs = Array(outputDeviceUIDs.prefix(1))
    }

    private enum CodingKeys: String, CodingKey {
        case bundleID
        case displayName
        case mode
        case outputDeviceUIDs
        case isEnabled
        case gainTrimDB
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        bundleID = try values.decode(String.self, forKey: .bundleID)
        displayName = try values.decodeIfPresent(String.self, forKey: .displayName) ?? bundleID
        mode = try values.decodeIfPresent(AppRoutingMode.self, forKey: .mode) ?? .direct
        outputDeviceUIDs = try values.decodeIfPresent([String].self, forKey: .outputDeviceUIDs) ?? []
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        gainTrimDB = try values.decodeIfPresent(Double.self, forKey: .gainTrimDB) ?? 0
        normalize()
    }
}

public struct RouterConfiguration: Codable, Equatable, Sendable {
    public var schemaVersion = 4
    public var selectedInputDeviceUIDs: [String]
    public var selectedOutputDeviceUIDs: [String]
    public var appRoutes: [AppRouteConfiguration]
    public var sampleRate: Double
    public var bufferFrameSize: Int
    public var matrixInputCount: Int
    public var matrixOutputCount: Int
    public var matrixGains: [Float]
    public var safeSumEnabled: Bool

    public init(
        selectedInputDeviceUIDs: [String] = [],
        selectedOutputDeviceUIDs: [String] = [],
        appRoutes: [AppRouteConfiguration] = [],
        sampleRate: Double = 48_000,
        bufferFrameSize: Int = 256,
        matrixInputCount: Int = 1,
        matrixOutputCount: Int = 1,
        matrixGains: [Float] = [1],
        safeSumEnabled: Bool = true
    ) {
        self.selectedInputDeviceUIDs = selectedInputDeviceUIDs
        self.selectedOutputDeviceUIDs = selectedOutputDeviceUIDs
        self.appRoutes = appRoutes
        self.sampleRate = sampleRate
        self.bufferFrameSize = bufferFrameSize
        self.matrixInputCount = Self.clampedChannelCount(matrixInputCount)
        self.matrixOutputCount = Self.clampedChannelCount(matrixOutputCount)
        self.safeSumEnabled = safeSumEnabled
        let normalized = Self.normalizedMatrix(
            matrixGains,
            inputCount: self.matrixInputCount,
            outputCount: self.matrixOutputCount
        )
        self.matrixGains = safeSumEnabled
            ? Self.safeSummedMatrix(
                normalized,
                inputCount: self.matrixInputCount,
                outputCount: self.matrixOutputCount
            ) : normalized
    }

    public static func identityMatrix(inputCount: Int, outputCount: Int) -> [Float] {
        let inputs = clampedChannelCount(inputCount)
        let outputs = clampedChannelCount(outputCount)
        var result = Array(repeating: Float.zero, count: inputs * outputs)
        for channel in 0..<min(inputs, outputs) {
            result[channel * inputs + channel] = 1
        }
        return result
    }

    public static func normalizedMatrix(
        _ gains: [Float],
        inputCount: Int,
        outputCount: Int
    ) -> [Float] {
        let cellCount = clampedChannelCount(inputCount) * clampedChannelCount(outputCount)
        var result = Array(gains.prefix(cellCount))
        if result.count < cellCount {
            result.append(contentsOf: repeatElement(0, count: cellCount - result.count))
        }
        return result.map { gain in
            guard gain.isFinite else { return 0 }
            return min(2, max(-2, gain))
        }
    }

    /// Attenuates each output row only when its absolute gain sum exceeds
    /// unity. Existing rows at or below unity are never raised, which avoids
    /// source-activity-dependent gain jumps.
    public static func safeSummedMatrix(
        _ gains: [Float],
        inputCount: Int,
        outputCount: Int
    ) -> [Float] {
        let inputs = clampedChannelCount(inputCount)
        let outputs = clampedChannelCount(outputCount)
        var result = normalizedMatrix(
            gains,
            inputCount: inputs,
            outputCount: outputs
        )
        for output in 0..<outputs {
            let rowStart = output * inputs
            var sum: Double = 0
            for input in 0..<inputs {
                sum += Double(abs(result[rowStart + input]))
            }
            guard sum > 1.000_001, sum.isFinite else { continue }
            let scale = Float(1 / sum)
            for input in 0..<inputs {
                result[rowStart + input] *= scale
            }
        }
        return result
    }

    public mutating func normalize() {
        matrixInputCount = Self.clampedChannelCount(matrixInputCount)
        matrixOutputCount = Self.clampedChannelCount(matrixOutputCount)
        matrixGains = Self.normalizedMatrix(
            matrixGains,
            inputCount: matrixInputCount,
            outputCount: matrixOutputCount
        )
        if safeSumEnabled {
            matrixGains = Self.safeSummedMatrix(
                matrixGains,
                inputCount: matrixInputCount,
                outputCount: matrixOutputCount
            )
        }
        sampleRate = [44_100.0, 48_000.0, 96_000.0].contains(sampleRate) ? sampleRate : 48_000
        bufferFrameSize = min(4_096, max(32, bufferFrameSize))
        selectedInputDeviceUIDs = Self.uniqued(selectedInputDeviceUIDs)
        selectedOutputDeviceUIDs = Self.uniqued(selectedOutputDeviceUIDs)
        var seenRoutes = Set<String>()
        appRoutes = appRoutes.filter { !$0.bundleID.isEmpty && seenRoutes.insert($0.bundleID).inserted }
        for index in appRoutes.indices {
            appRoutes[index].normalize()
        }
        schemaVersion = 4
    }

    public mutating func resizeMatrix(inputCount: Int, outputCount: Int) {
        let newInputs = Self.clampedChannelCount(inputCount)
        let newOutputs = Self.clampedChannelCount(outputCount)
        guard newInputs != matrixInputCount || newOutputs != matrixOutputCount else {
            matrixGains = Self.normalizedMatrix(
                matrixGains,
                inputCount: newInputs,
                outputCount: newOutputs
            )
            if safeSumEnabled {
                matrixGains = Self.safeSummedMatrix(
                    matrixGains,
                    inputCount: newInputs,
                    outputCount: newOutputs
                )
            }
            return
        }

        let oldInputs = matrixInputCount
        let oldOutputs = matrixOutputCount
        let oldGains = matrixGains
        var resized = Array(repeating: Float.zero, count: newInputs * newOutputs)
        for output in 0..<min(oldOutputs, newOutputs) {
            for input in 0..<min(oldInputs, newInputs) {
                let oldIndex = output * oldInputs + input
                if oldGains.indices.contains(oldIndex) {
                    resized[output * newInputs + input] = oldGains[oldIndex]
                }
            }
        }
        for channel in 0..<min(newInputs, newOutputs)
            where channel >= oldInputs || channel >= oldOutputs {
            resized[channel * newInputs + channel] = 1
        }
        matrixInputCount = newInputs
        matrixOutputCount = newOutputs
        matrixGains = safeSumEnabled
            ? Self.safeSummedMatrix(
                resized,
                inputCount: newInputs,
                outputCount: newOutputs
            ) : resized
    }

    private static func clampedChannelCount(_ value: Int) -> Int {
        min(routerMaximumChannelCount, max(1, value))
    }

    private static func uniqued(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case selectedInputDeviceUIDs
        case selectedOutputDeviceUIDs
        case appRoutes
        case sampleRate
        case bufferFrameSize
        case matrixInputCount
        case matrixOutputCount
        case matrixGains
        case safeSumEnabled
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case systemAudioMode
        case selectedApplicationBundleIDs
    }

    private enum LegacySystemAudioMode: String, Decodable {
        case off
        case selectedApplications
        case allApplications
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        selectedInputDeviceUIDs = try values.decodeIfPresent([String].self, forKey: .selectedInputDeviceUIDs) ?? []
        selectedOutputDeviceUIDs = try values.decodeIfPresent([String].self, forKey: .selectedOutputDeviceUIDs) ?? []
        appRoutes = try values.decodeIfPresent([AppRouteConfiguration].self, forKey: .appRoutes) ?? []
        sampleRate = try values.decodeIfPresent(Double.self, forKey: .sampleRate) ?? 48_000
        bufferFrameSize = try values.decodeIfPresent(Int.self, forKey: .bufferFrameSize) ?? 256
        let decodedGains = try values.decodeIfPresent([Float].self, forKey: .matrixGains) ?? [1]
        let legacySide = max(1, Int(Double(decodedGains.count).squareRoot()))
        matrixInputCount = try values.decodeIfPresent(Int.self, forKey: .matrixInputCount) ?? legacySide
        matrixOutputCount = try values.decodeIfPresent(Int.self, forKey: .matrixOutputCount) ?? legacySide
        matrixGains = decodedGains
        safeSumEnabled = try values.decodeIfPresent(Bool.self, forKey: .safeSumEnabled) ?? true
        if appRoutes.isEmpty {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            let mode = try legacy.decodeIfPresent(
                LegacySystemAudioMode.self,
                forKey: .systemAudioMode
            ) ?? .off
            let bundleIDs = try legacy.decodeIfPresent(
                [String].self,
                forKey: .selectedApplicationBundleIDs
            ) ?? []
            if mode == .selectedApplications {
                appRoutes = Self.uniqued(bundleIDs).map {
                    AppRouteConfiguration(
                        bundleID: $0,
                        displayName: $0,
                        mode: .matrix,
                        isEnabled: true
                    )
                }
            }
        }
        schemaVersion = 4
        normalize()
    }
}

public struct RoutingLayout: Sendable {
    public let inputLabels: [String]
    public let outputLabels: [String]

    public init(
        inputLabels: [String],
        outputLabels: [String]
    ) {
        self.inputLabels = Self.paddedLabels(inputLabels, prefix: "IN")
        self.outputLabels = Self.paddedLabels(outputLabels, prefix: "OUT")
    }

    private static func paddedLabels(_ labels: [String], prefix: String) -> [String] {
        Array(labels.prefix(routerMaximumChannelCount))
    }
}

public enum RouterRunState: Equatable, Sendable {
    case stopped
    case starting
    case running(sampleRate: Double, bufferFrames: Int)
    case failed(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .stopped: return L("已停止", "Stopped")
        case .starting: return L("啟動中…", "Starting…")
        case .running(let sampleRate, let frames):
            return L("運作中 · \(Int(sampleRate)) Hz · \(frames) frames", "Running · \(Int(sampleRate)) Hz · \(frames) frames")
        case .failed(let message): return L("錯誤 · \(message)", "Error · \(message)")
        }
    }
}

public enum GainScale {
    public static let silenceDB: Float = -60

    public static func linear(fromDecibels decibels: Float, inverted: Bool = false) -> Float {
        guard decibels > silenceDB else { return 0 }
        let value = powf(10, decibels / 20)
        return inverted ? -value : value
    }

    public static func decibels(fromLinear linear: Float) -> Float {
        guard abs(linear) > 0.001 else { return silenceDB }
        return max(silenceDB, 20 * log10f(abs(linear)))
    }
}
