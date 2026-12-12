import Foundation

public struct RemoteHost: Sendable, Hashable {
    public var address: String
    /// 请求头 `X-RemoteSync-From`，发送方自己的令牌；没带是 nil（SPEC §3.1）
    public var senderToken: String?

    public init(address: String, senderToken: String? = nil) {
        self.address = address
        self.senderToken = senderToken
    }
}

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    /// 头名统一小写
    public var headers: [String: String]
    public var body: Data?
    public var uploadURL: URL?
    public var remoteHost: String?

    public init(
        method: String,
        path: String,
        headers: [String: String],
        body: Data? = nil,
        uploadURL: URL? = nil,
        remoteHost: String? = nil
    ) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
        self.uploadURL = uploadURL
        self.remoteHost = remoteHost
    }

    public var bearerToken: String? {
        Self.bearerToken(in: headers)
    }

    public static func bearerToken(in headers: [String: String]) -> String? {
        guard let value = headers["authorization"], value.lowercased().hasPrefix("bearer ") else { return nil }
        return String(value.dropFirst(7)).trimmingCharacters(in: .whitespaces)
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
        let data = (try? Wire.encoder.encode(value)) ?? Data()
        return HTTPResponse(
            status: status,
            headers: ["content-type": Wire.contentType, "content-length": String(data.count)],
            body: data
        )
    }

    public static func error(_ error: ProtocolError) -> HTTPResponse {
        .json(ErrorResponse(error: error.code, message: error.message), status: error.status)
    }
}

public protocol Receiving: Sendable {
    /// 除了验令牌，还要认对端（SPEC §3.1）：说不出自己是谁的，不告诉它这台设备在听
    func info(from remote: RemoteHost) async throws -> InfoResponse
    func authorize(_ token: String) async -> Bool
    func pair(_ request: PairRequest, from remote: RemoteHost) async throws -> PairResponse
    func receiveText(_ payload: TextPayload, from remote: RemoteHost) async throws -> Receipt
    func receiveFile(_ meta: FileMeta, at temporaryURL: URL, from remote: RemoteHost) async throws -> Receipt
}
