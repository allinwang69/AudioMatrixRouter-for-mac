import AudioMatrixCore
import SwiftUI

struct MatrixRoutingProfilesView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var store: RouterStore
    @State private var editor: NameEditorRequest?
    @State private var confirmation: ProfileConfirmation?

    private struct NameEditorRequest: Identifiable {
        let id = UUID()
        var profileID: UUID?
        var name: String
    }
    private struct ProfileConfirmation: Identifiable {
        let id = UUID()
        var profile: MatrixRoutingProfile
        var deleting: Bool
    }
    private var selected: MatrixRoutingProfile? {
        store.matrixRoutingProfileLibrary.profiles.first { $0.id == store.selectedMatrixRoutingProfileID }
    }
    private var audioBusy: Bool { store.calibrationAudioActive || store.state == .starting }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    Label("Routing Profile", systemImage: "square.stack.3d.up")
                        .font(.interfaceHeadline)
                    Picker(L("已儲存路由", "Saved Routing", language: appLanguage), selection: $store.selectedMatrixRoutingProfileID) {
                        Text(L("選擇 Profile…", "Select Profile…", language: appLanguage)).tag(Optional<UUID>.none)
                        ForEach(store.matrixRoutingProfileLibrary.profiles) { profile in
                            Text(profile.name).tag(Optional(profile.id))
                        }
                    }
                    .labelsHidden()
                    .frame(minWidth: 180, maxWidth: 360)
                    .help(L("選取不會改變聲音。按「套用」才會完整取代 Matrix 連線、交叉點增益／反相與 Safe Sum；不會疊加。", "Selecting a profile does not change audio. Click Apply to completely replace Matrix connections, crosspoint gain/polarity, and Safe Sum; settings are replaced, not merged.", language: appLanguage))
                    Button(L("套用", "Apply", language: appLanguage), systemImage: "arrow.down.to.line") {
                        if let selected { store.applyMatrixRoutingProfile(id: selected.id) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected == nil || audioBusy || store.matrixRoutingProfileLoadFailed)
                    .help(L("即時切換路由，可能改變音量；建議先降低 Master。先檢查裝置與目前 FIR／Bass／Dolby 條件；不符合時保留原路由。", "Switches routing live and may change volume; lower Master first. Checks devices and current FIR/Bass/Dolby constraints first, keeping the current routing if rejected.", language: appLanguage))
                    Spacer(minLength: 0)
                    Button(L("另存新 Profile", "Save as New Profile", language: appLanguage), systemImage: "plus") {
                        editor = .init(name: "")
                    }
                    .disabled(audioBusy || store.matrixRoutingProfileLoadFailed)
                    .help(L("命名並保存在 App 內，重新開啟仍可選用；不需選擇檔案。不儲存 Master、FIR、校準、Bass 設定或裝置選擇。", "Names and saves the profile inside the app so it persists across restarts without picking a file. Does not save Master, FIR, Calibration, Bass settings, or device selection.", language: appLanguage))
                    Menu {
                        Button(L("以目前路由覆寫…", "Overwrite with Current Routing…", language: appLanguage)) {
                            if let selected { confirmation = .init(profile: selected, deleting: false) }
                        }.disabled(selected == nil || audioBusy)
                        Button(L("重新命名…", "Rename…", language: appLanguage)) {
                            if let selected { editor = .init(profileID: selected.id, name: selected.name) }
                        }.disabled(selected == nil)
                        Divider()
                        Button(L("刪除 Profile…", "Delete Profile…", language: appLanguage), role: .destructive) {
                            if let selected { confirmation = .init(profile: selected, deleting: true) }
                        }.disabled(selected == nil)
                    } label: { Label(L("管理", "Manage", language: appLanguage), systemImage: "ellipsis.circle") }
                    .disabled(store.matrixRoutingProfileLoadFailed)
                }
                HStack(spacing: 10) {
                    if let selected {
                        let safeSumState = selected.safeSumEnabled
                            ? L("開", "On", language: appLanguage)
                            : L("關", "Off", language: appLanguage)
                        Text(L(
                            "\(selected.topology.inputs.count) 輸入 × \(selected.topology.outputs.count) 輸出 · \(selected.connections.count) 連線 · Safe Sum \(safeSumState)",
                            "\(selected.topology.inputs.count) in × \(selected.topology.outputs.count) out · \(selected.connections.count) connections · Safe Sum \(safeSumState)",
                            language: appLanguage
                        ))
                        Text(store.matrixRoutingAppliedProfileID == selected.id
                            ? L("目前路由：此 Profile", "Active routing: this profile", language: appLanguage)
                            : L("已選取，尚未套用／目前路由另有修改", "Selected, not applied / current routing modified", language: appLanguage))
                            .foregroundStyle(store.matrixRoutingAppliedProfileID == selected.id ? Color.green : Color.secondary)
                    } else { Text(L("僅儲存路由；與完整設定備份分開。", "Stores routing only; separate from full configuration backups.", language: appLanguage)) }
                    Spacer(minLength: 0)
                    Button(L("還原套用前路由", "Revert to Pre-Apply Routing", language: appLanguage), systemImage: "arrow.uturn.backward") { store.undoMatrixRoutingProfile() }
                        .disabled(!store.matrixRoutingCanUndo || audioBusy)
                        .help(L("只還原最近一次套用前的 Matrix 與 Safe Sum；不回復 Master／校準／FIR。仍須通過目前裝置與播放保護檢查。", "Reverts only Matrix and Safe Sum to the state before the last Apply; does not restore Master, Calibration, or FIR. Still subject to current device and playback protection checks.", language: appLanguage))
                }
                .font(.interfaceCaption)
                .foregroundStyle(.secondary)
                Text(store.matrixRoutingProfileStatus)
                    .font(.interfaceCaption).textSelection(.enabled)
                if store.matrixRoutingProfileLoadFailed {
                    Button(L("重新讀取清單", "Reload List", language: appLanguage)) { store.reloadMatrixRoutingProfiles() }
                }
            }
            .padding(3)
        }
        .help(L("Profile 以裝置 UID／App bundle ID＋聲道識別路由，裝置重排不會送錯喇叭。缺少原聲道就拒絕套用；新增的聲道會設為靜音。顯示隱藏／縮放不在 Profile 內。Profile 亦包含在完整設定備份中。", "Profiles identify routes by device UID / App bundle ID + channel so device reordering will not misroute speakers. Missing original channels reject Apply; newly added channels stay muted. Channel visibility and zoom are not stored in profiles. Profiles are also included in full configuration backups.", language: appLanguage))
        .sheet(item: $editor) { request in
            MatrixRoutingNameEditor(store: store, initialName: request.name, renaming: request.profileID != nil) { name in
                if let id = request.profileID { return store.renameMatrixRoutingProfile(id: id, name: name) }
                return store.saveMatrixRoutingProfile(name: name)
            }
        }
        .alert(item: $confirmation) { request in
            Alert(title: Text(request.deleting
                    ? L("刪除「\(request.profile.name)」？", "Delete “\(request.profile.name)”?", language: appLanguage)
                    : L("覆寫「\(request.profile.name)」？", "Overwrite “\(request.profile.name)”?", language: appLanguage)),
                  message: Text(request.deleting
                    ? L("只刪除已儲存的 Profile，不會改變目前聲音；此刪除無法復原。", "Deletes only the saved profile without changing current audio. This cannot be undone.", language: appLanguage)
                    : L("將以目前 Matrix 取代此 Profile。FIR、Master 與其他校準設定不會存入。", "Replaces this profile with the current Matrix. FIR, Master, and other calibration settings are not saved.", language: appLanguage)),
                  primaryButton: .destructive(Text(request.deleting
                    ? L("刪除", "Delete", language: appLanguage)
                    : L("覆寫", "Overwrite", language: appLanguage))) {
                      if request.deleting { store.deleteMatrixRoutingProfile(id: request.profile.id) }
                      else { store.saveMatrixRoutingProfile(name: request.profile.name, replacing: request.profile.id) }
                  }, secondaryButton: .cancel(Text(L("取消", "Cancel", language: appLanguage))))
        }
    }
}

