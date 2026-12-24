import Foundation

/// 连接层的路由表（SPEC §4）：业务把自己的端点登记进来，服务器收请求体和分派都只看这张表。
/// 它不认识消息，只认识请求、来源和处理器
public struct RouteTable: Sendable {
    /// 请求体的收法。服务器在请求头阶段就按它决定怎么收
    public enum BodyShape: Sendable, Hashable {
        /// 没有请求体
        case empty
        /// 整个读进内存，超过上限回 413
        case small
        /// 边到边写进临时文件，超过上限回 413
        case upload
    }

    public struct Route: Sendable {
        public let method: String
        public let path: String
        public let requiresToken: Bool
        public let body: BodyShape
        let handler: Handler
    }

    /// 处理器拿到的一定是过了关的请求：来源放行了，要令牌的验过令牌
    public typealias Handler = @Sendable (HTTPRequest, RemoteHost) async throws -> HTTPResponse

    /// 分派前验令牌用的。请求头阶段那一次由服务器自己验
    let authorize: @Sendable (String) async -> Bool
    /// 连接层自己会回的那几种拒绝，由业务给
    let failures: HTTPRejections
    public private(set) var routes: [Route] = []

    public init(authorize: @escaping @Sendable (String) async -> Bool, failures: HTTPRejections) {
        self.authorize = authorize
        self.failures = failures
    }

    /// 登记一条路由。同一个方法加路径登记了多次，后登记的盖掉先登记的
    public mutating func route(
        _ method: String,
        _ path: String,
        requiresToken: Bool = true,
        body: BodyShape = .empty,
        handler: @escaping Handler
    ) {
        routes.removeAll { $0.method == method && $0.path == path }
        routes.append(Route(method: method, path: path, requiresToken: requiresToken, body: body, handler: handler))
    }

    /// 这个请求打到了哪条路由。方法或路径对不上是 nil，服务器按它的请求体形状决定怎么收
    public func match(method: String, path: String) -> Route? {
        routes.first { $0.method == method && $0.path == path }
    }

    /// 分派（SPEC §3.2、§3.5）：准入、令牌、分派、把拒绝翻成响应，都只在这里做一次
    public func handle(_ request: HTTPRequest, admission: any Admission) async -> HTTPResponse {
        guard let host = request.remoteHost, admission.admits(host) else {
            return .error(admission.rejection)
        }
        let remote = RemoteHost(
            address: host,
            senderToken: request.headers["x-remotesync-from"].map(Tokens.normalize),
            reportedAddresses: request.headers["x-remotesync-addresses"]?.split(separator: ",").map(String.init)
        )
        guard let route = match(method: request.method, path: request.path) else { return .error(failures.notFound) }
        do {
            if route.requiresToken {
                guard let token = request.bearerToken, await authorize(token) else { throw failures.unauthorized }
            }
            return try await route.handler(request, remote)
        } catch let rejection as any HTTPRejection {
            return .error(rejection)
        } catch {
            return .error(failures.internalError("处理请求时出错"))
        }
    }
}
