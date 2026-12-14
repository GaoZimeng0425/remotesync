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
        .pairingConfirmationAlert(model, insideAddPeerSheet: false)
        .confirmationDialog(
            "移除设备",
            isPresented: Binding(
                get: { model.peerPendingRemoval != nil },
                set: { if !$0 { model.peerPendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("移除「\(model.peerPendingRemoval?.displayName ?? "")」及聊天记录", role: .destructive) {
                if let peer = model.peerPendingRemoval {
                    if let text = model.removePeer(peer) {
                        model.actionNotice = ActionNotice(title: "移除设备", text: text)
                    }
                }
                model.peerPendingRemoval = nil
            }
            Button("取消", role: .cancel) {
                model.peerPendingRemoval = nil
            }
        } message: {
            Text("会话记录和收到的文件都会删掉，对方那边的记录不受影响。对方仍持有这台 Mac 的访问令牌，要彻底拒绝它，请在设置里重新生成令牌。")
        }
        .confirmationDialog(
            "清空与「\(model.peerPendingClear?.displayName ?? "")」的会话？",
            isPresented: Binding(
                get: { model.peerPendingClear != nil },
                set: { if !$0 { model.peerPendingClear = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) {
                if let peer = model.peerPendingClear {
                    if let text = model.clearConversation(peerID: peer.id) {
                        model.actionNotice = ActionNotice(title: "清空会话", text: text)
                    }
                }
                model.peerPendingClear = nil
            }
            Button("取消", role: .cancel) {
                model.peerPendingClear = nil
            }
        } message: {
            Text("本机上这个会话的消息和收到的文件会删除，正在发送的消息会留下。对方那边的记录不受影响。")
        }
        .alert(
            model.actionNotice?.title ?? "",
            isPresented: Binding(
                get: { model.actionNotice != nil },
                set: { if !$0 { model.actionNotice = nil } }
            )
        ) {
            Button("好") { model.actionNotice = nil }
        } message: {
            Text(model.actionNotice?.text ?? "")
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

/// 配对确认框的正文（SPEC §5.5「配对的确认框」）。来源地址一定要写出来，第二句看请求里的令牌
/// 有没有对上已有记录：只凭对方自报的名字，分不清是原来那台换了地址，还是别的设备冒充它。
/// 地址过一遍规范形式：双栈监听下 IPv4 的来源带着 `::ffff:` 前缀，不原样给用户看
enum PairingConfirmation {
    /// 「添加设备」开着时只显示它里面的那一份，关着时只显示主窗口上的那一份
    static func shows(hasPending: Bool, addingPeer: Bool, insideAddPeerSheet: Bool) -> Bool {
        guard hasPending else { return false }
        return insideAddPeerSheet ? addingPeer : !addingPeer
    }

    static func message(for pending: PairingCoordinator.Pending) -> String {
        let address = NetPolicy.canonicalAddress(pending.remote.address)
        let first = "「\(pending.request.deviceName)」想和这台 Mac 互发消息，来自 \(address)。"
        if let known = pending.known {
            let second = "它之前和这台 Mac 配对过，地址从 \(known.host) 变成了 \(address)。同意后按新的地址更新它，会话记录和别名都留着。"
            return "\(first)\n\(second)"
        }
        return "\(first)\n同意后双方可以互发文字和文件。"
    }
}

/// 确认框挂两份：一个窗口同时只能挂一个 sheet，「添加设备」开着时挂在主窗口上的那份出不来，
/// 而「添加设备」开着正是扫码配对的样子（2026-12-14 真机上手机一直等到 Mac 回「对方没有响应」）
extension View {
    func pairingConfirmationAlert(_ model: AppModel, insideAddPeerSheet: Bool) -> some View {
        alert(
            "配对请求",
            isPresented: Binding(
                get: {
                    PairingConfirmation.shows(
                        hasPending: model.pairing.pending != nil,
                        addingPeer: model.isAddingPeer,
                        insideAddPeerSheet: insideAddPeerSheet
                    )
                },
                set: { if !$0 { model.pairing.resolve(false) } }
            )
        ) {
            Button("拒绝", role: .cancel) { model.pairing.resolve(false) }
            Button("同意") { model.pairing.resolve(true) }
        } message: {
            if let pending = model.pairing.pending {
                Text(PairingConfirmation.message(for: pending))
            }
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

    /// 空设备列表那句跟连接方式走（SPEC §5.5），钉在这里给测试断言
    static func emptySentence(_ mode: ConnectionMode) -> String {
        mode == .feilian
            ? "添加一台连着飞连、或者在同一个局域网里的设备，就可以互发文字和文件。"
            : "添加一台 Tailscale 网络里的设备，就可以互发文字和文件。"
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("还没有已配对的设备")
                .font(.title3)
                .bold()
            Text(Self.emptySentence(model.connectionMode))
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
                SidebarRow(
                    peer: peer, preview: model.messages.lastMessage(for: peer.id),
                    presence: model.presence(for: peer), mode: model.connectionMode
                )
                    .tag(peer.id)
                    .contextMenu {
                        Button("改名…") {
                            model.renameDraft = peer.displayName
                            model.peerPendingRename = peer
                        }
                        Button("诊断连接…") {
                            model.peerPendingDiagnosis = peer
                        }
                        if !model.messages.messages(for: peer.id).isEmpty {
                            Button("清空会话…", role: .destructive) {
                                model.peerPendingClear = peer
                            }
                        }
                        Button("移除…", role: .destructive) {
                            model.peerPendingRemoval = peer
                        }
                    }
            }
        }
        .listStyle(.sidebar)
        .sheet(item: $model.peerPendingDiagnosis) { peer in
            DiagnosisSheet(peer: peer)
        }
        .alert(
            "给「\(model.peerPendingRename?.displayName ?? "")」起个名字",
            isPresented: Binding(
                get: { model.peerPendingRename != nil },
                set: { if !$0 { model.peerPendingRename = nil } }
            )
        ) {
            TextField("名字", text: $model.renameDraft)
            Button("好") {
                if let peer = model.peerPendingRename {
                    if let text = model.renamePeer(peer, to: model.renameDraft) {
                        model.actionNotice = ActionNotice(title: "改名", text: text)
                    }
                }
                model.peerPendingRename = nil
            }
            Button("取消", role: .cancel) {
                model.peerPendingRename = nil
            }
        }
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
    let presence: PeerPresence
    let mode: ConnectionMode

    /// Theme 里没有这么小的尺寸，状态点的边长写在这里
    private static let statusDotSize: CGFloat = 6

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: Theme.peerSymbol(peer.platform))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.displayName)
                    .lineLimit(1)
                Text(preview.map(Self.previewText) ?? peer.addressText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if let channel = peer.channel {
                Image(systemName: Theme.channelSymbol(channel))
                    .font(.system(size: Theme.channelSymbolSize, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help(channel.help(mode: mode))
            }
            if let online = presence.isOnline {
                Circle()
                    .fill(online ? Color.green : Color.secondary)
                    .frame(width: Self.statusDotSize, height: Self.statusDotSize)
                    .help(presence.description)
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
        return "这台 Mac 在 \(model.connectionMode == .feilian ? "飞连或局域网" : "Tailscale 网络")里的地址：\(selfAddress)"
    }

    private var selfAddress: String {
        if model.connectionMode == .feilian {
            return LocalAddresses.advertised(model.readLocalAddresses(), defaultInterface: model.readDefaultInterface()) ?? "未知"
        }
        return model.tailscale?.selfDevice.dnsName ?? model.tailscale?.selfDevice.addresses.first ?? "未知"
    }

    @Environment(\.openSettings) private var openSettings
}
