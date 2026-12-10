import Foundation

public enum InterfaceSemanticTextStyle: CaseIterable, Sendable {
    case caption2
    case caption
    case callout
    case headline
    case title3
    case title2

    public var basePointSize: Double {
        switch self {
        case .caption2: return 10
        case .caption: return 11
        case .callout, .headline: return 13
        case .title3: return 17
        case .title2: return 20
        }
    }
}

/// Discrete semantic text/layout steps. Unlike a View transform, these values
/// participate in layout before hit-testing and therefore cannot desynchronise
/// Matrix coordinates from their rendered cells.
public enum InterfaceTextSizePolicy {
    public static let minimumLevel = -2
    public static let maximumLevel = 4
    public static let defaultLevel = 0

    public static func normalized(_ level: Int) -> Int {
        min(maximumLevel, max(minimumLevel, level))
    }

    public static func increased(_ level: Int) -> Int {
        normalized(level + 1)
    }

    public static func decreased(_ level: Int) -> Int {
        normalized(level - 1)
    }

    public static func layoutScale(for level: Int) -> Double {
        switch normalized(level) {
        case -2: return 0.85
        case -1: return 0.92
        case 1: return 1.10
        case 2: return 1.20
        case 3: return 1.35
        case 4: return 1.50
        default: return 1
        }
    }

    public static func percentage(for level: Int) -> Int {
        Int((layoutScale(for: level) * 100).rounded())
    }

    public static func pointSize(
        for style: InterfaceSemanticTextStyle,
        level: Int
    ) -> Double {
        style.basePointSize * layoutScale(for: level)
    }
}
