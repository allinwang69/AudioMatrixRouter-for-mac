import Foundation

/// On-demand, non-consuming atomic peak reads. Never uses the foreground UI's
/// decaying cache or publishes UI changes. Unavailable graphs return silence.
public struct LANMeterSnapshot: Equatable, Sendable {
    public let inputs: [Double]
    public let outputs: [Double]

    public static func read(matrix: MatrixDSP, available: Bool,
                            inputCount: Int, outputCount: Int) -> Self {
        func finitePeak(_ value: Float) -> Double {
            value.isFinite ? Double(max(0, value)) : 0
        }
        return Self(
            inputs: (0..<max(0, inputCount)).map { available ? finitePeak(matrix.inputPeak(channel: $0)) : 0 },
            outputs: (0..<max(0, outputCount)).map { available ? finitePeak(matrix.outputPeak(channel: $0)) : 0 })
    }
}
