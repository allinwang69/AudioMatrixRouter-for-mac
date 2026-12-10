import Foundation

/// A validation-only FIR that forces the complete correction render path while
/// remaining sample-for-sample unity after the bank's fixed partition latency.
/// It is not a room-correction result and has no measurement provenance.
public enum FIRValidationFixture {
    public static let solverVersion = "amr-validation-unity-fixture-v1"
    public static let syntheticMeasurementSessionID = MeasurementSessionID(
        rawValue: "validation-fixture-no-acoustic-measurement"
    )
    public static let defaultTapCount = 32_768
    public static let maximumLaneCount = 32

    public static func coefficients(tapCount: Int = defaultTapCount) -> [Float] {
        let count = min(FIRCoefficientAsset.maximumTapCount, max(1, tapCount))
        var result = Array(repeating: Float.zero, count: count)
        result[0] = 1
        return result
    }
}

public extension FIRFilterProvenance {
    var isValidationFixture: Bool {
        solverVersion == FIRValidationFixture.solverVersion
    }
}
