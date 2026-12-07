import AppKit
import RemoteSyncCore
import ServiceManagement

extension Notification.Name {
    /// 拖到 Dock 图标上的文件
    static let filesDroppedOnDock = Notification.Name("RemoteSync.filesDroppedOnDock")
}

@MainActor @Observable
final class AppModel {
    enum ServerState: Equatable {
        case stopped
        case running(port: Int)
        case failed(message: String)

        var label: String {
            switch self {
            case .stopped: "未在接收"
            case .running(let port): "接收中 · 端口 \(port)"
            case .failed: "接收失败"
            }
        }

        var symbol: String {
            switch self {
            case .stopped: "pause.circle"
            case .running: "checkmark.circle"
            case .failed: "exclamationmark.triangle"
            }
        }
    }

    struct Attachment: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        let name: String
        let size: Int64
    }

    static let shared = AppModel(paths: .standard())

    let paths: AppPaths
    let config: ConfigStore
    let peers: PeerStore
    let messages: MessageStore
    let sender: Sender
    let service: ReceiveService
    let pairing: PairingCoordinator
    let notice = ArrivalNotice()

    private(set) var serverState: ServerState = .stopped
    var selectedPeerID: UUID?
    private(set) var tailscale: TailscaleStatus?
    private(set) var tailscaleError: String?
    var isAddingPeer = false
    var peerPendingRemoval: Peer?
    // 附件按会话分桶：为甲挑的附件不会跟着切到乙的会话里被发出去
    private(set) var attachments: [UUID: [Attachment]] = [:]
    private(set) var composerErrors: [UUID: String] = [:]
    /// 把主窗口叫到前面；由窗口内容在出现时填上
    var bringWindowFront: (() -> Void)?
    /// 主窗口开着时消息已经在用户眼前，不用再弹提示条
    var isMainWindowShown = false
    private weak var mainWindow: NSWindow?

    private var server: HTTPServer?
    private var started = false

    /// 给 AI 那边看的版本号，与「访达」里显示的同源
    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    init(paths: AppPaths) {
        self.paths = paths
        try? paths.prepare()
        config = ConfigStore(fileURL: paths.configFile, fallbackDeviceName: Self.computerName())
        peers = PeerStore(fileURL: paths.peersFile)
        messages = MessageStore(fileURL: paths.messagesFile)
        sender = Sender(peers: peers, messages: messages)
        service = ReceiveService(config: config, peers: peers, messages: messages, paths: paths)
        pairing = PairingCoordinator()
        selectedPeerID = peers.peers.first?.id
    }

    var selectedPeer: Peer? {
        selectedPeerID.flatMap { peers.peer(id: $0) }
    }

    func start() async {
        guard !started else { return }
        started = true
        service.pairApprover = pairing
        service.peerResolver = { address in
            (try? await TailscaleStatus.current())?.resolvedPeer(for: address)
        }
        service.onReceived = { [weak self] message in self?.announce(message) }
        pairing.onPending = { [weak self] in self?.showMainWindow() }
        notice.onShowInApp = { [weak self] peerID in self?.showMainWindow(at: peerID) }
        observeDockDrops()
        sender.requeueInterrupted()
        await restartServer()
        await startControlServer()
        await refreshTailscale()
    }

    // MARK: - 接收

    func restartServer() async {
        if let server {
            await server.stop()
        }
        let server = HTTPServer(
            receiver: service,
            options: .init(port: config.config.port, incomingDirectory: paths.incomingDirectory, bearer: config.bearer)
        )
        self.server = server
        do {
            let port = try await server.start()
            serverState = .running(port: port)
        } catch {
            serverState = .failed(message: (error as? ListenError)?.message ?? error.localizedDescription)
        }
    }

    // MARK: - 给 AI 用的入口

    private var controlEndpointFile: ControlEndpointFile {
        ControlEndpointFile(url: paths.controlFile)
    }

    /// 起不来不影响收发，只是 AI 那边会看到「RemoteSync 没有运行」
    private func startControlServer() async {
        controlEndpointFile.delete()
        let agent = AgentServer(backend: AgentRunner(peers: peers, sender: sender), version: Self.appVersion)
        let token = Tokens.generate()
        let server = ControlServer(handler: { line in await agent.handle(line: line) }, bearer: BearerToken(token))
        do {
            let port = try await server.start()
            try controlEndpointFile.write(
                ControlEndpoint(port: port, token: token, pid: ProcessInfo.processInfo.processIdentifier)
            )
        } catch {
            await server.stop()
            return
        }
        let endpointFile = controlEndpointFile
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            endpointFile.delete()
        }
    }

    // MARK: - 设备

    /// 配对二维码的内容（SPEC §3.6）：本机的 Tailscale IPv4 加接收端口
    var pairCode: PairCode? {
        guard let status = tailscale,
              let host = status.selfDevice.addresses.first(where: { NetPolicy.isIPAddress($0) && !$0.contains(":") })
        else { return nil }
        return PairCode(host: host, port: config.config.port, deviceName: config.config.deviceName)
    }

    func refreshTailscale() async {
        do {
            tailscale = try await TailscaleStatus.current()
            tailscaleError = nil
        } catch TailscaleStatus.Failure.executableNotFound {
            tailscale = nil
            tailscaleError = "找不到 tailscale 命令，列不出设备；可以在下面手动输入对方地址。"
        } catch {
            tailscale = nil
            tailscaleError = "读取 Tailscale 设备列表失败；可以在下面手动输入对方地址。"
        }
    }

    func pair(host rawHost: String, port: Int, platform: String? = nil, addresses: [String]? = nil) async -> (ok: Bool, error: String?) {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = AddressInput.problem(host: host, port: port) {
            return (false, problem)
        }
        do {
            let response = try await PeerClient.pair(host: host, port: port, announcing: config.config)
            guard (1 ... 65_535).contains(response.port), Tokens.looksValid(response.token) else {
                return (false, "对方返回的配对信息不完整")
            }
            let stored = try peers.upsert(Peer(
                name: response.deviceName,
                host: host,
                port: response.port,
                token: response.token,
                platform: platform,
                addresses: addresses
            ))
            selectedPeerID = stored.id
            return (true, nil)
        } catch {
            return (false, FailureText.describe(error))
        }
    }

    func removePeer(_ peer: Peer) {
        for message in messages.messages(for: peer.id) where message.direction == .received {
            if let url = message.fileURL {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
        }
        try? messages.removeAll(peerID: peer.id)
        try? peers.remove(id: peer.id)
        attachments[peer.id] = nil
        composerErrors[peer.id] = nil
        if selectedPeerID == peer.id {
            selectedPeerID = peers.peers.first?.id
        }
    }

    // MARK: - 发送

    func attachments(for peerID: UUID) -> [Attachment] {
        attachments[peerID] ?? []
    }

    func composerError(for peerID: UUID) -> String? {
        composerErrors[peerID]
    }

    func attach(urls: [URL], to peerID: UUID) {
        composerErrors[peerID] = nil
        for url in urls where url.isFileURL {
            do {
                let meta = try FileMeta(for: url)
                attachments[peerID, default: []].append(Attachment(url: url, name: meta.fileName, size: meta.fileSize))
            } catch SenderError.folderUnsupported(let name) {
                composerErrors[peerID] = "暂不支持发送文件夹「\(name)」，可以先压缩成一个文件再发。"
                return
            } catch {
                composerErrors[peerID] = "无法读取「\(url.lastPathComponent)」：\(error.localizedDescription)"
            }
        }
    }

    func removeAttachment(_ id: UUID, from peerID: UUID) {
        attachments[peerID]?.removeAll { $0.id == id }
    }

    /// 发出输入框里的文字和待发送附件，先文字后文件。返回 true 表示文字已入队，输入框可以清空。
    func sendDraft(_ draft: String, to peerID: UUID) -> Bool {
        composerErrors[peerID] = nil
        var textQueued = true
        do {
            textQueued = try sender.sendText(draft, to: peerID) != nil
        } catch SenderError.unknownPeer {
            composerErrors[peerID] = "这台设备已被移除，消息没有发出。"
            textQueued = false
        } catch {
            composerErrors[peerID] = "消息没能保存下来：\(error.localizedDescription)"
            textQueued = false
        }
        let pending = attachments[peerID] ?? []
        attachments[peerID] = []
        for attachment in pending {
            do {
                try sender.sendFile(at: attachment.url, to: peerID)
            } catch SenderError.unknownPeer {
                composerErrors[peerID] = "这台设备已被移除，消息没有发出。"
            } catch SenderError.folderUnsupported(let name) {
                composerErrors[peerID] = "暂不支持发送文件夹「\(name)」。"
            } catch {
                composerErrors[peerID] = "无法发送「\(attachment.name)」，文件可能已被移动或删除。"
            }
        }
        return textQueued
    }

    // MARK: - 设置

    func applyConfig(deviceName: String, port: Int) async -> String? {
        let portChanged = port != config.config.port
        do {
            try config.update { config in
                config.deviceName = deviceName
                config.port = port
            }
        } catch {
            return "设备名不能为空，端口需在 1 到 65535 之间。"
        }
        if portChanged {
            await restartServer()
        }
        return nil
    }

    func regenerateToken() {
        try? config.regenerateToken()
    }

    var launchAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return "无法修改登录项：\(error.localizedDescription)。应用需要放在「应用程序」文件夹里。"
        }
    }

    func revealReceivedFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.receivedDirectory])
    }

    /// 主窗口背后的 WindowAnchor 把自己所在的窗口交过来，用来判断它是不是最小化了
    func attachMainWindow(_ window: NSWindow) {
        mainWindow = window
    }

    // MARK: - 私有

    /// 主窗口正开着这条消息所在的会话、并且没最小化时，用户已经看得见，不再打扰；其余情况都弹提示条
    private func announce(_ message: Message) {
        let isWatching = NSApp.isActive && isMainWindowShown && mainWindow?.isMiniaturized != true
        if isWatching && selectedPeerID == message.peerID { return }
        if !isWatching {
            NSApp.requestUserAttention(.informationalRequest)
            NSSound(named: "Pop")?.play()
        }
        notice.show(ArrivalNotice.Item(message: message, sender: peers.peer(id: message.peerID)?.name ?? "未知设备"))
    }

    private func showMainWindow(at peerID: UUID? = nil) {
        if let peerID {
            selectedPeerID = peerID
        }
        bringWindowFront?()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func observeDockDrops() {
        NotificationCenter.default.addObserver(forName: .filesDroppedOnDock, object: nil, queue: .main) { [weak self] note in
            let urls = note.object as? [URL] ?? []
            Task { @MainActor in self?.handleDockDrop(urls) }
        }
    }

    private func handleDockDrop(_ urls: [URL]) {
        bringWindowFront?()
        if selectedPeerID == nil {
            selectedPeerID = peers.peers.first?.id
        }
        if let peerID = selectedPeerID {
            attach(urls: urls, to: peerID)
        }
    }

    private static func computerName() -> String {
        Host.current().localizedName ?? "Mac"
    }
}
