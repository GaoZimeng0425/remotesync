import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import Synchronization

public enum ListenError: Error, Sendable, Hashable {
    case portInUse(Int)
    case permissionDenied(Int)
    case failed(port: Int, message: String)

    public var message: String {
        switch self {
        case .portInUse(let port): "端口 \(port) 已被其他程序占用，请在设置里换一个端口。"
        case .permissionDenied(let port): "没有权限使用端口 \(port)，请换一个大于 1024 的端口。"
        case .failed(_, let message): "无法开始接收：\(message)"
        }
    }
}

/// 准入和文件上传的令牌校验都在请求头阶段完成，没过的请求一个字节都不落盘。
/// 请求体边到边写进临时文件，大文件不占内存。
public final class HTTPServer: Sendable {
    public struct Options: Sendable {
        public var port: Int
        public var incomingDirectory: URL
        public var bearer: BearerToken
        /// 此刻的网，准入按它判。换成读快照的闭包，改了设置立刻生效
        public var admission: @Sendable () -> any Admission
        public var maxTextBytes: Int
        public var maxFileBytes: Int64
        /// 一个请求进行中，这么久没收到任何字节就断开连接
        public var idleTimeout: TimeAmount
        /// 请求头阶段就判定要拒的请求，请求体照收但丢弃；丢到这个量就直接断开
        public var discardLimit: Int64

        public init(
            port: Int = Endpoint.defaultPort,
            incomingDirectory: URL,
            bearer: BearerToken,
            admission: @escaping @Sendable () -> any Admission = { TailscaleNetwork() },
            maxTextBytes: Int = Endpoint.textLimit,
            maxFileBytes: Int64 = 100 << 30,
            idleTimeout: TimeAmount = .seconds(60),
            discardLimit: Int64 = 16 << 20
        ) {
            self.port = port
            self.incomingDirectory = incomingDirectory
            self.bearer = bearer
            self.admission = admission
            self.maxTextBytes = maxTextBytes
            self.maxFileBytes = maxFileBytes
            self.idleTimeout = idleTimeout
            self.discardLimit = discardLimit
        }
    }

    private let routes: RouteTable
    private let options: Options
    private let channel: Mutex<Channel?>

    public init(routes: RouteTable, options: Options) {
        self.routes = routes
        self.options = options
        channel = Mutex(nil)
    }

    public var port: Int? {
        channel.withLock { $0?.localAddress?.port }
    }

    /// 开始监听，返回实际端口（传 0 时由系统分配）。
    /// 先试双栈：macOS 上监听 "::" 会同时收 IPv4（来源显示为 ::ffff:a.b.c.d）和 IPv6；不支持双栈时再退回只收 IPv4。
    public func start() async throws -> Int {
        try FileManager.default.createDirectory(at: options.incomingDirectory, withIntermediateDirectories: true)
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [routes, options] channel in
                channel.pipeline.configureHTTPServerPipeline(withPipeliningAssistance: true).flatMapThrowing { _ -> Void in
                    _ = try channel.pipeline.syncOperations.addHandler(ConnectionHandler(routes: routes, options: options))
                }
            }
        func bind(_ host: String) async throws -> Channel {
            do {
                return try await bootstrap.bind(host: host, port: options.port).get()
            } catch let error as IOError {
                switch error.errnoCode {
                case EADDRINUSE: throw ListenError.portInUse(options.port)
                case EACCES: throw ListenError.permissionDenied(options.port)
                default: throw ListenError.failed(port: options.port, message: String(describing: error))
                }
            }
        }
        let bound: Channel
        do {
            bound = try await bind("::")
        } catch let error as ListenError {
            // 只有「这台机器不支持双栈」才值得退回只收 IPv4；端口冲突、没权限直接报给用户
            if case .failed = error {
                bound = try await bind("0.0.0.0")
            } else {
                throw error
            }
        }
        channel.withLock { $0 = bound }
        return bound.localAddress?.port ?? options.port
    }

    public func stop() async {
        let current: Channel? = channel.withLock { held in
            defer { held = nil }
            return held
        }
        try? await current?.close().get()
    }
}

