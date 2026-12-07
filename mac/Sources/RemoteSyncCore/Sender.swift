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

    public init(peers: PeerStore, messages: MessageStore) {
        self.peers = peers
        self.messages = messages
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

    private func deliver(_ message: Message, peer: Peer? = nil) async {
        guard let peer = peer ?? peers.peer(id: message.peerID) else {
            mark(message, .failed(message: "对端已被移除"))
            return
        }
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
                    createdAt: message.createdAt
                )
                _ = try await client.sendFile(meta, fileURL: fileURL, progress: throttle(for: message.id))
            }
            mark(message, .delivered)
        } catch {
            mark(message, .failed(message: FailureText.describe(error)))
        }
        progress.clear(message.id)
    }

    /// 同一个对端复用会话，连接可以接着用；对端的地址、端口或令牌变了才换新的
    private func client(for peer: Peer) -> PeerClient {
        if let cached = clients[peer.id], cached.peer == peer {
            return cached
        }
        let client = PeerClient(peer: peer)
        clients[peer.id] = client
        return client
    }

    private func mark(_ message: Message, _ state: DeliveryState) {
        var updated = message
        updated.state = state
        try? messages.update(updated)
    }

    /// 进度回调一秒来几十次，只有变化超过 1% 才值得切回主线程更新界面
    private func throttle(for id: UUID) -> @Sendable (Double) -> Void {
        let last = Mutex(0.0)
        return { [progress] fraction in
            let shouldReport = last.withLock { stored in
                guard fraction - stored >= 0.01 || fraction >= 1 else { return false }
                stored = fraction
                return true
            }
            if shouldReport {
                Task { @MainActor in progress.set(fraction, for: id) }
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
