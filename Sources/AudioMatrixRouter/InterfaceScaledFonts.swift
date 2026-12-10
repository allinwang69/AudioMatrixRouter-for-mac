import AudioMatrixCore
import SwiftUI

/// Semantic app fonts are rebuilt at their final point size. This keeps text
/// sharp and participates in SwiftUI layout, unlike scaling a rendered view.
extension Font {
    private static func interfacePointSize(
        _ style: InterfaceSemanticTextStyle
    ) -> CGFloat {
        let level = UserDefaults.standard.integer(forKey: "interfaceTextSizeLevel")
        return CGFloat(InterfaceTextSizePolicy.pointSize(for: style, level: level))
    }

    static var interfaceCaption2: Font {
        .system(size: interfacePointSize(.caption2))
    }

    static var interfaceCaption: Font {
        .system(size: interfacePointSize(.caption))
    }

    static var interfaceCallout: Font {
        .system(size: interfacePointSize(.callout))
    }

    static var interfaceHeadline: Font {
        .system(size: interfacePointSize(.headline), weight: .semibold)
    }

    static var interfaceTitle3: Font {
        .system(size: interfacePointSize(.title3))
    }

    static var interfaceTitle2: Font {
        .system(size: interfacePointSize(.title2))
    }
}