/// 请求进行中的空闲计时。到点时这段时间没来过字节就断开；来过就再等一轮，所以传多久都查得出之后的卡死
private final class IdleWatchdog: Sendable {
    private struct State {
        var activity = 0
        var timer: Scheduled<Void>?
    }

    private let state = Mutex(State())

    func noteActivity() {
        state.withLock { $0.activity += 1 }
    }

    func restart(on channel: Channel, timeout: TimeAmount) {
        state.withLock { current in
            current.timer?.cancel()
            current.timer = schedule(on: channel, timeout: timeout, since: current.activity)
        }
    }

    func cancel() {
        state.withLock { current in
            current.timer?.cancel()
            current.timer = nil
        }
    }

    private func schedule(on channel: Channel, timeout: TimeAmount, since generation: Int) -> Scheduled<Void> {
        channel.eventLoop.scheduleTask(in: timeout) { [self] in
            if !extend(on: channel, timeout: timeout, past: generation) {
                channel.close(promise: nil)
            }
        }
    }

    private func extend(on channel: Channel, timeout: TimeAmount, past generation: Int) -> Bool {
        state.withLock { current in
            current.timer = nil
            guard current.activity != generation else { return false }
            current.timer = schedule(on: channel, timeout: timeout, since: current.activity)
            return true
        }
    }
}

