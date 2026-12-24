import Foundation
import Synchronization

/// 对端 RemoteSync 的九个端点（SPEC §3.2）。连接怎么发是 HTTPClient 的事，走哪个地址问 PeerRoutes，
/// 这里只管每个端点的消息，和把连接层的「被拒了」翻成 RemoteSync 自己的失败
public struct PeerClient: Sendable {
    public let peer: Peer
    /// 这台设备此刻的令牌，进请求头 `X-RemoteSync-From` 让对方认出自己（SPEC §3.1）。
    /// 是闭包：每次发请求时读，重新生成令牌后发出去的就是新的
    public let ownToken: @Sendable () -> String
    private let routes: PeerRoutes
    private let session: URLSession

    /// [routes] 和 [session] 由 PeerClientCache 给，几台对端共用
    public init(
        peer: Peer, ownToken: @escaping @Sendable () -> String, routes: PeerRoutes = PeerRoutes(), session: URLSession? = nil
    ) {
        self.peer = peer
        self.ownToken = ownToken
        self.routes = routes
        self.session = session ?? URLSession(configuration: HTTPClient.makeConfiguration())
    }

    /// 对端的令牌走 Authorization，自己的走 X-RemoteSync-From，和自己的地址一起，每次发请求都现读
    private func client(for host: String) -> HTTPClient {
        HTTPClient(
            baseURL: { [peer] in HTTPClient.baseURL(host: host, port: peer.port) },
            headers: { [peer, ownToken, routes] in
                var headers: [String: String] = [:]
                if !peer.token.isEmpty { headers["Authorization"] = "Bearer \(peer.token)" }
                let token = ownToken()
                if !token.isEmpty { headers["X-RemoteSync-From"] = token }
                let own = routes.ownAddresses()
                if !own.isEmpty { headers["X-RemoteSync-Addresses"] = own.joined(separator: ",") }
                return headers
            },
            session: session
        )
    }

    /// 挑一个地址，把 [send] 交给连着它的客户端
    private func reach<T>(_ send: (HTTPClient, _ host: String) async throws -> T) async throws -> T {
        let hosts = peer.candidates
        let host = try await routes.host(among: hosts, port: peer.port)
        do {
            let result = try await Self.translated(host: host, port: peer.port) { try await send(client(for: host), host) }
            routes.remember(host, among: hosts, port: peer.port)
            return result
        } catch {
            routes.forget(hosts, port: peer.port)
            throw error
        }
    }

    public func fetchInfo() async throws -> InfoResponse {
        try await reach { client, _ in try await client.json("GET", Endpoint.info.path, as: InfoResponse.self) }
    }

    /// 打招呼和诊断连接用：问对方的 `/v1/info`，最多等 [timeout] 秒，顺便说出走的是哪个地址、用了多少毫秒
    public func probe(timeout: TimeInterval) async throws -> Diagnoser.Reply {
        try await reach { client, host in
            let started = ContinuousClock.now
            let info = try await client.json("GET", Endpoint.info.path, timeout: timeout, as: InfoResponse.self)
            return Diagnoser.Reply(info: info, milliseconds: Self.milliseconds(from: started, to: .now), host: host)
        }
    }

