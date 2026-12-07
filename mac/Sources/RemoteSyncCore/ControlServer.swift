import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import Synchronization

/// 应用进程里的回环端点。转发进程把每行 JSON-RPC 以 POST /mcp 交过来，令牌不对一律 401。
/// 没有空闲超时：工具调用可能要等几分钟。
public final class ControlServer: Sendable {
    static let mcpPath = "/mcp"
    static let tokenHeader = "X-RemoteSync-Token"
    static let maxBodyBytes = 1 << 20
    /// 被拒或超限的请求，请求体照收但只计数；丢到这个量就不再等对方收完，和接收服务端同一个数
    static let discardLimit: Int64 = 16 << 20

    private let handleLine: @Sendable (String) async -> String?
    private let bearer: BearerToken
    private let channel: Mutex<Channel?>

    public init(handler: @escaping @Sendable (String) async -> String?, bearer: BearerToken) {
        self.handleLine = handler
        self.bearer = bearer
        channel = Mutex(nil)
    }

    /// 只绑 127.0.0.1，返回实际端口
    public func start() async throws -> Int {
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [handleLine, bearer] channel in
                channel.pipeline.configureHTTPServerPipeline(withPipeliningAssistance: true).flatMapThrowing { _ -> Void in
                    _ = try channel.pipeline.syncOperations.addHandler(ControlHandler(handleLine: handleLine, bearer: bearer))
                }
            }
        let bound = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
        channel.withLock { $0 = bound }
        return bound.localAddress?.port ?? 0
    }

    public func stop() async {
        let current: Channel? = channel.withLock { held in
            defer { held = nil }
            return held
        }
        try? await current?.close().get()
    }
}

/// 一条连接一个实例，只在事件循环线程上被调用；等 handler 那一步跳进 Task，写回靠 channel 的线程安全写。
/// 响应写完之前 NIO 的流水线不让这条连接读下一个请求，所以慢请求期间这些逐请求的状态不会被下一个请求踩掉。
private final class ControlHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart

    /// 请求还没收完就定下的结局。被拒之后请求体一个字节都不留，收完再回错误
    private enum Verdict: Equatable {
        case accepted
        case rejected(HTTPResponseStatus)
    }

    private let handleLine: @Sendable (String) async -> String?
    private let bearer: BearerToken
    private var version = HTTPVersion.http1_1
    private var method = HTTPMethod.GET
    private var path = ""
    private var verdict: Verdict = .accepted
    private var body = Data()
    private var discardedBytes: Int64 = 0
    private var closed = false

    init(handleLine: @escaping @Sendable (String) async -> String?, bearer: BearerToken) {
        self.handleLine = handleLine
        self.bearer = bearer
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !closed else { return }
        switch unwrapInboundIn(data) {
        case .head(let head):
            version = head.version
            method = head.method
            path = Self.path(of: head.uri)
            // 令牌在请求头阶段就判，和接收服务端一个口径：没过的请求，请求体不进内存
            verdict = bearer.accepts(head.headers[ControlServer.tokenHeader].first) ? .accepted : .rejected(.unauthorized)
            body.removeAll(keepingCapacity: true)
            discardedBytes = 0

        case .body(let buffer):
            guard verdict == .accepted else {
                discardedBytes += Int64(buffer.readableBytes)
                if discardedBytes > ControlServer.discardLimit { answerAndClose(context.channel) }
                return
            }
            body.append(Data(buffer.readableBytesView))
            if body.count > ControlServer.maxBodyBytes {
                body.removeAll(keepingCapacity: false)
                verdict = .rejected(.payloadTooLarge)
            }

        case .end:
            finish(context.channel)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }

    private func finish(_ channel: Channel) {
        if case .rejected(let status) = verdict {
            return Self.respond(status, body: nil, version: version, on: channel, keepAlive: true)
        }
        guard method == .POST, path == ControlServer.mcpPath else {
            return Self.respond(.notFound, body: nil, version: version, on: channel, keepAlive: true)
        }
        let line = String(decoding: body, as: UTF8.self)
        let version = version
        let handleLine = handleLine
        Task {
            let reply = await handleLine(line)
            let status: HTTPResponseStatus = reply == nil ? .noContent : .ok
            Self.respond(status, body: reply, version: version, on: channel, keepAlive: true)
        }
    }

    /// 被拒的请求体丢到上限了，不等对方收完：回错误并关连接
    private func answerAndClose(_ channel: Channel) {
        closed = true
        guard case .rejected(let status) = verdict else { return }
        Self.respond(status, body: nil, version: version, on: channel, keepAlive: false)
    }

    private static func path(of uri: String) -> String {
        uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? uri
    }

    private static func respond(_ status: HTTPResponseStatus, body: String?, version: HTTPVersion, on channel: Channel, keepAlive: Bool) {
        var headers = HTTPHeaders()
        if let body {
            headers.add(name: "content-type", value: "application/json; charset=utf-8")
            headers.add(name: "content-length", value: String(body.utf8.count))
        } else if status != .noContent {
            headers.add(name: "content-length", value: "0")
        }
        channel.write(HTTPServerResponsePart.head(HTTPResponseHead(version: version, status: status, headers: headers)), promise: nil)
        if let body {
            channel.write(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(string: body))), promise: nil)
        }
        if keepAlive {
            channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
        } else {
            // 先把响应冲出去再关，客户端才读得到
            let flushed = channel.eventLoop.makePromise(of: Void.self)
            channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: flushed)
            flushed.futureResult.whenComplete { [channel] _ in channel.close(promise: nil) }
        }
    }
}