/// 一条连接一个实例，只在事件循环线程上被调用；只有收尾那一步会跳到 Task 里。
private final class ConnectionHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart

    private let routes: RouteTable
    private let options: HTTPServer.Options
    private let idle = IdleWatchdog()
    private var head: HTTPRequestHead?
    private var body = Data()
    private var incoming: FileHandle?
    private var incomingURL: URL?
    private var receivedBytes: Int64 = 0
    private var discardedBytes: Int64 = 0
    private var failure: (any HTTPRejection)?
    private var finished = false
    private var rejected = false

    init(routes: RouteTable, options: HTTPServer.Options) {
        self.routes = routes
        self.options = options
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !rejected else { return }
        switch unwrapInboundIn(data) {
        case .head(let newHead):
            begin(newHead, on: context.channel)

        case .body(let buffer):
            idle.noteActivity()
            let count = Int64(buffer.readableBytes)
            guard head != nil, failure == nil else {
                discard(count, on: context.channel)
                return
            }
            let chunk = Data(buffer.readableBytesView)
            if let incoming {
                do {
                    try incoming.write(contentsOf: chunk)
                } catch {
                    fail(routes.failures.internalError("保存上传文件失败"))
                    return
                }
                receivedBytes += count
                if receivedBytes > options.maxFileBytes { fail(routes.failures.tooLarge) }
            } else {
                body.append(chunk)
                if body.count > options.maxTextBytes { fail(routes.failures.tooLarge) }
            }

        case .end:
            idle.cancel()
            if let head { finish(context.channel, head: head) }
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        idle.cancel()
        if let incoming { try? incoming.close() }
        if let incomingURL { try? FileManager.default.removeItem(at: incomingURL) }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        idle.cancel()
        context.close(promise: nil)
    }

    private func begin(_ newHead: HTTPRequestHead, on channel: Channel) {
        head = newHead
        finished = false
        failure = nil
        receivedBytes = 0
        discardedBytes = 0
        body.removeAll(keepingCapacity: true)
        // 复用连接时上一次上传的句柄已经关了，不清掉的话下一个带请求体的请求会往里写
        incoming = nil
        incomingURL = nil
        // 来源不在准入网段：不读请求体，回 403 就关连接
        let network = options.admission()
        guard let host = Self.remoteHost(channel.remoteAddress), network.admits(host) else {
            reject(on: channel, error: network.rejection)
            return
        }
        // 上传在请求头阶段验令牌：不过就回 401，请求体照收但丢弃，一个字节都不落盘
        if let route = routes.match(method: newHead.method.rawValue, path: Self.path(of: newHead.uri)), route.body == .upload {
            let token = HTTPRequest.bearerToken(in: Self.headers(newHead.headers))
            if options.bearer.accepts(token) {
                beginUpload()
            } else {
                fail(routes.failures.unauthorized)
            }
        }
        idle.restart(on: channel, timeout: options.idleTimeout)
    }

    private func beginUpload() {
        let url = options.incomingDirectory.appending(path: UUID().uuidString + ".part")
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else {
            fail(routes.failures.internalError("无法创建临时文件"))
            return
        }
        incoming = handle
        incomingURL = url
    }

    /// 记下第一个错误，剩下的请求体照收但不处理，收完再回错误响应
    private func fail(_ error: any HTTPRejection) {
        if failure == nil { failure = error }
    }

    private func discard(_ count: Int64, on channel: Channel) {
        discardedBytes += count
        if discardedBytes > options.discardLimit {
            reject(on: channel, error: failure ?? routes.failures.badRequest("请求体过大"))
        }
    }

    /// 回错误响应并关连接
    private func reject(on channel: Channel, error: any HTTPRejection) {
        rejected = true
        finished = true
        idle.cancel()
        if let incoming { try? incoming.close() }
        if let incomingURL { try? FileManager.default.removeItem(at: incomingURL) }
        var response = HTTPResponse.error(error)
        response.headers["connection"] = "close"
        Self.write(response, version: head?.version ?? .http1_1, on: channel) { channel.close(promise: nil) }
    }

    private func finish(_ channel: Channel, head: HTTPRequestHead) {
        guard !finished else { return }
        finished = true
        var request = HTTPRequest(method: head.method.rawValue, path: Self.path(of: head.uri), headers: Self.headers(head.headers))
        request.remoteHost = Self.remoteHost(channel.remoteAddress)
        var temporaryURL: URL?
        if let incoming {
            try? incoming.close()
            temporaryURL = incomingURL
            request.uploadURL = temporaryURL
        } else {
            request.body = body
        }
        let routes = routes
        let options = options
        let failure = failure
        let version = head.version
        Task {
            let response: HTTPResponse
            if let failure {
                response = .error(failure)
            } else {
                response = await routes.handle(request, admission: options.admission())
            }
            // 接收方正常收尾会自己把文件挪走；没挪走的（被拒、出错）在这里清掉
            if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
            // Channel 的写是线程安全的：任何线程都能提交，由事件循环按序发出
            Self.write(response, version: version, on: channel, completion: nil)
        }
    }

    private static func write(_ response: HTTPResponse, version: HTTPVersion, on channel: Channel, completion: (@Sendable () -> Void)?) {
        channel.write(HTTPServerResponsePart.head(HTTPResponseHead(
            version: version,
            status: HTTPResponseStatus(statusCode: response.status),
            headers: HTTPHeaders(response.headers.map { ($0.key, $0.value) })
        )), promise: nil)
        channel.write(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: response.body))), promise: nil)
        guard let completion else {
            channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
            return
        }
        let flushed = channel.eventLoop.makePromise(of: Void.self)
        channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: flushed)
        flushed.futureResult.whenComplete { _ in completion() }
    }

    private static func path(of uri: String) -> String {
        uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? uri
    }

    private static func headers(_ raw: HTTPHeaders) -> [String: String] {
        var result: [String: String] = [:]
        for (name, value) in raw {
            let key = name.lowercased()
            if result[key] == nil { result[key] = value }
        }
        return result
    }

    private static func remoteHost(_ address: SocketAddress?) -> String? {
        switch address {
        case .v4(let address): address.host
        case .v6(let address): address.host
        default: nil
        }
    }
}
