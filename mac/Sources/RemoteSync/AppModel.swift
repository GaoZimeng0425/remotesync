import AppKit
import RemoteSyncCore
import ServiceManagement
import Synchronization

extension Notification.Name {
    /// 拖到 Dock 图标上的文件
    static let filesDroppedOnDock = Notification.Name("RemoteSync.filesDroppedOnDock")
}

/// 弹给用户看的一句话：做成了什么、还剩什么没做干净
struct ActionNotice: Equatable {
    let title: String
    let text: String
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
    let screenshots: ScreenshotPicker
    let announcer: Announcer
    let notice = ArrivalNotice()

    private(set) var serverState: ServerState = .stopped
    var selectedPeerID: UUID? {
        // 打开的正是发失败的那条消息所在的会话，Dock 图标上的「!」就是看到了
        didSet { if sendBadge.openedConversation(selectedPeerID) { setDockBadge(nil) } }
    }
    private(set) var tailscale: TailscaleStatus?
    private(set) var tailscaleError: String?
    /// 飞连方式下每台对端上一轮通没通（SPEC §5.5），由打招呼每一轮刷新
    private(set) var linkPresence: [UUID: PeerPresence] = [:]
    /// 读本机的 Tailscale 状态。测试换成定死的，结果才不跟着真机变
    var readTailscale: () async throws -> TailscaleStatus = { try await TailscaleStatus.current() }
    /// 读本机的网卡地址和当前默认网卡。测试换成定死的
    var readLocalAddresses: () -> [InterfaceAddress] = LocalAddresses.systemAddresses
    var readDefaultInterface: () -> String? = LocalAddresses.defaultInterfaceName
    /// 侧栏状态点的刷新间隔
    var tailscalePollInterval = Duration.seconds(30)
    var isAddingPeer = false
    var peerPendingRemoval: Peer?
    /// 要清空哪个设备的会话
    var peerPendingClear: Peer?
    /// 要给哪台设备改名，提示框靠它弹出
    var peerPendingRename: Peer?
    /// 改名提示框输入框里的文字，预填当前显示的名字
    var renameDraft = ""
    /// 删除、清空、移除没做干净时，弹给用户看的一句话
    var actionNotice: ActionNotice?
    // 附件按会话分桶：为甲挑的附件不会跟着切到乙的会话里被发出去
    private(set) var attachments: [UUID: [Attachment]] = [:]
    // 草稿按会话分桶：给甲输入的字不会跟到乙的输入框里。只在内存，关掉应用就没了
    private(set) var drafts: [UUID: String] = [:]
    private(set) var composerErrors: [UUID: String] = [:]
    /// 把主窗口叫到前面；由窗口内容在出现时填上
    var bringWindowFront: (() -> Void)?
    /// 主窗口开着时消息已经在用户眼前，不用再弹提示条
    var isMainWindowShown = false
    /// 收到消息时的两个提醒出口。RenderProbe 换成记数的，用例里不响铃、不弹提示条
    var soundAndBounce: () -> Void
    var showNotice: (ArrivalNotice.Item) -> Void
    /// Dock 图标的角标写什么，nil 是擦掉。RenderProbe 换成记数的，用例里不碰 Dock
    var setDockBadge: (String?) -> Void
    /// 「✓」在 Dock 图标上留多久
    var dockBadgeLinger = Duration.seconds(5)
    private(set) var sendBadge = SendBadge()
    private var dockBadgeTask: Task<Void, Never>?
    private var activationToken: ObserverToken?
    /// 「回到前台」这类应用级的通知从这里收。测试各塞一个自己的，不往全进程共用的默认中心上发
    private let notifications: NotificationCenter
    private weak var mainWindow: NSWindow?

    private var server: HTTPServer?
    /// 链路的入口。初始化到一半时还不能把自己交给闭包，而 Sender 和取截图要在中途建，所以先把这个交给它们 */
    private let entry = LinkEntry()
    @ObservationIgnored private var pasteShortcut: ObserverToken?
    private var started = false

