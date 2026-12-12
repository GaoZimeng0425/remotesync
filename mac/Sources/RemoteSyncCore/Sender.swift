import Foundation
import Synchronization
import UniformTypeIdentifiers

public enum SenderError: Error, Sendable, Hashable {
    /// v1 不打包文件夹
    case folderUnsupported(String)
    case fileUnreadable(String)
    case unknownPeer
}

@MainActor
public final class Sender {
    public let progress = TransferProgress()
    private let peers: PeerStore
    private let messages: MessageStore
    private var clients: [UUID: PeerClient] = [:]
    /// 还在路上的上传的把手，取消发送时按消息 ID 找到它停掉
    private var uploads: [UUID: UploadHandle] = [:]
    /// 发送失败时问一次本机的 Tailscale 状态，用它把「谁没连上」说准。单测里换成定死的；飞连方式下不问
    private let tailscale: @Sendable () async -> TailscaleStatus?
    /// 此刻的连接方式和本机的网卡地址，发不出去时用来归因（SPEC §5.1）。测试里换成定死的
    private let mode: @Sendable () -> ConnectionMode
    private let localAddresses: @Sendable () -> [InterfaceAddress]
    /// 这台设备此刻的令牌，进请求头 `X-RemoteSync-From`。每次建客户端时读，重新生成令牌后发出去的就是新的
    private let ownToken: @Sendable () -> String
    /// 一条消息有了结果（送达或失败）时叫一次。取消发送的消息已经不在库里，不算
    public var onSettled: ((Message, DeliveryState) -> Void)?

    /// [tailscale] 见同名属性。[mode] 和 [localAddresses] 默认真读系统，测试里传定死的
    public init(
        peers: PeerStore,
        messages: MessageStore,
        ownToken: @escaping @Sendable () -> String = { "" },
        tailscale: @escaping @Sendable () async -> TailscaleStatus? = { try? await TailscaleStatus.current() },
        mode: @escaping @Sendable () -> ConnectionMode = { .tailscale },
        localAddresses: @escaping @Sendable () -> [InterfaceAddress] = { LocalAddresses.systemAddresses() }
    ) {
        self.peers = peers
        self.messages = messages
        self.ownToken = ownToken
        self.tailscale = tailscale
        self.mode = mode
        self.localAddresses = localAddresses
    }

