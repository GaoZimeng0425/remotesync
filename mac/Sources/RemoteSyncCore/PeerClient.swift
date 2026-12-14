import Foundation
import Synchronization

public struct PeerClient: Sendable {
    public let peer: Peer
    /// 这台设备此刻的令牌，进请求头 `X-RemoteSync-From` 让对方认出自己（SPEC §3.1）。
    /// 是闭包：每次发请求时读，重新生成令牌后发出去的就是新的
    public let ownToken: @Sendable () -> String
    private let session: URLSession

    public init(peer: Peer, ownToken: @escaping @Sendable () -> String) {
        self.peer = peer
        self.ownToken = ownToken
        session = URLSession(configuration: Self.makeConfiguration())
    }

    /// 单测里换会话用
    init(peer: Peer, ownToken: @escaping @Sendable () -> String, session: URLSession) {
        self.peer = peer
        self.ownToken = ownToken
        self.session = session
    }

    public static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30 // 两次收到数据之间的最长等待
        configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    public func fetchInfo() async throws -> InfoResponse {
        var request = try request(for: Endpoint.info.path)
        request.httpMethod = "GET"
        return try await send(request, as: InfoResponse.self)
    }

    /// 诊断连接用：问对方的 `/v1/info`，最多等 [timeout] 秒，顺便量这一趟用了多少毫秒
    public func probe(timeout: TimeInterval) async throws -> Diagnoser.Reply {
        var request = try request(for: Endpoint.info.path, timeout: timeout)
        request.httpMethod = "GET"
        let started = ContinuousClock.now
        let info = try await send(request, as: InfoResponse.self)
        return Diagnoser.Reply(info: info, milliseconds: Self.milliseconds(from: started, to: .now))
    }

