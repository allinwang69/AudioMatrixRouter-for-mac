import AppKit
import AudioMatrixCore
import SwiftUI

struct LANControlView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var store: RouterStore

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Label(
                "LAN",
                systemImage: store.lanControlEnabled
                    ? "network"
                    : "network.slash"
            )
        }
        .buttonStyle(.bordered)
        .tint(store.lanControlEnabled ? .green : .secondary)
        .popover(isPresented: popoverBinding) {
            panel
        }
    }

    @State private var isPresented = false

    private var popoverBinding: Binding<Bool> {
        Binding(
            get: { isPresented },
            set: { isPresented = $0 }
        )
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(L("內網控制", "LAN Control", language: appLanguage), systemImage: "network")
                    .font(.interfaceHeadline.weight(.semibold))
                Spacer()
                Toggle(
                    L("啟用", "Enable", language: appLanguage),
                    isOn: Binding(
                        get: { store.lanControlEnabled },
                        set: { store.setLANControlEnabled($0) }
                    )
                )
                .toggleStyle(.switch)
                .labelsHidden()
            }

            Text(store.lanControlStatus)
                .font(.interfaceCaption)
                .foregroundStyle(store.lanControlEnabled ? .green : .secondary)
                .fixedSize(horizontal: false, vertical: true)

            if store.lanControlEnabled {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("同一個區網內用瀏覽器開啟：", "Open in a browser on the same local network:", language: appLanguage))
                        .font(.interfaceCaption.weight(.medium))
                    if store.lanControlURLs.isEmpty {
                        Text(L("等待取得內網 IP…", "Waiting for local IP address…", language: appLanguage))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.lanControlURLs, id: \.self) { url in
                            HStack(spacing: 8) {
                                Text(url)
                                    .font(.interfaceCaption.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Button {
                                    copyToPasteboard(url)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                }
                                .buttonStyle(.borderless)
                                .help(L("複製網址", "Copy URL", language: appLanguage))
                            }
                        }
                    }
                }
                .padding(10)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            }

            Text(L("網頁控制只包含 Router Master、Router 啟停與 Matrix crosspoint。網址含一次性 token；關閉 LAN 後立即失效。", "Web control covers only Router Master, Router start/stop, and Matrix crosspoints. The URL includes a one-time token that expires immediately when LAN control is turned off.", language: appLanguage))
                .font(.interfaceCaption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 430)
    }

    private func copyToPasteboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
