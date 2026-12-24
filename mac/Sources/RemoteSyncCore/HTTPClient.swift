import Foundation
import Synchronization

/// 通用的 HTTP 客户端（SPEC §4）：带着对方的地址和每个请求都要带的头，发 JSON、读原始字节、带进度地上传文件。
/// 它只认线上的错误信封，不认识 RemoteSync 的消息。和 Android 的 HTTPClient.kt 是同一组能力
public struct HTTPClient: Sendable {
    /// 对方的一发应答
    public struct Reply: Sendable {
        public let status: Int
        /// 对方回的不是 HTTP 应答时是 nil
        public let response: HTTPURLResponse?
        public let data: Data
    }

    /// 对方回的不是 2xx。正文解得出错误信封时带着错误码和那句话，解不出只有状态码
    public struct Rejected: Error, Sendable, Equatable {
        public let status: Int
        public let code: String?
        public let message: String?
    }

    public enum Failure: Error, Sendable, Equatable {
        /// 对方的主机名或端口写得不合法，拼不出地址，请求没发出去
        case badAddress
    }

    /// 对方在哪儿。每次发请求时现读，地址换了立刻跟上
    private let baseURL: @Sendable () -> URL?
    /// 每个请求都带的头。也是每次现读，令牌换了立刻跟上
    private let headers: @Sendable () -> [String: String]
    private let session: URLSession

    /// [session] 只在单测里换
    public init(
        baseURL: @escaping @Sendable () -> URL?,
        headers: @escaping @Sendable () -> [String: String] = { [:] },
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        self.headers = headers
        self.session = session ?? URLSession(configuration: HTTPClient.makeConfiguration())
    }

    public static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30 // 两次收到数据之间的最长等待
        configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = [:] // 空字典是不走系统代理，代理到不了对端
        return configuration
    }

    /// 主机名加端口拼出的地址。IPv6 字面量带方括号，写得非法时是 nil
    public static func baseURL(host: String, port: Int) -> URL? {
        URL(string: "http://\(bracketed(host)):\(port)")
    }

    public static func bracketed(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains(":"), !trimmed.hasPrefix("[") else { return trimmed }
        return "[\(trimmed)]"
    }

    func request(_ method: String, _ path: String, body: Data? = nil, contentType: String? = nil, timeout: TimeInterval? = nil) throws -> URLRequest {
        guard let url = baseURL()?.appending(path: path) else { throw Failure.badAddress }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in headers() {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.httpBody = body
        if let timeout { request.timeoutInterval = timeout }
        return request
    }

    func send(_ request: URLRequest) async throws -> Reply {
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        return Reply(status: http?.statusCode ?? 0, response: http, data: data)
    }

    /// 发一个请求，2xx 的正文解成 [R]。不是 2xx 抛 Rejected
    public func json<R: Decodable>(
        _ method: String,
        _ path: String,
        body: Data? = nil,
        contentType: String? = nil,
        timeout: TimeInterval? = nil,
        as type: R.Type
    ) async throws -> R {
        let reply = try await data(method, path, body: body, contentType: contentType, timeout: timeout)
        return try Self.decode(type, status: reply.status, data: reply.data)
    }

    /// 发一个请求，读回原始的应答。不是 2xx 抛 Rejected。连不上、超时这类照系统抛的原样往上抛
    public func data(_ method: String, _ path: String, body: Data? = nil, contentType: String? = nil, timeout: TimeInterval? = nil) async throws -> Reply {
        let reply = try await send(request(method, path, body: body, contentType: contentType, timeout: timeout))
        guard (200 ..< 300).contains(reply.status) else { throw Self.rejection(status: reply.status, data: reply.data) }
        return reply
    }

    /// 带进度地上传一个文件，读回原始的应答，不是 2xx 也不抛
    public func upload(
        _ path: String,
        fileURL: URL,
        contentType: String,
        headers extra: [String: String] = [:],
        progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)? = nil,
        handle: UploadHandle? = nil
    ) async throws -> Reply {
        var request = try request("POST", path, contentType: contentType)
        for (name, value) in extra {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return try await UploadTask.run(request: request, fileURL: fileURL, session: session, progress: progress, handle: handle)
    }

    /// 2xx 的正文解成 [R]，不是 2xx 抛 Rejected
    public static func decode<R: Decodable>(_ type: R.Type, status: Int, data: Data) throws -> R {
        guard (200 ..< 300).contains(status) else { throw rejection(status: status, data: data) }
        return try JSON.decoder.decode(type, from: data)
    }

    private static func rejection(status: Int, data: Data) -> Rejected {
        let error = try? JSON.decoder.decode(ErrorResponse.self, from: data)
        return Rejected(status: status, code: error?.error, message: error?.message)
    }

    /// 不再用了要调一次，系统才会回收这个会话。用完即弃的客户端靠它，常驻的客户端不用管
    public func finish() {
        session.finishTasksAndInvalidate()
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
    static func run(
        request: URLRequest,
        fileURL: URL,
        session: URLSession,
        progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)?,
        handle: UploadHandle? = nil
    ) async throws -> HTTPClient.Reply {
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
    var continuation: CheckedContinuation<HTTPClient.Reply, any Error>?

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
            let http = task.response as? HTTPURLResponse
            continuation?.resume(returning: HTTPClient.Reply(status: http?.statusCode ?? 0, response: http, data: data))
        }
    }
}
