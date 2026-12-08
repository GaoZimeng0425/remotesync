import SwiftUI
import RemoteSyncCore

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 320)
        } detail: {
            if let peer = model.selectedPeer {
                ChatView(peer: peer)
            } else {
                NoPeerView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.isAddingPeer = true
                } label: {
                    Label("添加设备", systemImage: "plus")
                }
                .help("添加设备…（⌘N）")
            }
        }
        .sheet(isPresented: $model.isAddingPeer) {
            AddPeerSheet(defaultPort: model.config.config.port)
        }
        .alert(
            "配对请求",
            isPresented: Binding(
                get: { model.pairing.pending != nil },
                set: { if !$0 { model.pairing.resolve(false) } }
            )
        ) {
            Button("拒绝", role: .cancel) { model.pairing.resolve(false) }
            Button("同意") { model.pairing.resolve(true) }
        } message: {
            if let pending = model.pairing.pending {
                Text("「\(pending.request.deviceName)」想和这台 Mac 互发消息。\n同意后双方可以互发文字和文件。")
            }
        }
        .confirmationDialog(
            "移除设备",
            isPresented: Binding(
                get: { model.peerPendingRemoval != nil },
                set: { if !$0 { model.peerPendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("移除「\(model.peerPendingRemoval?.name ?? "")」及聊天记录", role: .destructive) {
                if let peer = model.peerPendingRemoval {
                    model.removalNotice = model.removePeer(peer)
                }
                model.peerPendingRemoval = nil
            }
            Button("取消", role: .cancel) {
                model.peerPendingRemoval = nil
            }
        } message: {
            Text("会话记录和收到的文件都会删掉，对方那边的记录不受影响。对方仍持有这台 Mac 的访问令牌，要彻底拒绝它，请在设置里重新生成令牌。")
        }
        .alert(
            "移除设备",
            isPresented: Binding(
                get: { model.removalNotice != nil },
                set: { if !$0 { model.removalNotice = nil } }
            )
        ) {
            Button("好") { model.removalNotice = nil }
        } message: {
            Text(model.removalNotice ?? "")
        }
        .background {
            // 零尺寸，不挡任何点击
            MainWindowAnchor { model.attachMainWindow($0) }
                .frame(width: 0, height: 0)
        }
        .onAppear {
            model.bringWindowFront = { openWindow(id: "main") }
            model.isMainWindowShown = true
        }
        .onDisappear {
            model.isMainWindowShown = false
        }
    }
}

/// SwiftUI 没有直接拿到 NSWindow 的办法，靠一个空视图把自己所在的窗口报上去
private struct MainWindowAnchor: NSViewRepresentable {
    let report: (NSWindow) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.report = report
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {}

    final class AnchorView: NSView {
        var report: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                report?(window)
            }
        }
    }
}

struct NoPeerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("还没有已配对的设备")
                .font(.title3)
                .bold()
            Text("添加一台 Tailscale 网络里的设备，就可以互发文字和文件。")
                .foregroundStyle(.secondary)
            Button("添加设备…") {
                model.isAddingPeer = true
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedPeerID) {
            ForEach(model.peers.peers) { peer in
                SidebarRow(peer: peer, preview: model.messages.lastMessage(for: peer.id))
                    .tag(peer.id)
                    .contextMenu {
                        Button("移除…", role: .destructive) {
                            model.peerPendingRemoval = peer
                        }
                    }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ServerStatusView()
                .padding(.horizontal, Theme.sidebarStatusInset)
                .padding(.bottom, Theme.sidebarStatusInset)
        }
    }
}

struct SidebarRow: View {
    let peer: Peer
    let preview: Message?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: Theme.peerSymbol(peer.platform))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.name)
                    .lineLimit(1)
                Text(preview.map(Self.previewText) ?? peer.addressText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(height: Theme.sidebarRowHeight)
        .help("\(peer.addressText)")
    }

    private static func previewText(_ message: Message) -> String {
        let prefix = message.direction == .sent ? "我：" : ""
        switch (message.kind, message.state) {
        case (.text, .failed):
            return prefix + "发送失败"
        case (.text, _):
            return prefix + (message.text ?? "").replacingOccurrences(of: "\n", with: " ")
        case (.file, .failed):
            return prefix + "发送失败 · " + (message.fileName ?? "")
        case (.file, _):
            return prefix + "文件 · " + (message.fileName ?? "")
        }
    }
}

struct ServerStatusView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: model.serverState.symbol)
                .foregroundStyle(.secondary)
            Text(model.serverState.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if case .failed = model.serverState {
                Spacer()
                Button("设置") {
                    openSettings()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlass(in: Capsule())
        .help(failureMessage)
    }

    private var failureMessage: String {
        if case .failed(let message) = model.serverState {
            return message
        }
        return "这台 Mac 在 Tailscale 网络里的地址：\(selfAddress)"
    }

    private var selfAddress: String {
        model.tailscale?.selfDevice.dnsName ?? model.tailscale?.selfDevice.addresses.first ?? "未知"
    }

    @Environment(\.openSettings) private var openSettings
}
