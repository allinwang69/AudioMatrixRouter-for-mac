import Foundation

/// Persist logical sources, never HAL object IDs, tap aggregate UUIDs, names
/// or current row/column positions as physical identity.
public struct MatrixRoutingPort: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable { case deviceInput, applicationInput, deviceOutput }
    public struct ID: Codable, Hashable, Sendable {
        public var kind: Kind
        public var sourceID: String
        public var channel: Int
        public init(kind: Kind, sourceID: String, channel: Int) {
            self.kind = kind; self.sourceID = sourceID; self.channel = channel
        }
    }
    public var id: ID
    public var label: String
    public init(kind: Kind, sourceID: String, channel: Int, label: String) {
        id = .init(kind: kind, sourceID: sourceID, channel: channel); self.label = label
    }
}

public struct MatrixRoutingTopology: Codable, Equatable, Sendable {
    public var inputs: [MatrixRoutingPort]
    public var outputs: [MatrixRoutingPort]
    public init(inputs: [MatrixRoutingPort], outputs: [MatrixRoutingPort]) { self.inputs = inputs; self.outputs = outputs }

    public init(configuration: RouterConfiguration, devices: [AudioDeviceDescriptor]) throws {
        var inputs: [MatrixRoutingPort] = [], outputs: [MatrixRoutingPort] = []
        for uid in configuration.selectedInputDeviceUIDs {
            guard let device = devices.first(where: { $0.uid == uid && $0.inputChannelCount > 0 }) else {
                throw MatrixRoutingProfileError(
                    L("找不到輸入裝置 \(uid)；請先確認裝置設定。", "Input device not found (\(uid)); please verify device settings first.")
                )
            }
            let count = min(device.inputChannelCount, routerMaximumChannelCount-inputs.count)
            if count > 0 { for ch in 1...count {
                inputs.append(.init(kind: .deviceInput, sourceID: uid, channel: ch, label: "\(device.name) · In \(ch)"))
            } }
        }
        for route in configuration.appRoutes where route.isEnabled && route.mode == .matrix {
            let count = min(2, routerMaximumChannelCount-inputs.count)
            if count > 0 { for ch in 1...count {
                inputs.append(.init(kind: .applicationInput, sourceID: route.bundleID, channel: ch,
                    label: "\(route.displayName) · \(ch == 1 ? "L" : "R")"))
            } }
        }
        for uid in configuration.selectedOutputDeviceUIDs {
            guard let device = devices.first(where: { $0.uid == uid && $0.outputChannelCount > 0 }) else {
                throw MatrixRoutingProfileError(
                    L("找不到輸出裝置 \(uid)；請先確認裝置設定。", "Output device not found (\(uid)); please verify device settings first.")
                )
            }
            let count = min(device.outputChannelCount, routerMaximumChannelCount-outputs.count)
            if count > 0 { for ch in 1...count {
                outputs.append(.init(kind: .deviceOutput, sourceID: uid, channel: ch, label: "\(device.name) · Out \(ch)"))
            } }
        }
        self.init(inputs: inputs, outputs: outputs)
        try validate()
        guard inputs.count == configuration.matrixInputCount, outputs.count == configuration.matrixOutputCount else {
            throw MatrixRoutingProfileError(
                L(
                    "裝置／App 聲道與 Matrix 尺寸不符；請先同步裝置設定，不會按格子編號猜測對應。",
                    "Device/app channels do not match Matrix dimensions; sync device settings first instead of guessing by slot index."
                )
            )
        }
    }

    public func validate() throws {
        guard !inputs.isEmpty, !outputs.isEmpty, inputs.count <= routerMaximumChannelCount,
              outputs.count <= routerMaximumChannelCount,
              Set(inputs.map(\.id)).count == inputs.count, Set(outputs.map(\.id)).count == outputs.count else {
            throw MatrixRoutingProfileError(
                L("Matrix 需要完整且不重複的輸入／輸出聲道。", "Matrix requires complete, non-duplicate input and output channels.")
            )
        }
        for p in inputs + outputs {
            guard !p.id.sourceID.isEmpty, p.id.sourceID.utf8.count <= 2048,
                  (1...routerMaximumChannelCount).contains(p.id.channel), p.label.count <= 512 else {
                throw MatrixRoutingProfileError(
                    L("聲道識別或名稱格式不合法。", "Invalid channel identifier or label format.")
                )
            }
        }
        guard inputs.allSatisfy({ $0.id.kind != .deviceOutput }), outputs.allSatisfy({ $0.id.kind == .deviceOutput }) else {
            throw MatrixRoutingProfileError(
                L("Profile 輸入／輸出方向不合法。", "Invalid Profile input/output direction.")
            )
        }
    }
}

