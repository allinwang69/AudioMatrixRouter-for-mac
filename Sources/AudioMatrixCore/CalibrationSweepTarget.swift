import Foundation

public struct LevelCalibrationTarget: Codable, Hashable, Sendable {
    public var channelID: String
    public var displayName: String
    public var outputIndex: Int
    public var role: CalibrationChannelRole

    public init(channelID: String, displayName: String, outputIndex: Int, role: CalibrationChannelRole) {
        self.channelID = channelID
        self.displayName = displayName
        self.outputIndex = outputIndex
        self.role = role
    }
}