    static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: end).components
        return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }

    public func sendText(_ payload: TextPayload) async throws -> Receipt {
        try await reach { client, _ in
            try await client.json("POST", Endpoint.messages.path, body: Wire.encode(payload), contentType: Wire.contentType, as: Receipt.self)
        }
    }

    public func sendFile(
        _ meta: FileMeta,
        fileURL: URL,
        progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)? = nil,
        handle: UploadHandle? = nil
    ) async throws -> Receipt {
        try await reach { client, _ in
            let reply = try await client.upload(
                Endpoint.files.path,
                fileURL: fileURL,
                contentType: "application/octet-stream",
                headers: [FileMeta.headerName: meta.headerValue],
                progress: progress,
                handle: handle
            )
            return try HTTPClient.decode(Receipt.self, status: reply.status, data: reply.data)
        }
    }

    /// 对方最近的截图，最新的在前（SPEC §3.4，只有 Android 提供）
    public func screenshots() async throws -> [Screenshot] {
        try await reach { client, _ in
            try await client.json("GET", Endpoint.screenshotList.path, as: ScreenshotPage.self).items
        }
    }

    /// 最长边不超过 512 的 JPEG。对方回的不是图片时按读不出来算
    public func screenshotThumbnail(id: String) async throws -> Data {
        let reply = try await reach { client, _ in try await client.data("GET", Endpoint.screenshotThumbnail.path(id: id)) }
        guard reply.response?.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("image/jpeg") == true else {
            throw SendFailure.transport("缩略图读不出来")
        }
        return reply.data
    }

    /// 叫对方把这张截图发过来。文件按普通的文件消息送到，消息 ID 在应答里
    public func fetchScreenshot(id: String) async throws -> UUID {
        try await reach { client, _ in
            try await client.json("POST", Endpoint.screenshotFetch.path(id: id), body: Data(), as: FetchResponse.self).id
        }
    }

    /// 向对方发起配对：把自己的名称、端口、令牌和全部地址交过去，对方同意后回它的
    public static func pair(host: String, port: Int, announcing config: LocalConfig, ownAddresses: [String] = []) async throws -> PairResponse {
        let client = pairingClient(host: host, port: port)
        defer { client.finish() }
        let body = try Wire.encode(PairRequest(
            deviceName: config.deviceName, port: config.port, token: config.token, addresses: ownAddresses.isEmpty ? nil : ownAddresses
        ))
        return try await translated(host: host, port: port) {
            try await client.json("POST", Endpoint.pair.path, body: body, contentType: Wire.contentType, timeout: 75, as: PairResponse.self)
        }
    }

    /// internal 是给单测看的：配对那一发不带 X-RemoteSync-From，就由这里担保
    static func pairingClient(host: String, port: Int) -> HTTPClient {
        HTTPClient(baseURL: { HTTPClient.baseURL(host: host, port: port) })
    }

    /// 发起配对。对方同意后这边存下对端，返回存下的那条。回的端口或令牌不完整时抛 incompleteReply，不入库
    @MainActor
    public static func initiate(
        host rawHost: String,
        port: Int,
        announcing config: LocalConfig,
        ownAddresses: [String] = [],
        platform: String? = nil,
        addresses: [String]? = nil,
        peers: PeerStore
    ) async throws -> Peer {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let response = try await pair(host: host, port: port, announcing: config, ownAddresses: ownAddresses)
        guard (1 ... 65_535).contains(response.port), Tokens.looksValid(response.token) else {
            throw SendFailure.incompleteReply
        }
        // 解析不了就照旧只记域名：对方那边已经存下了这边，这边不能因为查不到地址就不存。
        // 从列表里选的设备可能一个地址都没带，那就和手填的一样去解析
        let known: [String]
        if let addresses, !addresses.isEmpty {
            known = addresses
        } else {
            known = (try? await NameLookup.addresses(of: host)) ?? []
        }
        return try peers.upsert(Peer(
            name: response.deviceName,
            host: host,
            port: response.port,
            token: response.token,
            platform: platform,
            addresses: known + PeerAddresses.accepted(response.addresses ?? []).filter { !known.contains($0) }
        ))
    }

    /// 连接层只说得出「地址不合法」和「被拒了」，在这里翻成 RemoteSync 自己的失败。
    /// 连不上、超时这类照原样往上抛，说法由 FailureText 现读
    private static func translated<T>(host: String, port: Int, _ request: () async throws -> T) async throws -> T {
        do {
            return try await request()
        } catch HTTPClient.Failure.badAddress {
            throw SendFailure.badAddress(host: host, port: port)
        } catch let rejected as HTTPClient.Rejected {
            throw SendFailure.rejected(status: rejected.status, code: rejected.code, message: rejected.message)
        }
    }
}

/// 按对端缓存的客户端：同一条对端记录复用，记录变了才换新的。会话、连接和挑地址的记忆几台对端共用一份。
/// 发消息、取截图和打招呼都从这里拿，哪个线程调都行
public final class PeerClientCache: Sendable {
    private let make: @Sendable (Peer) -> PeerClient
    private let clients = Mutex<[UUID: PeerClient]>([:])

    public convenience init(ownToken: @escaping @Sendable () -> String, routes: PeerRoutes = PeerRoutes()) {
        let session = URLSession(configuration: HTTPClient.makeConfiguration())
        self.init(make: { PeerClient(peer: $0, ownToken: ownToken, routes: routes, session: session) })
    }

    /// 单测里换成数次数的
    init(make: @escaping @Sendable (Peer) -> PeerClient) {
        self.make = make
    }

    public func client(for peer: Peer) -> PeerClient {
        clients.withLock { held in
            if let cached = held[peer.id], cached.peer == peer { return cached }
            let client = make(peer)
            held[peer.id] = client
            return client
        }
    }
}
