import Foundation

/// 收发 JSON 用的编解码（SPEC §3.3）：键按字母排序，业务的消息也用这一套
public enum JSON {
    public static let contentType = "application/json; charset=utf-8"

    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static var decoder: JSONDecoder {
        JSONDecoder()
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }
}

/// 线上的错误信封（SPEC §3.5）：一个稳定的错误码和一句给对方用户看的话
public struct ErrorResponse: Codable, Sendable, Hashable {
    public var error: String
    public var message: String

    public init(error: String, message: String) {
        self.error = error
        self.message = message
    }
}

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
        let data = (try? JSON.encoder.encode(value)) ?? Data()
        return HTTPResponse(
            status: status,
            headers: ["content-type": JSON.contentType, "content-length": String(data.count)],
            body: data
        )
    }

    public static func error(_ error: any HTTPRejection) -> HTTPResponse {
        .json(ErrorResponse(error: error.code, message: error.message), status: error.status)
    }
}

/// 处理器抛出的、要按状态码回给对方的拒绝（SPEC §3.5）。连接层只认这一个，错误码由业务定义
public protocol HTTPRejection: Error, Sendable {
    var status: Int { get }
    var code: String { get }
    var message: String { get }
}
