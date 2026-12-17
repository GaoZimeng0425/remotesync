import Foundation
import Synchronization

/// 对端 RemoteSync 的九个端点（SPEC §3.2）。连接怎么发是 HTTPClient 的事，这里只管每个端点的消息，
/// 和把连接层的「被拒了」翻成 RemoteSync 自己的失败 */
public struct PeerClient: Sendable {
    public let peer: Peer
    /// 这台设备此刻的令牌，进请求头 `X-RemoteSync-From` 让对方认出自己（SPEC §3.1）。
    /// 是闭包：每次发请求时读，重新生成令牌后发出去的就是新的
    public let ownToken: @Sendable () -> String
    private let client: HTTPClient

    /// [session] 只在单测里换 */
    public init(peer: Peer, ownToken: @escaping @Sendable () -> String, session: URLSession? = nil) {
        self.peer = peer
        self.ownToken = ownToken
        // 对端的令牌走 Authorization，自己的走 X-RemoteSync-From，两个都现读
        client = HTTPClient(
            baseURL: { HTTPClient.baseURL(host: peer.host, port: peer.port) },
            headers: {
                var headers: [String: String] = [:]
                if !peer.token.isEmpty { headers["Authorization"] = "Bearer \(peer.token)" }
                let token = ownToken()
                if !token.isEmpty { headers["X-RemoteSync-From"] = token }
                return headers
            },
            session: session
        )
    }

    public func fetchInfo() async throws -> InfoResponse {
        try await translated { try await client.json("GET", Endpoint.info.path, as: InfoResponse.self) }
    }

    /// 诊断连接用：问对方的 `/v1/info`，最多等 [timeout] 秒，顺便量这一趟用了多少毫秒
    public func probe(timeout: TimeInterval) async throws -> Diagnoser.Reply {
        let started = ContinuousClock.now
        let info: InfoResponse = try await translated { try await client.json("GET", Endpoint.info.path, timeout: timeout, as: InfoResponse.self) }
        return Diagnoser.Reply(info: info, milliseconds: Self.milliseconds(from: started, to: .now))
    }

    static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: end).components
        return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }

    public func sendText(_ payload: TextPayload) async throws -> Receipt {
        try await translated { try await client.json("POST", Endpoint.messages.path, body: Wire.encode(payload), contentType: Wire.contentType, as: Receipt.self) }
    }

    public func sendFile(
        _ meta: FileMeta,
        fileURL: URL,
        progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)? = nil,
        handle: UploadHandle? = nil
    ) async throws -> Receipt {
        try await translated {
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

    /// 对方最近的截图，最新的在前（SPEC §3.4，只有 Android 提供） */
    public func screenshots() async throws -> [Screenshot] {
        let page: ScreenshotPage = try await translated { try await client.json("GET", Endpoint.screenshotList.path, as: ScreenshotPage.self) }
        return page.items
    }

    /// 最长边不超过 512 的 JPEG。对方回的不是图片时按读不出来算 */
    public func screenshotThumbnail(id: String) async throws -> Data {
        let reply = try await translated { try await client.data("GET", Endpoint.screenshotThumbnail.path(id: id)) }
        guard reply.response?.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("image/jpeg") == true else {
            throw SendFailure.transport("缩略图读不出来")
        }
        return reply.data
    }

    /// 叫对方把这张截图发过来。文件按普通的文件消息送到，消息 ID 在应答里 */
    public func fetchScreenshot(id: String) async throws -> UUID {
        let reply: FetchResponse = try await translated { try await client.json("POST", Endpoint.screenshotFetch.path(id: id), body: Data(), as: FetchResponse.self) }
        return reply.id
    }

    /// 向对方发起配对：把自己的名称、端口、令牌交过去，对方同意后回它的 */
    public static func pair(host: String, port: Int, announcing config: LocalConfig) async throws -> PairResponse {
        let client = pairingClient(host: host, port: port)
        defer { client.finish() }
        let body = try Wire.encode(PairRequest(deviceName: config.deviceName, port: config.port, token: config.token))
        return try await translated(host: host, port: port) {
            try await client.json("POST", Endpoint.pair.path, body: body, contentType: Wire.contentType, timeout: 75, as: PairResponse.self)
        }
    }

    /// internal 是给单测看的：配对那一发不带 X-RemoteSync-From，就由这里担保 */
    static func pairingClient(host: String, port: Int) -> HTTPClient {
        HTTPClient(baseURL: { HTTPClient.baseURL(host: host, port: port) })
    }

    /// 发起配对。对方同意后这边存下对端，返回存下的那条。回的端口或令牌不完整时抛 incompleteReply，不入库 */
    @MainActor
    public static func initiate(
        host rawHost: String,
        port: Int,
        announcing config: LocalConfig,
        platform: String? = nil,
        addresses: [String]? = nil,
        peers: PeerStore
    ) async throws -> Peer {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let response = try await pair(host: host, port: port, announcing: config)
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
            addresses: known
        ))
    }

    private func translated<T>(_ request: () async throws -> T) async throws -> T {
        try await Self.translated(host: peer.host, port: peer.port, request)
    }

    /// 连接层只说得出「地址不合法」和「被拒了」，在这里翻成 RemoteSync 自己的失败。
    /// 连不上、超时这类照原样往上抛，说法由 FailureText 现读 */
    private static func translated<T>(host: String, port: Int, _ request: () async throws -> T) async throws -> T {
        do {
            return try await request()
        } catch HTTPClient.Failure.badAddress {
            throw SendFailure.transport("地址「\(host)」或端口 \(port) 不合法，请检查后重试。")
        } catch let rejected as HTTPClient.Rejected {
            throw SendFailure.rejected(status: rejected.status, code: rejected.code, message: rejected.message)
        }
    }
}

/// 按对端缓存的客户端：同一条对端记录复用，会话和连接接着用；记录变了才换新的。
/// 发消息、取截图和打招呼共用一份，哪个线程调都行
public final class PeerClientCache: Sendable {
    private let make: @Sendable (Peer) -> PeerClient
    private let clients = Mutex<[UUID: PeerClient]>([:])

    public convenience init(ownToken: @escaping @Sendable () -> String) {
        self.init(make: { PeerClient(peer: $0, ownToken: ownToken) })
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
