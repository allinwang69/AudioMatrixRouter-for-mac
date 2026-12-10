import SwiftUI

private struct AudioFlowScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var audioFlowScale: CGFloat {
        get { self[AudioFlowScaleKey.self] }
        set { self[AudioFlowScaleKey.self] = newValue }
    }
}

private struct AudioFlowFont: ViewModifier {
    @Environment(\.audioFlowScale) private var scale
    let size: CGFloat
    let weight: Font.Weight
    let monospaced: Bool
    func body(content: Content) -> some View {
        content.font(.system(size: size * scale, weight: weight, design: monospaced ? .monospaced : .default))
    }
}

extension View {
    func flowFont(_ size: CGFloat = 16, weight: Font.Weight = .regular, monospaced: Bool = false) -> some View {
        modifier(AudioFlowFont(size: size, weight: weight, monospaced: monospaced))
    }
}