/// Compact triplets keep sparse routing libraries small even for large grids.
public struct MatrixRoutingConnection: Codable, Equatable, Sendable {
    public var input: Int
    public var output: Int
    public var gain: Float
    public init(input: Int, output: Int, gain: Float) { self.input = input; self.output = output; self.gain = gain }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        input = try c.decode(Int.self); output = try c.decode(Int.self); gain = try c.decode(Float.self)
        guard c.isAtEnd else {
            throw MatrixRoutingProfileError(L("Profile 連線資料欄位過多。", "Too many fields in Profile connection entry."))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer(); try c.encode(input); try c.encode(output); try c.encode(gain)
    }
}

public struct MatrixRoutingProfile: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var createdAt = Date()
    public var modifiedAt = Date()
    public var topology: MatrixRoutingTopology
    public var connections: [MatrixRoutingConnection]
    public var safeSumEnabled: Bool

    public init(name: String, topology: MatrixRoutingTopology, gains: [Float], safeSumEnabled: Bool) throws {
        self.name = try MatrixRoutingProfileLibrary.normalizedName(name)
        self.topology = topology; self.safeSumEnabled = safeSumEnabled
        try topology.validate()
        guard gains.count == topology.inputs.count*topology.outputs.count else {
            throw MatrixRoutingProfileError(L("Matrix 資料長度不符；未儲存。", "Matrix data length mismatch; not saved."))
        }
        connections = gains.indices.filter { gains[$0] != 0 }.map {
            .init(input: $0 % topology.inputs.count, output: $0 / topology.inputs.count, gain: gains[$0])
        }
        try validate()
    }

    public func validate() throws {
        _ = try MatrixRoutingProfileLibrary.normalizedName(name)
        try topology.validate()
        guard createdAt.timeIntervalSince1970.isFinite, modifiedAt.timeIntervalSince1970.isFinite,
              connections.count <= topology.inputs.count*topology.outputs.count else {
            throw MatrixRoutingProfileError(L("Profile 資料數量或日期不合法。", "Invalid Profile connection count or timestamp."))
        }
        var used = Set<Int>(), sums = [Double](repeating: 0, count: topology.outputs.count)
        for c in connections {
            guard topology.inputs.indices.contains(c.input), topology.outputs.indices.contains(c.output),
                  c.gain.isFinite, abs(c.gain) <= 2 else {
                throw MatrixRoutingProfileError(L("Profile 含有無效聲道或增益；不會截斷後套用。", "Profile contains invalid channels or gains; will not clamp and apply."))
            }
            guard used.insert(c.output*topology.inputs.count+c.input).inserted else {
                throw MatrixRoutingProfileError(L("Profile 含有重複連線。", "Profile contains duplicate connections."))
            }
            sums[c.output] += Double(abs(c.gain))
        }
        guard !safeSumEnabled || sums.allSatisfy({ $0 <= 1.000_001 }) else {
            throw MatrixRoutingProfileError(L("Profile 宣告 Safe Sum 開啟，但路由總增益超過 1。", "Profile declares Safe Sum enabled, but summed routing gain exceeds 1."))
        }
    }

    /// Whole replacement, not merge. Extra current ports are explicitly mute.
    /// All saved identities must resolve; missing hardware never falls back to
    /// a similarly named device or the same ordinal position.
    public func resolvedGains(for current: MatrixRoutingTopology) throws -> [Float] {
        try validate(); try current.validate()
        let ins = Dictionary(uniqueKeysWithValues: current.inputs.enumerated().map { ($0.element.id,$0.offset) })
        let outs = Dictionary(uniqueKeysWithValues: current.outputs.enumerated().map { ($0.element.id,$0.offset) })
        let inputMap = try topology.inputs.map { p -> Int in
            guard let i = ins[p.id] else {
                throw MatrixRoutingProfileError(
                    L("缺少輸入：\(p.label)。請先選取原裝置／App 來源。", "Missing input: \(p.label). Please select the original device/app source first.")
                )
            }; return i
        }
        let outputMap = try topology.outputs.map { p -> Int in
            guard let i = outs[p.id] else {
                throw MatrixRoutingProfileError(
                    L("缺少輸出：\(p.label)。不會改送其他喇叭。", "Missing output: \(p.label). Will not reroute to other speakers.")
                )
            }; return i
        }
        var gains = [Float](repeating: 0, count: current.inputs.count*current.outputs.count)
        for c in connections { gains[outputMap[c.output]*current.inputs.count+inputMap[c.input]] = c.gain }
        return gains
    }
}

public struct MatrixRoutingProfileLibrary: Codable, Equatable, Sendable {
    public static let preferencesKey = "matrixRoutingProfileLibraryV1"
    public static let selectionKey = "matrixRoutingSelectedProfileID"
    public static let maximumDataBytes = 16*1024*1024
    public static let maximumProfileCount = 64
    public var schemaVersion = 1
    public var profiles: [MatrixRoutingProfile] = []
    public init() {}

