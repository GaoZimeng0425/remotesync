import Foundation
import RemoteLinkCore

/// 配对时替用户做决定的人。实现方负责弹确认框；界面不在前台就抛 notInForeground。
/// [known] 是请求里的令牌对上的已有记录（SPEC §3.4）：同一台设备换了地址再来，确认框要把这件事讲清楚
public protocol PairApprover: Sendable {
    func approve(_ request: PairRequest, from remote: RemoteHost, known: Peer?) async throws -> Bool
}

@MainActor
public final class ReceiveService {
    public struct ResolvedPeer: Sendable {
        public var host: String
        public var platform: String?

        public init(host: String, platform: String?) {
            self.host = host
            self.platform = platform
        }
    }

    public var pairTimeout: Duration = .seconds(60)

    /// 配对时把来源 IP 换成更好认的 MagicDNS 名和系统类型；没有 tailscale 时为 nil
    public var peerResolver: (@Sendable (String) async -> ResolvedPeer?)?

    public var pairApprover: (any PairApprover)?

    public var onReceived: ((Message) -> Void)?

    /// 这台设备此刻的全部地址，写进 /v1/info 和配对的应答（SPEC §3.3）
    public var ownAddresses: @Sendable () -> [String] = { [] }

    private let config: ConfigStore
    private let peers: PeerStore
    private let messages: MessageStore
    private let paths: AppPaths
    private var pendingPairing = false

    public init(config: ConfigStore, peers: PeerStore, messages: MessageStore, paths: AppPaths) {
        self.config = config
        self.peers = peers
        self.messages = messages
        self.paths = paths
    }

    /// 这台设备提供的端点（SPEC §3.2）。服务器收请求体和分派都看它，处理器都跳回主线程干活。
    /// 处理器拿着服务，服务不存表：拿着表的人不用另外记着持有服务，也不会互相引用
    public var routes: RouteTable {
        var table = RouteTable(
            authorize: { [config] token in
                await AccessToken.matches(Tokens.normalize(token), config.config.token)
            },
            failures: ProtocolError.rejections
        )
        table.route(Endpoint.info, handler: serve { service, _, remote in
            .json(try await service.info(from: remote))
        })
        table.route(Endpoint.pair, handler: serve { service, request, remote in
            .json(try await service.pair(try service.decodeBody(PairRequest.self, from: request), from: remote))
        })
        table.route(Endpoint.messages, handler: serve { service, request, remote in
            .json(try await service.receiveText(try service.decodeBody(TextPayload.self, from: request), from: remote))
        })
        table.route(Endpoint.files, handler: serve { service, request, remote in
            guard let temporaryURL = request.uploadURL else { throw ProtocolError.badRequest("缺少文件内容") }
            let meta = try FileMeta(headerValue: request.headers["x-remotesync-meta"] ?? "")
            return .json(try await service.receiveFile(meta, at: temporaryURL, from: remote))
        })
        return table
    }

    private func serve(
        _ handle: @escaping @MainActor (ReceiveService, HTTPRequest, RemoteHost) async throws -> HTTPResponse
    ) -> RouteTable.Handler {
        { request, remote in try await handle(self, request, remote) }
    }

    /// 小请求体的解码（SPEC §3.4）：缺了回 400，超过上限回 413，解不出来回 400
    private func decodeBody<T: Decodable>(_ type: T.Type, from request: HTTPRequest) throws -> T {
        guard let body = request.body else { throw ProtocolError.badRequest("缺少请求内容") }
        guard body.count <= Endpoint.textLimit else { throw ProtocolError.tooLarge }
        do {
            return try Wire.decoder.decode(T.self, from: body)
        } catch {
            throw ProtocolError.badRequest("内容无法解析")
        }
    }

    public func info(from remote: RemoteHost) async throws -> InfoResponse {
        _ = try peers.peer(from: remote)
        return InfoResponse(deviceName: config.config.deviceName, port: config.config.port, addresses: reportedAddresses)
    }

    private var reportedAddresses: [String]? {
        let own = ownAddresses()
        return own.isEmpty ? nil : own
    }

