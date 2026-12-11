import Foundation

public enum AgentTool: String, CaseIterable, Sendable {
    case listDevices = "list_devices"
    case sendText = "send_text"
    case sendFile = "send_file"
}

public struct ToolDefinition: Encodable, Sendable, Hashable {
    public let name: String
    public let description: String
    public let inputSchema: InputSchema

    public init(name: String, description: String, inputSchema: InputSchema) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }

    public struct InputSchema: Encodable, Sendable, Hashable {
        public let type: String
        public let properties: [String: Property]
        public let required: [String]

        public init(type: String, properties: [String: Property], required: [String]) {
            self.type = type
            self.properties = properties
            self.required = required
        }
    }

    public struct Property: Encodable, Sendable, Hashable {
        public let type: String
        public let description: String

        public init(type: String, description: String) {
            self.type = type
            self.description = description
        }
    }
}

/// tools/call 的 arguments，只取用得着的字段，其余忽略。
/// 值在但不是字符串的字段记下名字：它和「没给」是两种错，分开说 AI 才知道该改哪里。
public struct ToolArguments: Decodable, Sendable, Hashable {
    public enum Field: String, CaseIterable, CodingKey, Sendable, Hashable {
        case device, text, path
    }

    private var strings: [Field: String]
    /// 值在、但不是字符串的字段
    private let nonString: Set<Field>

    public init(device: String? = nil, text: String? = nil, path: String? = nil) {
        strings = [.device: device, .text: text, .path: path].compactMapValues { $0 }
        nonString = []
    }

    public var device: String? { strings[.device] }
    public var text: String? { strings[.text] }
    public var path: String? { strings[.path] }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Field.self)
        var strings: [Field: String] = [:]
        var nonString: Set<Field> = []
        for field in Field.allCases where container.contains(field) {
            if let value = try? container.decode(String.self, forKey: field) {
                strings[field] = value
            } else if !(try container.decodeNil(forKey: field)) {
                nonString.insert(field)
            }
        }
        self.strings = strings
        self.nonString = nonString
    }

    /// 必填的字符串参数，去掉首尾空白。类型不对和没给分开报。
    func string(for field: Field, hint: String) throws -> String {
        if nonString.contains(field) {
            throw AgentFailure(reason: "参数 \(field.rawValue) 要是字符串，收到的不是字符串")
        }
        let value = strings[field]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty else {
            throw AgentFailure(reason: "缺少必填参数 \(field.rawValue)：\(hint)")
        }
        return value
    }
}

/// 参数在这里已经解析、校验过，执行者照着做就行
public enum AgentCommand: Sendable, Hashable {
    case listDevices
    case sendText(device: String?, text: String)
    case sendFile(device: String?, path: String)
}

/// 工具的实际执行者，由界面层在应用进程里提供。返回给 AI 看的文字表示成功。
public protocol AgentBackend: Sendable {
    func run(_ command: AgentCommand) async throws -> String
}

/// 工具没能完成。reason 是给 AI 看的一句话，说清发生了什么、下一步怎么办。
public struct AgentFailure: Error, Sendable {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }
}

private let deviceHint = "目标设备的名字或名字的一部分。只有一台已配对的设备时可以省略"

public extension AgentTool {
    var definition: ToolDefinition {
        switch self {
        case .listDevices:
            ToolDefinition(
                name: rawValue,
                description: "列出已配对的设备。发消息前不确定设备叫什么时先调它。",
                inputSchema: ToolDefinition.InputSchema(type: "object", properties: [:], required: [])
            )
        case .sendText:
            ToolDefinition(
                name: rawValue,
                description: "发一段文字到已配对的设备，等对方收到才返回。",
                inputSchema: ToolDefinition.InputSchema(
                    type: "object",
                    properties: [
                        "text": ToolDefinition.Property(type: "string", description: "要发送的文字，不能为空"),
                        "device": ToolDefinition.Property(type: "string", description: deviceHint),
                    ],
                    required: ["text"]
                )
            )
        case .sendFile:
            ToolDefinition(
                name: rawValue,
                description: "发一个文件到已配对的设备，等对方收完才返回。大文件会慢。",
                inputSchema: ToolDefinition.InputSchema(
                    type: "object",
                    properties: [
                        "path": ToolDefinition.Property(type: "string", description: "文件的绝对路径，不能是文件夹"),
                        "device": ToolDefinition.Property(type: "string", description: deviceHint),
                    ],
                    required: ["path"]
                )
            )
        }
    }

    /// arguments 缺必填字段，或必填字段的类型不对时抛 AgentFailure，reason 说出是哪一个
    func makeCommand(arguments: ToolArguments) throws -> AgentCommand {
        switch self {
        case .listDevices:
            return .listDevices
        case .sendText:
            return .sendText(device: arguments.device, text: try arguments.string(for: .text, hint: "要发送的文字"))
        case .sendFile:
            return .sendFile(device: arguments.device, path: try arguments.string(for: .path, hint: "文件的绝对路径"))
        }
    }
}

public enum DevicePick: Equatable, Sendable {
    case matched(Peer)
    case nonePaired
    case notFound(candidates: [String])
    case ambiguous(candidates: [String])
}

public enum DevicePicker {
    /// 名字完全相等的优先于包含它的，否则查「Mac」永远轮不到正好叫 Mac 的那台。
    /// 本机别名和对端报的名字都对得上（SPEC §5.5「设备改名」）。对不上的时候候选列全部显示名，AI 拿到就能直接改参数重试。
    public static func pick(_ query: String?, among peers: [Peer]) -> DevicePick {
        let names = peers.map(\.displayName)
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !peers.isEmpty else { return .nonePaired }
        guard !trimmed.isEmpty else {
            if peers.count == 1 { return .matched(peers[0]) }
            return .ambiguous(candidates: names)
        }
        let needle = trimmed.lowercased()
        let exact = peers.filter { $0.name.lowercased() == needle || $0.displayName.lowercased() == needle }
        if exact.count == 1 { return .matched(exact[0]) }
        if !exact.isEmpty { return .ambiguous(candidates: exact.map(\.displayName)) }
        let partial = peers.filter { $0.name.lowercased().contains(needle) || $0.displayName.lowercased().contains(needle) }
        if partial.count == 1 { return .matched(partial[0]) }
        if partial.isEmpty { return .notFound(candidates: names) }
        return .ambiguous(candidates: partial.map(\.displayName))
    }
}