    public static func normalizedName(_ name: String) throws -> String {
        let value = name.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
        guard !value.isEmpty, value.count <= 80, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw MatrixRoutingProfileError(
                L("名稱需要 1–80 個字，不可含控制字元。", "Name must be 1–80 characters and contain no control characters.")
            )
        }
        return value
    }
    public func validate() throws {
        guard schemaVersion == 1, profiles.count <= Self.maximumProfileCount,
              Set(profiles.map(\.id)).count == profiles.count else {
            throw MatrixRoutingProfileError(L("Profile 清單版本、數量或識別不合法。", "Invalid Profile library version, count, or identifiers."))
        }
        var names = Set<String>()
        for p in profiles {
            try p.validate()
            let name = try Self.normalizedName(p.name).folding(options: [.caseInsensitive,.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            guard names.insert(name).inserted else {
                throw MatrixRoutingProfileError(L("名稱重複；請改名，或明確選擇覆寫該 Profile。", "Duplicate name; please choose another name or explicitly overwrite the existing Profile."))
            }
        }
    }
    public func encoded() throws -> Data {
        try validate()
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maximumDataBytes else {
            throw MatrixRoutingProfileError(
                L("Profile 清單超過 16 MB；未覆寫舊資料，請刪除不需要的 Profile。", "Profile library exceeds 16 MB; existing data preserved. Delete unused Profiles first.")
            )
        }
        return data
    }
    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumDataBytes else {
            throw MatrixRoutingProfileError(L("Profile 清單容量超出上限。", "Profile library size exceeds the maximum limit."))
        }
        let value = try JSONDecoder().decode(Self.self, from: data); try value.validate(); return value
    }
}

public struct MatrixRoutingProfileError: LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Shared read-only oracle: no DSP mutation, automatic dry or diagnostic
/// reconciliation. Checks both sides of an in-flight bank transaction.
public enum MatrixRoutingPlaybackAdmission {
    public static func validateFIR(configuration: RouterConfiguration,
                                   deployments: [FIRPlaybackDeployment],
                                   cachedReports: [UUID: FIRSummedHeadroomReport] = [:]) throws {
        guard configuration.matrixInputCount > 0, configuration.matrixInputCount <= routerMaximumChannelCount,
              configuration.matrixOutputCount > 0, configuration.matrixOutputCount <= routerMaximumChannelCount,
              configuration.matrixGains.count == configuration.matrixInputCount * configuration.matrixOutputCount,
              configuration.matrixGains.allSatisfy({ $0.isFinite && abs($0) <= 2 }) else {
            throw MatrixRoutingProfileError(
                L("Matrix Profile 尺寸或增益不合法。", "Invalid Matrix Profile dimensions or gain values.")
            )
        }
        for deployment in deployments {
            let mapped = Set(deployment.lanes.map(\.logicalOutputIndex))
            for output in 0..<configuration.matrixOutputCount where !mapped.contains(output) {
                let row = output * configuration.matrixInputCount
                guard !(0..<configuration.matrixInputCount).contains(where: { abs(configuration.matrixGains[row + $0]) > 0.000_001 }) else {
                    throw MatrixRoutingProfileError(
                        L("OUT \(output + 1) 沒有 latency-matched FIR lane；Profile 未套用。", "OUT \(output + 1) has no latency-matched FIR lane; Profile not applied.")
                    )
                }
            }
            let base = cachedReports[deployment.id]
                ?? FIRSummedHeadroomPlanner.evaluate(deployment: deployment, configuration: configuration)
            // The legacy matrix-only reevaluator regenerates its issue list.
            // It must not erase a static FIR failure when used as admission.
            guard !base.lanes.isEmpty, base.globalIssues.isEmpty,
                  base.lanes.count == deployment.lanes.count,
                  Set(base.lanes.map(\.logicalOutputIndex)) == mapped,
                  base.lanes.allSatisfy({ lane in
                      lane.untrimmedFIRPeakGain.isFinite && lane.untrimmedFIRPeakGain >= 0
                        && lane.laneCorrectionGain.isFinite && lane.laneCorrectionGain > 0 && lane.laneCorrectionGain <= 1
                        && lane.wetFIRPeakGain.isFinite && lane.wetFIRPeakGain >= 0 && lane.wetFIRPeakGain <= 1.000_01
                        && lane.complementaryCrossfadePeakGain.isFinite
                        && lane.complementaryCrossfadePeakGain >= 1 && lane.complementaryCrossfadePeakGain <= 1.000_01
                  }) else {
                throw MatrixRoutingProfileError(
                    L(
                        "目前 FIR 靜態增益證據不安全；Profile 未套用。\(base.blockingSummary)",
                        "Current FIR static gain evidence is unsafe; Profile not applied. \(base.blockingSummary)"
                    )
                )
            }
            let report = FIRSummedHeadroomPlanner.reevaluateMatrix(report: base, configuration: configuration)
            guard report.isSafe else {
                throw MatrixRoutingProfileError(
                    L(
                        "Profile 超出目前 FIR headroom；原路由與 FIR 保留。\(report.blockingSummary)",
                        "Profile exceeds current FIR headroom; existing routing and FIR preserved. \(report.blockingSummary)"
                    )
                )
            }
        }
    }
}
