import Foundation

public enum Router {
    public static let textLimit = 1 << 20
    public static let infoPath = "/v1/info"
    public static let pairPath = "/v1/pair"
    public static let messagesPath = "/v1/messages"
    public static let filesPath = "/v1/files"
    public static let screenshotsPath = "/v1/screenshots"

    /// Mac 不提供这三个端点，路由不加分支，照未知路径回 404
    public static func screenshotThumbnailPath(id: String) -> String {
        "\(screenshotsPath)/\(id)/thumbnail"
    }

    public static func screenshotFetchPath(id: String) -> String {
        "\(screenshotsPath)/\(id)/fetch"
    }

    public static func handle(
        _ request: HTTPRequest,
        receiver: any Receiving,
        textLimit: Int = Router.textLimit,
        mode: @escaping @Sendable () -> ConnectionMode = { .tailscale }
    ) async -> HTTPResponse {
        // 准入读的是此刻的方式，换了设置立刻生效，不重启接收服务
        let connectionMode = mode()
        guard let host = request.remoteHost, NetPolicy.isAllowed(host: host, mode: connectionMode) else {
            return .error(.forbiddenNetwork(connectionMode))
        }
        let remote = RemoteHost(address: host, senderToken: request.headers["x-remotesync-from"].map(Tokens.normalize))
        do {
            switch (request.method, request.path) {
            case ("GET", Router.infoPath):
                try await checkAuthorization(request, receiver: receiver)
                return .json(try await receiver.info(from: remote))

            case ("POST", Router.pairPath):
                let payload: PairRequest = try decodeBody(request, as: PairRequest.self, limit: textLimit)
                return .json(try await receiver.pair(payload, from: remote))

            case ("POST", Router.messagesPath):
                try await checkAuthorization(request, receiver: receiver)
                let payload: TextPayload = try decodeBody(request, as: TextPayload.self, limit: textLimit)
                return .json(try await receiver.receiveText(payload, from: remote))

            case ("POST", Router.filesPath):
                try await checkAuthorization(request, receiver: receiver)
                guard let temporaryURL = request.uploadURL else {
                    throw ProtocolError.badRequest("缺少文件内容")
                }
                let meta = try FileMeta(headerValue: request.headers["x-remotesync-meta"] ?? "")
                return .json(try await receiver.receiveFile(meta, at: temporaryURL, from: remote))

            default:
                throw ProtocolError.notFound
            }
        } catch let error as ProtocolError {
            return .error(error)
        } catch is DecodingError {
            return .error(.badRequest("内容无法解析"))
        } catch {
            return .error(.internalError("处理请求时出错"))
        }
    }

    private static func checkAuthorization(_ request: HTTPRequest, receiver: any Receiving) async throws {
        guard let token = request.bearerToken else { throw ProtocolError.unauthorized }
        guard await receiver.authorize(token) else { throw ProtocolError.unauthorized }
    }

    private static func decodeBody<T: Decodable>(_ request: HTTPRequest, as type: T.Type, limit: Int) throws -> T {
        guard let body = request.body else { throw ProtocolError.badRequest("缺少请求内容") }
        guard body.count <= limit else { throw ProtocolError.tooLarge }
        return try Wire.decoder.decode(T.self, from: body)
    }
}
