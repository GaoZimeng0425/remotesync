import Foundation

/// 请求里可以是数字或字符串；响应里还可能是 null（解析错误时不知道 id）
public enum JSONRPCID: Hashable, Sendable, Codable {
    case number(Double)
    case string(String)
    case null
}

public extension JSONRPCID {
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "id 只能是数字、字符串或 null")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

private struct CallParams: Decodable {
    var name: String?
    var arguments: ToolArguments?

    /// params 形状不对按「没有 name」处理，让 tools/call 走统一的 -32602
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        arguments = try? container.decodeIfPresent(ToolArguments.self, forKey: .arguments)
    }

    enum CodingKeys: String, CodingKey {
        case name
        case arguments
    }
}

private struct Envelope: Decodable {
    var method: String?
    var id: JSONRPCID?
    var params: CallParams?

    init(method: String?, id: JSONRPCID?, params: CallParams?) {
        self.method = method
        self.id = id
        self.params = params
    }
}

private struct BareEnvelope: Decodable {
    var method: String?
    var id: JSONRPCID?
}

private struct EmptyObject: Encodable, Sendable {
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode([String: String]())
    }
}

private struct Capabilities: Encodable, Sendable {
    let tools = EmptyObject()
}

private struct ServerInfo: Encodable, Sendable {
    let name: String
    let version: String
}

private struct InitializeResult: Encodable, Sendable {
    let protocolVersion: String
    let capabilities: Capabilities
    let serverInfo: ServerInfo
    let instructions: String
}

private struct ToolList: Encodable, Sendable {
    let tools: [ToolDefinition]
}

private struct ToolCallResult: Encodable, Sendable {
    let content: [Content]
    let isError: Bool

    struct Content: Encodable, Sendable {
        let type: String
        let text: String
    }
}

private struct RPCError: Encodable, Sendable {
    let code: Int
    let message: String
}

private struct RPCResult<Result: Encodable & Sendable>: Encodable, Sendable {
    let jsonrpc = "2.0"
    let id: JSONRPCID
    let result: Result
}

private struct RPCFailure: Encodable, Sendable {
    let jsonrpc = "2.0"
    let id: JSONRPCID
    let error: RPCError
}

/// JSON-RPC 与 MCP 的线格式，无状态：应用进程与转发进程共用。
/// 不实现 server/discover：ZCode 探测到方法不存在会回退到 initialize 握手。
public struct AgentServer: Sendable {
    public static let protocolVersion = "2025-11-25"
    public static let serverName = "remotesync"

    /// 给 AI 读的一行说明，随 initialize 回去
    public static let instructions =
        "通过 RemoteSync 把文字或文件发到已配对的设备。不知道设备叫什么时先调 list_devices。" +
        "device 写设备名或名字的一部分，只有一台设备时可以省略。" +
        "send_text 和 send_file 要等对方收到才返回，大文件会慢。"

    public static let appNotRunningText = "RemoteSync 没有运行。发消息由 RemoteSync 应用完成，请先打开 RemoteSync 再重试。"

    /// nil 是转发进程的「不可用」实例：应用不在，工具调用如实回报
    private let backend: (any AgentBackend)?
    private let version: String

    public init(backend: (any AgentBackend)?, version: String) {
        self.backend = backend
        self.version = version
    }

    /// 处理一行 JSON-RPC，返回要写回的一行；通知返回 nil
    public func handle(line: String) async -> String? {
        let data = Data(line.utf8)
        // 规范把「不是合法 JSON」(-32700) 和「是合法 JSON 但不是请求」(-32600) 分成两种错
        guard (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else {
            return Self.failure(id: .null, code: -32_700, message: "Parse error")
        }
        // params 形状不对只影响 tools/call 的判定，不该把整条消息判成无效请求
        let envelope = (try? Wire.decoder.decode(Envelope.self, from: data))
            ?? (try? Wire.decoder.decode(BareEnvelope.self, from: data))
                .map { Envelope(method: $0.method, id: $0.id, params: nil) }
        guard let envelope else {
            return Self.failure(id: .null, code: -32_600, message: "Invalid Request")
        }
        guard let method = envelope.method else {
            return Self.failure(id: envelope.id ?? .null, code: -32_600, message: "Invalid Request: 缺少 method")
        }
        // 没有 id 的是通知：initialized、cancelled、不认识的都不回
        guard let id = envelope.id else { return nil }
        switch method {
        case "initialize":
            return Self.success(id: id, result: InitializeResult(
                protocolVersion: Self.protocolVersion,
                capabilities: Capabilities(),
                serverInfo: ServerInfo(name: Self.serverName, version: version),
                instructions: Self.instructions
            ))
        case "ping":
            return Self.success(id: id, result: EmptyObject())
        case "tools/list":
            return Self.success(id: id, result: ToolList(tools: AgentTool.allCases.map(\.definition).sorted(by: { $0.name < $1.name })))
        case "tools/call":
            return await call(id: id, params: envelope.params)
        default:
            return Self.failure(id: id, code: -32_601, message: "Method not found")
        }
    }

    private func call(id: JSONRPCID, params: CallParams?) async -> String {
        guard let name = params?.name else {
            return Self.failure(id: id, code: -32_602, message: "Invalid params: 缺少 name")
        }
        guard let tool = AgentTool(rawValue: name) else {
            return Self.failure(id: id, code: -32_602, message: "Invalid params: 未知的工具 \(name)")
        }
        let command: AgentCommand
        do {
            command = try tool.makeCommand(arguments: params?.arguments ?? ToolArguments())
        } catch {
            let reason = (error as? AgentFailure)?.reason ?? error.localizedDescription
            return Self.failure(id: id, code: -32_602, message: "Invalid params: \(reason)")
        }
        guard let backend else {
            return Self.success(id: id, result: Self.unavailable())
        }
        do {
            let text = try await backend.run(command)
            return Self.success(id: id, result: ToolCallResult(content: [ToolCallResult.Content(type: "text", text: text)], isError: false))
        } catch let failure as AgentFailure {
            return Self.success(id: id, result: ToolCallResult(content: [ToolCallResult.Content(type: "text", text: failure.reason)], isError: true))
        } catch {
            return Self.success(id: id, result: ToolCallResult(content: [ToolCallResult.Content(type: "text", text: "工具执行失败：\(error.localizedDescription)")], isError: true))
        }
    }

    private static func unavailable() -> ToolCallResult {
        ToolCallResult(content: [ToolCallResult.Content(type: "text", text: appNotRunningText)], isError: true)
    }

    private static func success<Result: Encodable & Sendable>(id: JSONRPCID, result: Result) -> String {
        Self.encode(RPCResult(id: id, result: result))
    }

    private static func failure(id: JSONRPCID, code: Int, message: String) -> String {
        Self.encode(RPCFailure(id: id, error: RPCError(code: code, message: message)))
    }

    private static func encode(_ value: some Encodable) -> String {
        guard let data = try? Wire.encode(value) else {
            return #"{"id":null,"jsonrpc":"2.0","error":{"code":-32603,"message":"Internal error"}}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