private struct MatrixRoutingNameEditor: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var store: RouterStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    let renaming: Bool
    let submit: (String) -> Bool

    init(store: RouterStore, initialName: String, renaming: Bool, submit: @escaping (String) -> Bool) {
        self.store = store
        _name = State(initialValue: initialName)
        self.renaming = renaming; self.submit = submit
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(renaming
                ? L("重新命名 Routing Profile", "Rename Routing Profile", language: appLanguage)
                : L("儲存目前 Matrix 路由", "Save Current Matrix Routing", language: appLanguage)).font(.interfaceHeadline)
            TextField(L("名稱，例如：立體聲／電影 5.1.4", "Name, e.g., Stereo / Movie 5.1.4", language: appLanguage), text: $name)
                .textFieldStyle(.roundedBorder).onSubmit(save)
            Text(L("名稱限 1–80 個字，不可重複。儲存與改名都不會改變目前聲音。", "Name must be 1–80 characters and unique. Saving or renaming does not change current audio.", language: appLanguage))
                .font(.interfaceCaption).foregroundStyle(.secondary)
            Text(store.matrixRoutingProfileStatus).font(.interfaceCaption).textSelection(.enabled)
            HStack {
                Spacer()
                Button(L("取消", "Cancel", language: appLanguage)) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(renaming ? L("改名", "Rename", language: appLanguage) : L("儲存", "Save", language: appLanguage), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(width: 460)
    }
    private func save() { if submit(name) { dismiss() } }
}
