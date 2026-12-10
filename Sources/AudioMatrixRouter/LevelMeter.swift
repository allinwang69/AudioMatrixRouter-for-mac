import SwiftUI

struct LevelMeter: View {
    let value: Float
    var vertical = false

    private var normalized: CGFloat {
        guard value > 0.000_01 else { return 0 }
        let decibels = max(-60, 20 * log10(Double(value)))
        return CGFloat((decibels + 60) / 60)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: vertical ? .bottom : .leading) {
                Capsule().fill(.white.opacity(0.08))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.mint, .yellow, .red],
                            startPoint: vertical ? .bottom : .leading,
                            endPoint: vertical ? .top : .trailing
                        )
                    )
                    .frame(
                        width: vertical ? proxy.size.width : proxy.size.width * normalized,
                        height: vertical ? proxy.size.height * normalized : proxy.size.height
                    )
            }
        }
        .accessibilityLabel("Level")
        .accessibilityValue("\(Int(normalized * 100)) percent")
    }
}
