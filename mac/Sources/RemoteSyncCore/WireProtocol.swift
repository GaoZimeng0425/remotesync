import Foundation

public struct InfoResponse: Codable, Sendable, Hashable {
    public static let appName = "remotesync"
    public static let protocolVersion = 1

    public var app: String
    public var protocolVersion: Int
    public var deviceName: String
    public var port: Int
    /// 这台设备此刻的全部地址。后加的字段，旧版本不带，是 nil（SPEC §3.3）
    public var addresses: [String]?

    public init(deviceName: String, port: Int, addresses: [String]? = nil) {
        self.app = Self.appName
        self.protocolVersion = Self.protocolVersion
        self.deviceName = deviceName
        self.port = port
        self.addresses = addresses
    }

    enum CodingKeys: String, CodingKey {
        case app
        case protocolVersion = "protocol"
        case deviceName
        case port
        case addresses
    }
}

public struct PairRequest: Codable, Sendable, Hashable {
    public var deviceName: String
    public var port: Int
    public var token: String
    /// 后加的字段，旧版本不带，是 nil
    public var addresses: [String]?

    public init(deviceName: String, port: Int, token: String, addresses: [String]? = nil) {
        self.deviceName = deviceName
        self.port = port
        self.token = token
        self.addresses = addresses
    }
}

public struct PairResponse: Codable, Sendable, Hashable {
    public var deviceName: String
    public var port: Int
    public var token: String
    /// 后加的字段，旧版本不带，是 nil
    public var addresses: [String]?

    public init(deviceName: String, port: Int, token: String, addresses: [String]? = nil) {
        self.deviceName = deviceName
        self.port = port
        self.token = token
        self.addresses = addresses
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
    /// 文件在发送方那边的最后修改时间；0 是读不到（SPEC §3.3）
    public var modifiedAt: Int64

    public init(
        id: UUID = UUID(),
        fileName: String,
        mimeType: String,
        fileSize: Int64,
        createdAt: Int64 = Time.nowMilliseconds(),
        modifiedAt: Int64 = 0
    ) {
        self.id = id
        self.kind = "file"
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, fileName, mimeType, fileSize, createdAt, modifiedAt
    }

    /// 后加的字段，旧版本发的请求里没有它。带了 null 要算解析失败，所以先把它和「键不在」分开
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(String.self, forKey: .kind)
        fileName = try container.decode(String.self, forKey: .fileName)
        mimeType = try container.decode(String.self, forKey: .mimeType)
        fileSize = try container.decode(Int64.self, forKey: .fileSize)
        createdAt = try container.decode(Int64.self, forKey: .createdAt)
        modifiedAt = 0
        if container.contains(.modifiedAt) {
            guard try !container.decodeNil(forKey: .modifiedAt) else {
                throw DecodingError.dataCorruptedError(forKey: .modifiedAt, in: container, debugDescription: "修改时间不是整数")
            }
            modifiedAt = max(0, try container.decode(Int64.self, forKey: .modifiedAt))
        }
    }

    /// 文件名可能含非 ASCII 字符，不能直接进 HTTP 头：整段 JSON 走 base64
    public var headerValue: String {
        (try? Wire.encoder.encode(self)).map { $0.base64EncodedString() } ?? ""
    }

    public init(headerValue: String) throws {
        guard let data = Data(base64Encoded: headerValue) else {
            throw ProtocolError.badRequest("文件信息无法解析")
        }
        do {
            self = try Wire.decoder.decode(FileMeta.self, from: data)
        } catch {
            // 和 Android 说同一句话：它那边解不出文件信息也是这句，路由层的「内容无法解析」是给别的请求体的
            throw ProtocolError.badRequest("文件信息无法解析")
        }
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

/// 对方媒体库里的一张截图（SPEC §3.2 与 §3.4，只有 Android 提供）
public struct Screenshot: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let fileName: String
    public let mimeType: String
    public let fileSize: Int64
    public let createdAt: Int64
    public let width: Int
    public let height: Int

    public init(id: String, fileName: String, mimeType: String, fileSize: Int64, createdAt: Int64, width: Int, height: Int) {
        self.id = id
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.createdAt = createdAt
        self.width = width
        self.height = height
    }

    /// 拍摄时刻，和会话里消息的时间同一个写法
    public var createdDate: Date { Date(milliseconds: createdAt) }
}

public struct ScreenshotPage: Codable, Sendable, Hashable {
    public let items: [Screenshot]

    public init(items: [Screenshot]) {
        self.items = items
    }
}

/// 取回的应答：文件随后按普通的文件消息送达，ID 就是这个
public struct FetchResponse: Codable, Sendable, Hashable {
    public let id: UUID

    public init(id: UUID) {
        self.id = id
    }
}

/// 业务消息用的编解码。和连接层是同一套（SPEC §3.3），这里只是业务这边的叫法
public enum Wire {
    public static let contentType = JSON.contentType

    public static var encoder: JSONEncoder {
        JSON.encoder
    }

    public static var decoder: JSONDecoder {
        JSON.decoder
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try JSON.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSON.decode(type, from: data)
    }
}