    public func pair(_ request: PairRequest, from remote: RemoteHost) async throws -> PairResponse {
        guard !pendingPairing else { throw ProtocolError.busy }
        guard Tokens.looksValid(request.token), (1 ... 65_535).contains(request.port),
              !request.deviceName.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ProtocolError.badRequest("配对信息不完整")
        }
        guard let approver = pairApprover else { throw ProtocolError.notInForeground }
        pendingPairing = true
        defer { pendingPairing = false }
        // 令牌和一条记录相同就是同一台设备换了地址，确认框拿它把话说清楚（SPEC §3.4）
        let known = peers.peer(matchingToken: request.token)
        guard try await withTimeout(pairTimeout, operation: { try await approver.approve(request, from: remote, known: known) }) else {
            throw ProtocolError.declined
        }
        var host = HostName.canonical(remote.address)
        var platform: String?
        if let resolver = peerResolver, let resolved = await resolver(remote.address) {
            host = resolved.host
            platform = resolved.platform
        }
        try peers.upsert(Peer(
            name: request.deviceName,
            host: host,
            port: request.port,
            token: request.token,
            platform: platform,
            addresses: [HostName.canonical(remote.address)] + PeerAddresses.accepted(request.addresses ?? []).filter { !HostName.same($0, remote.address) }
        ))
        return PairResponse(
            deviceName: config.config.deviceName, port: config.config.port, token: config.config.token, addresses: reportedAddresses
        )
    }

    public func receiveText(_ payload: TextPayload, from remote: RemoteHost) async throws -> Receipt {
        guard payload.kind == "text", !payload.text.isEmpty else { throw ProtocolError.badRequest("文字消息为空") }
        // 先认对端再去重：被移除的设备即使重发旧消息也拿不到回执
        let peer = try peers.peer(from: remote)
        if let existing = messages.existingReceipt(id: payload.id) { return existing }
        let message = Message(
            id: payload.id,
            peerID: peer.id,
            direction: .received,
            kind: .text,
            text: payload.text,
            createdAt: payload.createdAt,
            receivedAt: Time.nowMilliseconds()
        )
        try messages.append(message)
        onReceived?(message)
        return message.receipt
    }

    public func receiveFile(_ meta: FileMeta, at temporaryURL: URL, from remote: RemoteHost) async throws -> Receipt {
        try meta.validate()
        let peer = try peers.peer(from: remote)
        if let existing = messages.existingReceipt(id: meta.id) { return existing }
        let directory = paths.receivedDirectory.appending(path: meta.id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appending(path: FileName.sanitized(meta.fileName))
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        // 设不上不算错，文件照常算收到（SPEC §3.4）
        if meta.modifiedAt > 0 {
            try? FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: TimeInterval(meta.modifiedAt) / 1000)], ofItemAtPath: destination.path
            )
        }
        // 以实际落盘的字节数为准，不信任对方报的数
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        let message = Message(
            id: meta.id,
            peerID: peer.id,
            direction: .received,
            kind: .file,
            fileName: meta.fileName,
            fileURL: destination,
            mimeType: meta.mimeType,
            fileSize: (attributes[.size] as? NSNumber)?.int64Value,
            createdAt: meta.createdAt,
            receivedAt: Time.nowMilliseconds()
        )
        try messages.append(message)
        onReceived?(message)
        return message.receipt
    }
}

public extension TailscaleStatus {
    func resolvedPeer(for address: String) -> ReceiveService.ResolvedPeer? {
        guard let device = device(address: address) else { return nil }
        return ReceiveService.ResolvedPeer(host: device.preferredHost, platform: device.os)
    }
}

/// 先到先得：超过时限抛 pairTimeout，并取消等用户的那段逻辑
func withTimeout<T: Sendable>(
    _ duration: Duration,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: duration)
            throw ProtocolError.pairTimeout
        }
        guard let first = try await group.next() else { throw ProtocolError.pairTimeout }
        group.cancelAll()
        return first
    }
}

/// 收到的文件名只当显示名用；落盘前去掉路径成分和控制字符
public enum FileName {
    public static func sanitized(_ raw: String) -> String {
        var name = (raw as NSString).lastPathComponent
        let forbidden = CharacterSet.controlCharacters
            .union(.newlines)
            .union(CharacterSet(charactersIn: "\\:"))
        name = String(name.unicodeScalars.map { forbidden.contains($0) ? "_" : Character($0) })
        if name.isEmpty || name == "." || name == ".." { name = "file" }
        // APFS 的文件名上限是 255 个 UTF-16 码元，一个 emoji 就占两个，按字符数截会超
        if name.utf16.count > 200 {
            name = String(decoding: name.utf16.prefix(200), as: UTF16.self)
        }
        return name
    }
}

/// 收到配对请求时挂起，等界面上的用户点头或摇头；超时取消等于拒绝
@MainActor @Observable
public final class PairingCoordinator: PairApprover {
    public struct Pending: Identifiable, Sendable {
        public let id = UUID()
        public var request: PairRequest
        public var remote: RemoteHost
        /// 请求里的令牌对上的已有记录，没有是 nil（SPEC §3.4）。确认框按它选第二句话
        public var known: Peer?
    }

    public private(set) var pending: Pending?
    public var onPending: (() -> Void)?
    private var continuation: CheckedContinuation<Bool, Never>?

    public init() {}

    public func approve(_ request: PairRequest, from remote: RemoteHost, known: Peer? = nil) async throws -> Bool {
        guard pending == nil else { throw ProtocolError.busy }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                pending = Pending(request: request, remote: remote, known: known)
                onPending?()
            }
        } onCancel: {
            Task { @MainActor in self.resolve(false) }
        }
    }

    public func resolve(_ approved: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        pending = nil
        continuation.resume(returning: approved)
    }
}
