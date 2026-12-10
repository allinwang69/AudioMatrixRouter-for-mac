import Foundation

/// Stable identity for one real loudspeaker. It is deliberately independent
/// of Core Audio device order, channel order, and sample rate.
public struct PhysicalSpeakerID: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    public var rawValue: String
    public var id: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init() {
        rawValue = UUID().uuidString.lowercased()
    }

    public static func legacy(deviceUID: String, channel: Int) -> Self {
        let encodedUID = Data(deviceUID.utf8).base64EncodedString()
        return Self(rawValue: "legacy-endpoint:\(encodedUID)#\(max(1, channel))")
    }
}

/// Replaceable binding from a stable physical speaker to a Core Audio output.
/// Sample rate belongs to a filter/measurement compatibility record, not here.
public struct PhysicalSpeakerEndpointBinding: Codable, Equatable, Hashable, Sendable {
    public var deviceUID: String
    public var channel: Int

    public init(deviceUID: String, channel: Int) {
        self.deviceUID = deviceUID
        self.channel = max(1, channel)
    }

    mutating func normalize() {
        channel = max(1, channel)
    }
}

public struct CartesianPositionMeters: Codable, Equatable, Sendable {
    /// Right is positive X, forward is positive Y, and up is positive Z.
    public var x: Double
    public var y: Double
    public var z: Double

    public init(x: Double = 0, y: Double = 0, z: Double = 0) {
        self.x = x
        self.y = y
        self.z = z
        normalize()
    }

    mutating func normalize() {
        if !x.isFinite { x = 0 }
        if !y.isFinite { y = 0 }
        if !z.isFinite { z = 0 }
    }
}

/// Reserved pose metadata only. Geometry/VBAP must not consume it until the
/// 0.15.x validation stage defines layout rules and fallbacks.
public struct ListenerPose: Codable, Equatable, Sendable {
    public var position: CartesianPositionMeters
    public var yawDegrees: Double
    public var pitchDegrees: Double
    public var rollDegrees: Double

    public init(
        position: CartesianPositionMeters = .init(),
        yawDegrees: Double = 0,
        pitchDegrees: Double = 0,
        rollDegrees: Double = 0
    ) {
        self.position = position
        self.yawDegrees = yawDegrees
        self.pitchDegrees = pitchDegrees
        self.rollDegrees = rollDegrees
        normalize()
    }

    mutating func normalize() {
        position.normalize()
        yawDegrees = Self.normalizedAngle(yawDegrees)
        pitchDegrees = min(90, max(-90, pitchDegrees.isFinite ? pitchDegrees : 0))
        rollDegrees = Self.normalizedAngle(rollDegrees)
    }

    private static func normalizedAngle(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        var angle = value.truncatingRemainder(dividingBy: 360)
        if angle >= 180 { angle -= 360 }
        if angle < -180 { angle += 360 }
        return angle
    }
}

public struct MeasurementPositionID: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    public var rawValue: String
    public var id: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init() {
        rawValue = UUID().uuidString.lowercased()
    }

    public static func legacy(profileID: UUID) -> Self {
        Self(rawValue: "legacy-profile:\(profileID.uuidString.lowercased())")
    }
}

public enum MeasurementPositionKind: String, Codable, CaseIterable, Sendable {
    case mainListeningPosition
    case secondary
    case validation
}

public struct MeasurementPosition: Codable, Equatable, Identifiable, Sendable {
    public var id: MeasurementPositionID
    public var name: String
    public var kind: MeasurementPositionKind
    public var listenerPose: ListenerPose?
    public var notes: String

    public init(
        id: MeasurementPositionID = .init(),
        name: String,
        kind: MeasurementPositionKind = .secondary,
        listenerPose: ListenerPose? = nil,
        notes: String = ""
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.listenerPose = listenerPose
        self.notes = notes
        normalize()
    }

    mutating func normalize() {
        if id.rawValue.isEmpty { id = .init() }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = L("未命名位置", "Unnamed Position") }
        listenerPose?.normalize()
    }
}

public struct PhysicalSpeaker: Codable, Equatable, Identifiable, Sendable {
    public var id: PhysicalSpeakerID
    public var name: String
    public var endpointBinding: PhysicalSpeakerEndpointBinding?
    public var role: CalibrationChannelRole?
    public var position: CartesianPositionMeters?
    public var notes: String

    public init(
        id: PhysicalSpeakerID = .init(),
        name: String,
        endpointBinding: PhysicalSpeakerEndpointBinding? = nil,
        role: CalibrationChannelRole? = nil,
        position: CartesianPositionMeters? = nil,
        notes: String = ""
    ) {
        self.id = id
        self.name = name
        self.endpointBinding = endpointBinding
        self.role = role
        self.position = position
        self.notes = notes
        normalize()
    }

    mutating func normalize() {
        if id.rawValue.isEmpty { id = .init() }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = L("未命名喇叭", "Unnamed Speaker") }
        endpointBinding?.normalize()
        position?.normalize()
    }
}
