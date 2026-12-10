/// Product design/playback limit, intentionally below the asset format's hard
/// limit. A longer impulse response is not additional partition latency.
public enum FIRDesignTapLimits {
    public static let maximumTapCount = 131_072
    public static let selectableTapCounts = [2_048, 4_096, 8_192, 16_384, 32_768, 65_536, 131_072]
}