    static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: end).components
        return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }

    public func sendText(_ payload: TextPayload) async throws -> Receipt {
        var request = try request(for: Endpoint.messages.path)
        request.setValue(Wire.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = try Wire.encode(payload)
        return try await send(request, as: Receipt.self)
    }

    public func sendFile(
        _ meta: FileMeta,
        fileURL: URL,
        progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)? = nil,
        handle: UploadHandle? = nil
    ) async throws -> Receipt {
        var request = try request(for: Endpoint.files.path)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(meta.headerValue, forHTTPHeaderField: FileMeta.headerName)
        let reply = try await UploadTask.run(request: request, fileURL: fileURL, session: session, progress: progress, handle: handle)
        return try Self.decode(Receipt.self, status: reply.status, data: reply.data)
    }

    /// 对方最近的截图，最新的在前（SPEC §3.4，只有 Android 提供）
    public func screenshots() async throws -> [Screenshot] {
        var request = try request(for: Endpoint.screenshotList.path)
        request.httpMethod = "GET"
        return try await send(request, as: ScreenshotPage.self).items
    }

    /// 最长边不超过 512 的 JPEG。对方回的不是图片时按读不出来算
    public func screenshotThumbnail(id: String) async throws -> Data {
        var request = try request(for: Endpoint.screenshotThumbnailPath(id: id))
        request.httpMethod = "GET"
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        guard (200 ..< 300).contains(http?.statusCode ?? 0) else {
            throw Self.rejection(status: http?.statusCode ?? 0, data: data)
        }
        guard http?.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("image/jpeg") == true else {
            throw SendFailure.transport("缩略图读不出来")
        }
        return data
    }

    /// 叫对方把这张截图发过来。文件按普通的文件消息送到，消息 ID 在应答里
    public func fetchScreenshot(id: String) async throws -> UUID {
        var request = try request(for: Endpoint.screenshotFetchPath(id: id))
        request.httpMethod = "POST"
        request.httpBody = Data()
        return try await send(request, as: FetchResponse.self).id
    }

    /// 向对方发起配对：把自己的名称、端口、令牌交过去，对方同意后回它的
    public static func pair(host: String, port: Int, announcing config: LocalConfig) async throws -> PairResponse {
        var request = try Self.request(
            for: Peer(name: "", host: host, port: port, token: ""),
            path: Endpoint.pair.path,
            timeout: 75
        )
        request.setValue(Wire.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = try Wire.encode(PairRequest(deviceName: config.deviceName, port: config.port, token: config.token))
        let session = URLSession(configuration: makeConfiguration())
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return try decode(PairResponse.self, status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
    }

    /// 发起配对。对方同意后这边存下对端，返回存下的那条。回的端口或令牌不完整时抛 incompleteReply，不入库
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

    /// internal 是给单测看的：配对那一发不带 X-RemoteSync-From，就由这里担保
    static func request(for peer: Peer, path: String, timeout: TimeInterval? = nil) throws -> URLRequest {
        guard let url = peer.baseURL?.appending(path: path) else {
            throw SendFailure.transport("地址「\(peer.host)」或端口 \(peer.port) 不合法，请检查后重试。")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if !peer.token.isEmpty {
            request.setValue("Bearer \(peer.token)", forHTTPHeaderField: "Authorization")
        }
        if let timeout { request.timeoutInterval = timeout }
        return request
    }

    private func request(for path: String, timeout: TimeInterval? = nil) throws -> URLRequest {
        var request = try Self.request(for: peer, path: path, timeout: timeout)
        // 放在实例方法里，配对那一发（走静态的 request）就不带这个头；值现读，令牌换了立刻跟上
        let token = ownToken()
        if !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "X-RemoteSync-From")
        }
        return request
    }

    private func send<R: Decodable>(_ request: URLRequest, as type: R.Type) async throws -> R {
        let (data, response) = try await session.data(for: request)
        return try Self.decode(type, status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
    }

    static func decode<R: Decodable>(_ type: R.Type, status: Int, data: Data) throws -> R {
        guard (200 ..< 300).contains(status) else {
            throw rejection(status: status, data: data)
        }
        return try Wire.decoder.decode(type, from: data)
    }

    /// 非 2xx 时该抛的拒绝。正文解不出来时只有状态码
    private static func rejection(status: Int, data: Data) -> SendFailure {
        let error = try? Wire.decoder.decode(ErrorResponse.self, from: data)
        return .rejected(status: status, code: error?.error, message: error?.message)
    }
}

/// 一次上传的把手：外面拿着它把上传停掉。上传还没建起来就被人取消了，记下来，建起来立刻停
public final class UploadHandle: Sendable {
    // URLSessionTask 不是 Sendable，Mutex 的状态包一层才放得进它
    private struct Cell: @unchecked Sendable {
        var task: URLSessionTask?
        var cancelled = false
    }

    private let state = Mutex(Cell())

    func install(_ task: URLSessionTask) {
        let cancelled = state.withLock {
            $0.task = task
            return $0.cancelled
        }
        if cancelled { task.cancel() }
    }

    public func cancel() {
        let task = state.withLock { $0.cancelled = true; return $0.task }
        task?.cancel()
    }
}

/// 一次性上传：带进度回调的上传必须走 delegate 会话，async 便捷接口拿不到发送进度
private enum UploadTask {
    struct Reply {
        let status: Int
        let data: Data
    }

    static func run(
        request: URLRequest,
        fileURL: URL,
        session: URLSession,
        progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)?,
        handle: UploadHandle? = nil
    ) async throws -> Reply {
        let delegate = UploadDelegate(progress: progress)
        let uploadSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
        defer { uploadSession.finishTasksAndInvalidate() }
        let task = uploadSession.uploadTask(with: request, fromFile: fileURL)
        handle?.install(task)
        return try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            task.resume()
        }
    }
}

private final class UploadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)?
    private var data = Data()
    private var completed = false
    var continuation: CheckedContinuation<UploadTask.Reply, any Error>?

    init(progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)?) {
        self.progress = progress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        progress?(totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        self.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard !completed else { return }
        completed = true
        if let error {
            continuation?.resume(throwing: error)
        } else {
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            continuation?.resume(returning: UploadTask.Reply(status: status, data: data))
        }
    }
}
