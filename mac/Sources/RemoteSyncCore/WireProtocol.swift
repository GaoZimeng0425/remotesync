import Foundation

public struct InfoResponse: Codable, Sendable, Hashable {
    public static let appName = "remotesync"
    public static let protocolVersion = 1

    public var app: String
    public var protocolVersion: Int
    public var deviceName: String
    public var port: Int

    public init(deviceName: String, port: Int) {
        self.app = Self.appName
        self.protocolVersion = Self.protocolVersion
        self.deviceName = deviceName
        self.port = port
    }

    enum CodingKeys: String, CodingKey {
        case app
        case protocolVersion = "protocol"
        case deviceName
        case port
    }
}

public struct PairRequest: Codable, Sendable, Hashable {
    public var deviceName: String
    public var port: Int
    public var token: String

    public init(deviceName: String, port: Int, token: String) {
        self.deviceName = deviceName
        self.port = port
        self.token = token
    }
}

public struct PairResponse: Codable, Sendable, Hashable {
    public var deviceName: String
    public var port: Int
    public var token: String

    public init(deviceName: String, port: Int, token: String) {
        self.deviceName = deviceName
        self.port = port
        self.token = token
    }
}

public struct TextPayload: Codable, Sendable, Hashable {
    public var id: UUID
    public var kind: String
    public var text: String
    public var createdAt: Int64

    public init(id: UUID = UUID(), text: String, createdAt: Int64 = Time.nowMilliseconds()) {
        self.id = id
        self.kind = "text"
        self.text = text
        self.createdAt = createdAt
    }
}

public struct FileMeta: Codable, Sendable, Hashable {
    public static let headerName = "X-RemoteSync-Meta"

    public var id: UUID
    public var kind: String
    public var fileName: String
    public var mimeType: String
    public var fileSize: Int64
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        fileName: String,
        mimeType: String,
        fileSize: Int64,
        createdAt: Int64 = Time.nowMilliseconds()
    ) {
        self.id = id
        self.kind = "file"
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.createdAt = createdAt
    }

    /// 文件名可能含非 ASCII 字符，不能直接进 HTTP 头：整段 JSON 走 base64
    public var headerValue: String {
        (try? Wire.encoder.encode(self)).map { $0.base64EncodedString() } ?? ""
    }

    public init(headerValue: String) throws {
        guard let data = Data(base64Encoded: headerValue) else {
            throw ProtocolError.badRequest("文件信息无法解析")
        }
        self = try Wire.decoder.decode(FileMeta.self, from: data)
        try validate()
    }

    public func validate() throws {
        guard kind == "file" else { throw ProtocolError.badRequest("未知的消息类型") }
        guard !fileName.isEmpty, fileSize >= 0 else { throw ProtocolError.badRequest("文件信息不完整") }
    }
}

public struct Receipt: Codable, Sendable, Hashable {
    public var id: UUID
    public var receivedAt: Int64

    public init(id: UUID, receivedAt: Int64 = Time.nowMilliseconds()) {
        self.id = id
        self.receivedAt = receivedAt
    }
}

public struct ErrorResponse: Codable, Sendable, Hashable {
    public var error: String
    public var message: String

    public init(error: String, message: String) {
        self.error = error
        self.message = message
    }
}

public enum Wire {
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
