import AudioMatrixCore
import SwiftUI

struct RoutingProfileChoice: Identifiable {
    var id: UUID
    var name: String
}

struct RoutingProfileQuickControl: View {
    @Environment(\.appLanguage) private var appLanguage
    var profiles: [RoutingProfileChoice]
    @Binding var selectedID: UUID?
    var appliedID: UUID?
    var disabled: Bool
    var status: String
    var apply: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Routing Profile").font(.headline)
            Picker(L("已儲存路由", "Saved Routing", language: appLanguage), selection: $selectedID) {
                Text(L("選擇 Profile…", "Select Profile…", language: appLanguage)).tag(Optional<UUID>.none)
                ForEach(profiles) { Text($0.name).tag(Optional($0.id)) }
            }.labelsHidden().disabled(disabled || profiles.isEmpty)
            HStack {
                Text(L("目前：", "Current: ", language: appLanguage) + (profiles.first(where: { $0.id == appliedID })?.name ?? L("自訂／已修改", "Custom / Modified", language: appLanguage)))
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(L("套用", "Apply", language: appLanguage)) { if let id = selectedID { apply(id) } }
                    .disabled(disabled || !profiles.contains(where: { $0.id == selectedID }))
            }
            Text(profiles.isEmpty ? L("先在 App 的 Matrix 頁面儲存 Profile。", "Save a profile in the app's Matrix view first.", language: appLanguage) : status)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help(L("選取不改聲音，按套用才取代 Matrix 與 Safe Sum。沿用 App 的裝置、FIR、Bass 與 Dolby 檢查；被拒絕時保留原路由。Master、FIR 與校準設定不會由 Profile 覆寫。", "Selecting does not change audio; click Apply to replace Matrix and Safe Sum. Uses the app's device, FIR, Bass, and Dolby checks, keeping the current routing if rejected. Master, FIR, and Calibration settings are not overwritten by profiles.", language: appLanguage))
    }
}
