import Foundation

public enum MessageDirection: String, Codable, Sendable, Hashable {
    case sent
    case received
}

public enum MessageKind: String, Codable, Sendable, Hashable {
    case text
    case file
}

/// 发送状态。收到的消息恒为 delivered。
/// 进度不在这里：传输进度只活在内存里（见 TransferProgress），否则每来一个字节都要落盘。
public enum DeliveryState: Codable, Sendable, Hashable {
    case queued
    case sending
    case delivered
    case failed(message: String)
}

public struct Message: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var peerID: UUID
    public var direction: MessageDirection
    public var kind: MessageKind
    public var text: String?
    public var fileName: String?
    /// 本机上的文件位置：发出的指原文件，收到的指接收目录里的副本
    public var fileURL: URL?
    public var mimeType: String?
    public var fileSize: Int64?
    /// 发送方创建的时刻，Unix 毫秒
    public var createdAt: Int64
    /// 接收方收到的时刻，Unix 毫秒；只有收到的消息有
    public var receivedAt: Int64?
    public var state: DeliveryState

    public init(
        id: UUID = UUID(),
        peerID: UUID,
        direction: MessageDirection,
        kind: MessageKind,
        text: String? = nil,
        fileName: String? = nil,
        fileURL: URL? = nil,
        mimeType: String? = nil,
        fileSize: Int64? = nil,
        createdAt: Int64 = Time.nowMilliseconds(),
        receivedAt: Int64? = nil,
        state: DeliveryState = .queued
    ) {
        self.id = id
        self.peerID = peerID
        self.direction = direction
        self.kind = kind
        self.text = text
        self.fileName = fileName
        self.fileURL = fileURL
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.createdAt = createdAt
        self.receivedAt = receivedAt
        self.state = direction == .received ? .delivered : state
    }

    public var createdDate: Date { Date(milliseconds: createdAt) }

    public var isImage: Bool { (mimeType ?? "").hasPrefix("image/") }

    public var fileSizeText: String { fileSize.map(Formatters.fileSize) ?? "" }

    /// 一行摘要：文字折成一行，文件只留名字
    public var summary: String {
        switch kind {
        case .text: TextPreview.line(text ?? "")
        case .file: fileName ?? "文件"
        }
    }
}

public struct Peer: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    /// MagicDNS 名或 IP
    public var host: String
    public var port: Int
    public var token: String
    /// 对端的系统，来自 tailscale status（android / macOS / linux …），拿不到时为 nil
    public var platform: String?
    /// 对端已知的 Tailscale IP。收到消息时按来源地址认对端，host 是域名时靠它对上
    public var addresses: [String]?
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: Int,
        token: String,
        platform: String? = nil,
        addresses: [String]? = nil,
        createdAt: Int64 = Time.nowMilliseconds()
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.token = token
        self.platform = platform
        self.addresses = addresses
        self.createdAt = createdAt
    }

    /// 主机名或端口写得非法时是 nil，调用方要当错误处理，不能强解包
    public var baseURL: URL? {
        URL(string: "http://\(Peer.bracketed(host)):\(port)")
    }

    public var addressText: String { "\(host):\(port)" }

    /// IPv6 字面量进 URL 必须带方括号
    public static func bracketed(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains(":"), !trimmed.hasPrefix("[") else { return trimmed }
        return "[\(trimmed)]"
    }
}

/// 用户手填的对方地址，进来之前先过这一关
public enum AddressInput {
    /// nil 表示可用，否则是一句给用户看的原因
    public static func problem(host: String, port: Int) -> String? {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.isEmpty { return "请输入对方设备的地址" }
        guard (1 ... 65_535).contains(port) else { return "端口需在 1 到 65535 之间" }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-.:[]%_"))
        if host.unicodeScalars.contains(where: { !$0.isASCII || !allowed.contains($0) }) {
            return "地址里只能有字母、数字、点、冒号和短横线"
        }
        return nil
    }
}

public struct LocalConfig: Codable, Sendable, Hashable {
    public static let defaultPort = 57_290

    public var deviceName: String
    public var port: Int
    public var token: String

    public init(deviceName: String, port: Int = LocalConfig.defaultPort, token: String = Tokens.generate()) {
        self.deviceName = deviceName
        self.port = port
        self.token = token
    }
}
