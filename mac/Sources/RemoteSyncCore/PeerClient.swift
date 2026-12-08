import Foundation

public struct PeerClient: Sendable {
    public let peer: Peer
    private let session: URLSession

    public init(peer: Peer) {
        self.peer = peer
        session = URLSession(configuration: Self.makeConfiguration())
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
        var request = try request(for: Router.infoPath)
        request.httpMethod = "GET"
        return try await send(request, as: InfoResponse.self)
    }

    public func sendText(_ payload: TextPayload) async throws -> Receipt {
        var request = try request(for: Router.messagesPath)
        request.setValue(Wire.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = try Wire.encode(payload)
        return try await send(request, as: Receipt.self)
    }

    public func sendFile(
        _ meta: FileMeta,
        fileURL: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Receipt {
        var request = try request(for: Router.filesPath)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(meta.headerValue, forHTTPHeaderField: FileMeta.headerName)
        let reply = try await UploadTask.run(request: request, fileURL: fileURL, session: session, progress: progress)
        return try Self.decode(Receipt.self, status: reply.status, data: reply.data)
    }

    /// 向对方发起配对：把自己的名称、端口、令牌交过去，对方同意后回它的
    public static func pair(host: String, port: Int, announcing config: LocalConfig) async throws -> PairResponse {
        var request = try Self.request(
            for: Peer(name: "", host: host, port: port, token: ""),
            path: Router.pairPath,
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

    private static func request(for peer: Peer, path: String, timeout: TimeInterval? = nil) throws -> URLRequest {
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
        try Self.request(for: peer, path: path, timeout: timeout)
    }

    private func send<R: Decodable>(_ request: URLRequest, as type: R.Type) async throws -> R {
        let (data, response) = try await session.data(for: request)
        return try Self.decode(type, status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
    }

    static func decode<R: Decodable>(_ type: R.Type, status: Int, data: Data) throws -> R {
        guard (200 ..< 300).contains(status) else {
            let error = try? Wire.decoder.decode(ErrorResponse.self, from: data)
            throw SendFailure.rejected(status: status, code: error?.error, message: error?.message)
        }
        return try Wire.decoder.decode(type, from: data)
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
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> Reply {
        let delegate = UploadDelegate(progress: progress)
        let uploadSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
        defer { uploadSession.finishTasksAndInvalidate() }
        let task = uploadSession.uploadTask(with: request, fromFile: fileURL)
        return try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            task.resume()
        }
    }
}

private final class UploadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let progress: (@Sendable (Double) -> Void)?
    private var data = Data()
    private var completed = false
    var continuation: CheckedContinuation<UploadTask.Reply, any Error>?

    init(progress: (@Sendable (Double) -> Void)?) {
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
        progress?(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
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