    /// 给 AI 那边看的版本号，与「访达」里显示的同源
    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    init(paths: AppPaths, notifications: NotificationCenter = .default) {
        self.paths = paths
        self.notifications = notifications
        try? paths.prepare()
        config = ConfigStore(fileURL: paths.configFile, fallbackDeviceName: Self.computerName())
        peers = PeerStore(fileURL: paths.peersFile)
        messages = MessageStore(fileURL: paths.messagesFile)
        // 准入和归因都在别的线程上读快照，不能把主线程隔离的 config 塞进 @Sendable 闭包。
        // bearer 是随 config 一起更新的令牌快照，ownToken 每次发请求时读它此刻的值
        let mode = config.mode
        let bearer = config.bearer
        // 闭包要抓的是这个盒子，不是还没初始化完的自己
        let linkEntry = entry
        sender = Sender(peers: peers, messages: messages, ownToken: { bearer.value }, link: { linkEntry.link() })
        service = ReceiveService(config: config, peers: peers, messages: messages, paths: paths)
        pairing = PairingCoordinator()
        // 取截图和打招呼共用同一份按对端缓存的客户端，不每轮每台新建 URLSession
        let clients = PeerClientCache(ownToken: { bearer.value })
        screenshots = ScreenshotPicker(
            list: { peer in try await clients.client(for: peer).screenshots() },
            thumbnail: { peer, id in try await clients.client(for: peer).screenshotThumbnail(id: id) },
            fetch: { peer, id in try await clients.client(for: peer).fetchScreenshot(id: id) },
            link: { linkEntry.link() }
        )
        announcer = Announcer(
            peers: peers,
            currentAddress: {
                switch mode.current {
                case .tailscale:
                    (try? await TailscaleStatus.current())?.selfDevice.addresses
                        .first { NetPolicy.isIPAddress($0) && !$0.contains(":") }
                case .feilian:
                    LocalAddresses.advertised(
                        LocalAddresses.systemAddresses(),
                        defaultInterface: LocalAddresses.defaultInterfaceName()
                    )
                }
            },
            probesEveryRound: { mode.current == .feilian },
            client: { clients.client(for: $0) }
        )
        diagnosisProbes = .live(ownToken: { bearer.value })
        selectedPeerID = peers.peers.first?.id
        soundAndBounce = {
            NSApp.requestUserAttention(.informationalRequest)
            NSSound(named: "Pop")?.play()
        }
        showNotice = { [notice] item in notice.show(item) }
        setDockBadge = { NSApplication.shared.dockTile.badgeLabel = $0 }
        sender.onSettled = { [weak self] message, state in self?.sendSettled(message, state: state) }
        announcer.onRound = { [weak self] in self?.linkPresence = $0 }
        let activation = notifications.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.sendBadge.appActivated() == true {
                    self?.setDockBadge(nil)
                }
            }
        }
        activationToken = ObserverToken { notifications.removeObserver(activation) }
        // 到这里成员都齐了，才能把自己交给闭包。链路可能在别的线程上被问，所以经下面两个主线程上的方法去读
        entry.fill { [mode = config.mode, weak self] in
            mode.current.link(
                tailscale: { [weak self] in try await self?.readTailscaleForNetworkLink() },
                addresses: { [weak self] in await self?.localAddressesForNetworkLink() ?? [] }
            )
        }
    }

    /// 此刻的链路（SPEC §5.1）：发不出去、诊断时问它本机和对方在这种网上是什么情况 */
    var link: any NetworkLink { entry.link() }

    func readTailscaleForNetworkLink() async throws -> TailscaleStatus { try await readTailscale() }

    func localAddressesForNetworkLink() -> [InterfaceAddress] { readLocalAddresses() }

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
        observePasteShortcut()
        sender.requeueInterrupted()
        await restartServer()
        await startControlServer()
        await refreshTailscale()
        startTailscalePolling()
        announcer.start()
    }

    // MARK: - 接收

    func restartServer() async {
        if let server {
            await server.stop()
        }
        let mode = config.mode
        let server = HTTPServer(
            routes: service.routes,
            options: .init(port: config.config.port, incomingDirectory: paths.incomingDirectory, bearer: config.bearer, admission: { mode.current.network })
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

    /// 配对二维码的内容（SPEC §3.6）：Tailscale 方式是本机的 Tailscale IPv4，飞连方式是飞连分给这台 Mac 的地址
    var pairCode: PairCode? {
        let host: String?
        switch config.config.connectionMode {
        case .tailscale:
            host = tailscale?.selfDevice.addresses.first(where: { NetPolicy.isIPAddress($0) && !$0.contains(":") })
        case .feilian:
            host = LocalAddresses.advertised(readLocalAddresses(), defaultInterface: readDefaultInterface())
        }
        guard let host else { return nil }
        return PairCode(host: host, port: config.config.port, deviceName: config.config.deviceName)
    }

    func refreshTailscale() async {
        // 飞连方式下不跑 tailscale status（SPEC §5.5）：列表、二维码和状态点都不靠它
        guard config.config.connectionMode == .tailscale else { return }
        do {
            tailscale = try await readTailscale()
            tailscaleError = nil
        } catch TailscaleStatus.Failure.executableNotFound {
            tailscale = nil
            tailscaleError = "找不到 tailscale 命令，列不出设备；可以在下面手动输入对方地址。"
        } catch {
            tailscale = nil
            tailscaleError = "读取 Tailscale 设备列表失败；可以在下面手动输入对方地址。"
        }
    }

    /// 侧栏每一行状态点的判断。Tailscale 方式问本机的 Tailscale，读不出来时全部不显示；
    /// 飞连方式看打招呼的上一轮（SPEC §5.5）
    func presence(for peer: Peer) -> PeerPresence {
        switch config.config.connectionMode {
        case .tailscale:
            guard let tailscale else { return .unknown }
            return tailscale.presence(forHost: peer.host, addresses: peer.addresses)
        case .feilian:
            return linkPresence[peer.id] ?? .unknown
        }
    }

    /// 飞连方式下现在就探一轮（SPEC §5.5）。Tailscale 方式下什么都不做
    func refreshLinks() async {
        guard config.config.connectionMode == .feilian else { return }
        await announcer.announceOnce()
    }

    private var tailscalePollingTask: Task<Void, Never>?
    private var tailscaleActiveObserver: (any NSObjectProtocol)?

    /// 每 30 秒和回到前台时各读一次 Tailscale。已经在跑时再调不重复起
    func startTailscalePolling() {
        guard tailscalePollingTask == nil else { return }
        tailscalePollingTask = Task { [weak self] in
            while !Task.isCancelled, let self {
                do { try await Task.sleep(for: self.tailscalePollInterval) } catch { break }
                await self.refreshTailscale()
            }
        }
        tailscaleActiveObserver = notifications.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshTailscale()
                await self?.refreshLinks()
            }
        }
    }

    func stopTailscalePolling() {
        tailscalePollingTask?.cancel()
        tailscalePollingTask = nil
        if let tailscaleActiveObserver {
            notifications.removeObserver(tailscaleActiveObserver)
            self.tailscaleActiveObserver = nil
        }
    }

    func pair(host rawHost: String, port: Int, platform: String? = nil, addresses: [String]? = nil) async -> (ok: Bool, error: String?) {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = AddressInput.problem(host: host, port: port) {
            return (false, problem)
        }
        do {
            let stored = try await PeerClient.initiate(
                host: host, port: port, announcing: config.config, platform: platform, addresses: addresses, peers: peers
            )
            selectedPeerID = stored.id
            return (true, nil)
        } catch {
            return (false, await FailureText.describe(error, host: host, link: link))
        }
    }

    /// 返回 nil 表示移除干净，否则是一句给用户看的话
    func removePeer(_ peer: Peer) -> String? {
        let left: [URL]
        do {
            left = try PeerRemoval.remove(peer, peers: peers, messages: messages)
        } catch {
            return "没能移除「\(peer.displayName)」：\(error.localizedDescription)。这台设备还留在列表里，可以稍后再试一次。"
        }
        attachments[peer.id] = nil
        drafts[peer.id] = nil
        composerErrors[peer.id] = nil
        if selectedPeerID == peer.id {
            selectedPeerID = peers.peers.first?.id
        }
        guard !left.isEmpty else { return nil }
        return "已移除「\(peer.displayName)」，但有 \(left.count) 个收到的文件没删掉。\(Self.freeSpaceHint)"
    }

    /// 给设备起别名，空输入是清掉别名。返回 nil 表示存好了，否则是一句给用户看的话
    func renamePeer(_ peer: Peer, to input: String) -> String? {
        do {
            try peers.rename(id: peer.id, alias: PeerAlias.normalize(input))
            return nil
        } catch {
            return "名字没能保存下来：\(error.localizedDescription)。可以稍后再试一次。"
        }
    }

    // MARK: - 删除消息

    private static let freeSpaceHint = "要腾出空间，可以在设置里点「收到的文件」旁边的「在访达中显示」，手动删除。"

    /// 删一条消息，连收到的文件一起。返回 nil 表示删干净，否则是一句给用户看的话
    func deleteMessage(_ message: Message) -> String? {
        guard !message.isOnTheWay else { return nil }
        do {
            let left = try MessageRemoval.remove([message], from: messages)
            guard !left.isEmpty else { return nil }
            return "消息已删除，但它的文件没删掉。\(Self.freeSpaceHint)"
        } catch {
            return "没能删除这条消息：\(error.localizedDescription)。它还留在会话里，可以稍后再试一次。"
        }
    }

    /// 清空一个会话，在路上的消息留着。返回值同 deleteMessage
    func clearConversation(peerID: UUID) -> String? {
        let doomed = messages.messages(for: peerID).filter { !$0.isOnTheWay }
        do {
            let left = try MessageRemoval.remove(doomed, from: messages)
            guard !left.isEmpty else { return nil }
            return "已清空会话，但有 \(left.count) 个文件没删掉。\(Self.freeSpaceHint)"
        } catch {
            return "没能清空会话：\(error.localizedDescription)。消息还留在会话里，可以稍后再试一次。"
        }
    }

    /// 取消一个还在路上的文件。返回 nil 表示取消完成，否则是一句给用户看的话
    func cancelSend(_ message: Message) -> String? {
        do {
            try sender.cancelSend(message)
            return nil
        } catch {
            return "没能取消发送：\(error.localizedDescription)。它还在发送，可以稍后再试一次。"
        }
    }

    // MARK: - 看大图

    /// 正在用快速预览看的图片（SPEC §5.5「图片气泡点开先看大图」）。预览关掉时 SwiftUI 把它置回 nil
    var previewURL: URL?

    func preview(_ message: Message) {
        guard message.isImage, let url = message.fileURL, FileManager.default.fileExists(atPath: url.path) else { return }
        previewURL = url
    }

    // MARK: - 诊断连接

    /// 要诊断哪台设备，诊断页靠它弹出来
    var peerPendingDiagnosis: Peer?
    private(set) var diagnosis: ConnectionDiagnosis?
    private(set) var isDiagnosing = false
    /// 诊断要问外面的两处。测试换成定死的
    var diagnosisProbes: Diagnoser.Probes

    /// 查一台设备能不能连上（SPEC §5.5「设备连接诊断」）。只查不改
    func diagnose(_ peer: Peer) async {
        isDiagnosing = true
        diagnosis = nil
        let result = await Diagnoser.run(
            peer: peer, probes: diagnosisProbes, link: link
        )
        // 查到一半页关了，这一份不留；isDiagnosing 等下次打开时重新置
        guard peerPendingDiagnosis?.id == peer.id else { return }
        diagnosis = result
        isDiagnosing = false
    }

    // MARK: - 发送

    func attachments(for peerID: UUID) -> [Attachment] {
        attachments[peerID] ?? []
    }

    func draft(for peerID: UUID) -> String {
        drafts[peerID] ?? ""
    }

    func setDraft(_ text: String, for peerID: UUID) {
        drafts[peerID] = text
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

    /// 这次 ⌘V 要进待发送的文件，空数组表示照旧交给输入框。只认主窗口输入框里的按键；位图落进数据目录，原文件原样引用
    func pastedFiles(for event: NSEvent, to peerID: UUID, from board: NSPasteboard = .general) -> [URL] {
        guard PasteShortcut.isPlainPaste(event), let window = event.window, window === mainWindow,
              window.firstResponder is NSTextView
        else { return [] }
        let attachable = PastedFiles.contents(of: board.pasteboardItems ?? [])
        guard PasteShortcut.attaches(hasText: !(board.string(forType: .string) ?? "").isEmpty, attachable: attachable) else {
            return []
        }
        var files: [URL] = []
        for content in attachable {
            do {
                files.append(try PastedFiles.file(for: content, in: paths.pastedDirectory))
            } catch {
                composerErrors[peerID] = "剪贴板里的图片存不下来，可以换一张再试。"
                return []
            }
        }
        return files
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

    var enterToSend: Bool { config.config.enterToSend }

    func setEnterToSend(_ on: Bool) -> String? {
        updateSetting { $0.enterToSend = on }
    }

    var arrivalSoundAndBounce: Bool { config.config.arrivalSoundAndBounce }

    func setArrivalSoundAndBounce(_ on: Bool) -> String? {
        updateSetting { $0.arrivalSoundAndBounce = on }
    }

    var connectionMode: ConnectionMode { config.config.connectionMode }

    /// 换连接方式立刻生效：准入读的是快照，不用重启接收服务（SPEC §3.1）
    func setConnectionMode(_ mode: ConnectionMode) -> String? {
        let failure = updateSetting { $0.connectionMode = mode }
        // 切到飞连就先探一轮，状态点不用等到下一个 30 秒
        if failure == nil { Task { await refreshLinks() } }
        return failure
    }

    /// 设置里的开关落盘，存不下来时回一句给用户看的话
    private func updateSetting(_ edit: (inout LocalConfig) -> Void) -> String? {
        do {
            try config.update(edit)
            return nil
        } catch {
            return "开关没能保存下来：\(error.localizedDescription)。可以稍后再试一次。"
        }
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
        window.level = mainWindowFloating ? .floating : .normal
    }

    /// 主窗口浮在别的普通窗口之上（SPEC §4.3）。只在这一次运行里有效，不记进设置
    private(set) var mainWindowFloating = false

    func setMainWindowFloating(_ on: Bool) {
        mainWindowFloating = on
        mainWindow?.level = on ? .floating : .normal
    }

    // MARK: - 私有

    /// 应用在前台、主窗口开着没最小化
    private func appIsInFront(_ appActive: Bool = NSApp.isActive) -> Bool {
        appActive && isMainWindowShown && mainWindow?.isMiniaturized != true
    }

    /// 收到消息时怎么提醒由 ArrivalAlert 决定。internal 是给 RenderProbe 用的：它换掉两个出口再调
    func announce(_ message: Message) {
        switch ArrivalAlert.decide(
            watching: appIsInFront(),
            sameConversation: selectedPeerID == message.peerID,
            soundAndBounce: config.config.arrivalSoundAndBounce
        ) {
        case .nothing: return
        case .banner: break
        case .bannerWithSoundAndBounce: soundAndBounce()
        }
        showNotice(ArrivalNotice.Item(message: message, sender: peers.peer(id: message.peerID)?.displayName ?? "未知设备"))
    }

    /// 自己发的消息有了结果（SPEC §4.3）。用户正开着这个会话时结果已经在眼前，不用标。
    /// internal 是给 RenderProbe 用的：[appActive] 由它传，测试进程成不了前台应用
    func sendSettled(_ message: Message, state: DeliveryState, appActive: Bool = NSApp.isActive) {
        guard let mark = SendBadge.Mark(state) else { return }
        guard sendBadge.settle(mark, peerID: message.peerID, watching: appIsInFront(appActive) && selectedPeerID == message.peerID) else { return }
        dockBadgeTask?.cancel()
        setDockBadge(mark.label)
        guard mark == .delivered else { return }
        dockBadgeTask = Task {
            try? await Task.sleep(for: dockBadgeLinger)
            guard !Task.isCancelled, sendBadge.lingerEnded() else { return }
            setDockBadge(nil)
        }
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

    /// 按键到窗口之前先看一眼。⌘V 在剪贴板里只有图片或文件时接住，不然输入框会把路径当字插进去，图片直接丢掉；回车看 takesEnter。
    /// internal 是给 RenderProbe 用的：装上监听才能从 NSApp.sendEvent 走到这条路，不必把整个应用 start() 起来
    func observePasteShortcut() {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let taken = MainActor.assumeIsolated {
                guard let self else { return false }
                return self.takesPaste(event) || self.takesEnter(event)
            }
            return taken ? nil : event
        }
        if let monitor {
            pasteShortcut = ObserverToken { NSEvent.removeMonitor(monitor) }
        }
    }

    private func takesPaste(_ event: NSEvent) -> Bool {
        guard let peerID = selectedPeerID else { return false }
        let files = pastedFiles(for: event, to: peerID)
        guard !files.isEmpty else { return false }
        attach(urls: files, to: peerID)
        return true
    }

    /// 开关开着时输入框里的回车就是发送（SPEC §5.5「发送键」）。带 ⌘ ⌥ ⌃ 的不接：⌘↵ 是发送键的键盘快捷键，其余交给输入框。
    /// 接住的事件不再进输入框，空白草稿也接住，不然输入框会插一个没用的换行
    private func takesEnter(_ event: NSEvent) -> Bool {
        guard SendKey.isReturn(keyCode: Int64(event.keyCode)),
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let peerID = selectedPeerID,
              let window = event.window, window === mainWindow,
              let view = window.firstResponder as? NSTextView,
              SendKey.sends(
                enterToSend: config.config.enterToSend,
                command: false,
                shift: event.modifierFlags.contains(.shift),
                composing: view.hasMarkedText()
              )
        else { return false }
        let draft = draft(for: peerID)
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments(for: peerID).isEmpty else {
            return true
        }
        if sendDraft(draft, to: peerID) {
            setDraft("", for: peerID)
        }
        return true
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

/// 持有一条系统监听；没人再持有它时监听随之撤掉
private final class ObserverToken: @unchecked Sendable {
    private let remove: @MainActor () -> Void

    init(_ remove: @escaping @MainActor () -> Void) {
        self.remove = remove
    }

    deinit {
        MainActor.assumeIsolated { remove() }
    }
}

/// 按对端缓存的客户端，地址、端口或令牌变了才换新的，和 Sender.client(for:) 一个做法。
/// 取截图和打招呼（Announcer）共用这一份
private final class PeerClientCache: @unchecked Sendable {
    private let ownToken: @Sendable () -> String
    private let state = Mutex([UUID: PeerClient]())

    init(ownToken: @escaping @Sendable () -> String) {
        self.ownToken = ownToken
    }

    func client(for peer: Peer) -> PeerClient {
        state.withLock { clients in
            if let cached = clients[peer.id], cached.peer == peer {
                return cached
            }
            let client = PeerClient(peer: peer, ownToken: ownToken)
            clients[peer.id] = client
            return client
        }
    }
}

/// 先把入口交给 Sender 和取截图，AppModel 初始化完了再填上真的链路 */
private final class LinkEntry: Sendable {
    private let entry: Mutex<@Sendable () -> any NetworkLink> = Mutex({ TailscaleLink() })

    func fill(_ entry: @escaping @Sendable () -> any NetworkLink) { self.entry.withLock { $0 = entry } }
    func link() -> any NetworkLink { entry.withLock { $0 }() }
}