    /// 空白文字不入队，返回 nil
    @discardableResult
    public func sendText(_ raw: String, to peerID: UUID) throws -> UUID? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let peer = peers.peer(id: peerID) else { throw SenderError.unknownPeer }
        let message = Message(peerID: peerID, direction: .sent, kind: .text, text: text)
        try messages.append(message)
        Task { await deliver(message, peer: peer) }
        return message.id
    }

    @discardableResult
    public func sendFile(at url: URL, to peerID: UUID) throws -> UUID {
        guard let peer = peers.peer(id: peerID) else { throw SenderError.unknownPeer }
        let meta = try FileMeta(for: url)
        let message = Message(
            peerID: peerID,
            direction: .sent,
            kind: .file,
            fileName: meta.fileName,
            fileURL: url,
            mimeType: meta.mimeType,
            fileSize: meta.fileSize
        )
        try messages.append(message)
        Task { await deliver(message, peer: peer) }
        return message.id
    }

    /// 应用在传输中途退出后，这些消息会以排队或发送中的状态留在盘上。对方按消息 ID 去重，所以直接重投是安全的。
    public func requeueInterrupted() {
        for message in messages.messages where message.direction == .sent {
            switch message.state {
            case .queued, .sending:
                Task { await deliver(message) }
            case .delivered, .failed:
                break
            }
        }
    }

    /// 把失败的消息重新送一次。对方按消息 ID 去重，所以重发是安全的
    public func retry(id: UUID) {
        guard var message = messages.find(id: id),
              case .failed = message.state,
              let peer = peers.peer(id: message.peerID) else { return }
        message.state = .queued
        try? messages.update(message)
        Task { await deliver(message, peer: peer) }
    }

    /// 取消还在路上的一个文件（SPEC §4.3）。先删记录再停上传，迟到的失败落地时消息已经不在了
    public func cancelSend(_ message: Message) throws {
        // 调用方手里那份是菜单弹出来时的样子，以库里的为准
        guard let current = messages.find(id: message.id), current.kind == .file, current.isOnTheWay else { return }
        // 自己发的文件指原文件，MessageRemoval 不会删它，没删掉的文件清单用不上
        _ = try MessageRemoval.remove([current], from: messages)
        uploads[message.id]?.cancel()
    }

    private func deliver(_ message: Message, peer: Peer? = nil) async {
        guard let peer = peer ?? peers.peer(id: message.peerID) else {
            mark(message, .failed(message: "对端已被移除"))
            return
        }
        // 发送的任务是入队时就排好的，消息被取消后它照样会跑起来，先看记录还在不在
        guard messages.find(id: message.id) != nil else { return }
        mark(message, .sending)
        do {
            let client = client(for: peer)
            switch message.kind {
            case .text:
                _ = try await client.sendText(TextPayload(id: message.id, text: message.text ?? "", createdAt: message.createdAt))
            case .file:
                guard let fileURL = message.fileURL, !message.isFolder else {
                    throw SenderError.fileUnreadable(message.fileName ?? "")
                }
                let meta = FileMeta(
                    id: message.id,
                    fileName: message.fileName ?? fileURL.lastPathComponent,
                    mimeType: message.mimeType ?? "application/octet-stream",
                    fileSize: message.fileSize ?? 0,
                    createdAt: message.createdAt,
                    // 传的时候现读：排队到发送之间文件可能又被改过
                    modifiedAt: FileMeta.modificationTime(of: fileURL)
                )
                let handle = UploadHandle()
                uploads[message.id] = handle
                defer { uploads[message.id] = nil }
                _ = try await client.sendFile(meta, fileURL: fileURL, progress: throttle(for: message.id), handle: handle)
            }
            mark(message, .delivered)
        } catch {
            // 消息被取消后已经不在库里：迟到的失败不标，也不去问 Tailscale
            if messages.find(id: message.id) != nil {
                let reason = await reason(for: error, host: peer.host)
                mark(message, .failed(message: reason))
            }
        }
        progress.clear(message.id)
    }

    /// 连对方的路上断掉的失败，问一下 Tailscale 能说准是本机没连上还是对方不在线；飞连方式下不问，只看本机有没有私网地址
    private func reason(for error: any Error, host: String) async -> String {
        guard FailureText.isConnectionTrouble(error) else { return FailureText.describe(error) }
        let connectionMode = mode()
        let status = connectionMode == .tailscale ? await tailscale() : nil
        return FailureText.describe(
            error, host: host, status: status, mode: connectionMode,
            hasPrivateAddress: LocalAddresses.hasPrivate(localAddresses())
        )
    }

    /// 同一个对端复用会话，连接可以接着用；对端的地址、端口或令牌变了才换新的
    private func client(for peer: Peer) -> PeerClient {
        if let cached = clients[peer.id], cached.peer == peer {
            return cached
        }
        let client = PeerClient(peer: peer, ownToken: ownToken)
        clients[peer.id] = client
        return client
    }

    /// internal 是给单测用的。以库里的为准：取消发送有一条很窄的窗口，上传刚完、记录已被删，这时它还会被叫到，什么都不该发生
    func mark(_ message: Message, _ state: DeliveryState) {
        guard var updated = messages.find(id: message.id) else { return }
        updated.state = state
        try? messages.update(updated)
        if SendBadge.Mark(state) != nil {
            onSettled?(updated, state)
        }
    }

    /// 进度回调一秒来几十次，百分比变了、传完了或者满了一秒才值得切回主线程更新界面
    private func throttle(for id: UUID) -> @Sendable (Int64, Int64) -> Void {
        // 用单调时钟，用户改系统时间不会把速度算错
        let tracker = Mutex(TransferTracker(startedAt: ProcessInfo.processInfo.systemUptime))
        return { [progress] sent, total in
            let entry = tracker.withLock {
                $0.feed(sent: sent, total: total, at: ProcessInfo.processInfo.systemUptime)
            }
            if let entry {
                Task { @MainActor in progress.update(entry, for: id) }
            }
        }
    }
}

public extension FileMeta {
    init(for url: URL) throws {
        let resourceValues = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentTypeKey])
        if resourceValues.isDirectory == true {
            throw SenderError.folderUnsupported(url.lastPathComponent)
        }
        let type = resourceValues.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        self.init(
            fileName: url.lastPathComponent,
            mimeType: type?.preferredMIMEType ?? "application/octet-stream",
            fileSize: Int64(resourceValues.fileSize ?? 0)
        )
    }

    /// 文件的最后修改时间，Unix 毫秒；读不到是 0
    static func modificationTime(of url: URL) -> Int64 {
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return 0 }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}

public extension Message {
    var isFolder: Bool { kind == .file && fileURL?.hasDirectoryPath == true }
}

public enum DeliveryOutcome: Sendable, Hashable {
    case delivered
    case failed(reason: String)
}

public extension Sender {
    /// 入队之后等到对方确认收到或失败。等待期间消息被删掉按失败处理。
    func outcome(of id: UUID) async -> DeliveryOutcome {
        while true {
            guard let message = messages.find(id: id) else {
                return .failed(reason: "消息已被删除，不再等待发送结果")
            }
            switch message.state {
            case .delivered:
                return .delivered
            case .failed(let reason):
                return .failed(reason: reason)
            case .queued, .sending:
                // 取消时立刻退出，别在主线程空转
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else {
                    return .failed(reason: "不再等待发送结果，消息没有取消，进度看 RemoteSync 的会话")
                }
            }
        }
    }
}
