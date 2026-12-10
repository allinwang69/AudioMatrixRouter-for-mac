import Foundation

public struct MatrixHitCoordinate: Equatable, Sendable {
    public var input: Int
    public var output: Int

    public init(input: Int, output: Int) {
        self.input = input
        self.output = output
    }
}

public enum MatrixHitTesting {
    public static func crosspoint(
        x: Double,
        y: Double,
        outputHeaderWidth: Double,
        inputHeaderHeight: Double,
        cellWidth: Double,
        cellHeight: Double,
        visibleInputs: [Int],
        visibleOutputs: [Int]
    ) -> MatrixHitCoordinate? {
        guard x.isFinite, y.isFinite,
              outputHeaderWidth.isFinite, inputHeaderHeight.isFinite,
              cellWidth.isFinite, cellHeight.isFinite,
              cellWidth > 0, cellHeight > 0,
              x >= outputHeaderWidth, y >= inputHeaderHeight else { return nil }
        let visibleInput = Int(floor((x - outputHeaderWidth) / cellWidth))
        let visibleOutput = Int(floor((y - inputHeaderHeight) / cellHeight))
        guard visibleInputs.indices.contains(visibleInput),
              visibleOutputs.indices.contains(visibleOutput) else { return nil }
        return .init(
            input: visibleInputs[visibleInput],
            output: visibleOutputs[visibleOutput]
        )
    }
}
