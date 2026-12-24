import Foundation

/// 配对二维码的内容（SPEC §3.6）。只含地址与名称，不含令牌。
public struct PairCode: Sendable, Hashable {
    /// SPEC 规定整行 JSON 不超过 512 字节
    private static let maxBytes = 512

    public var host: String
    public var port: Int
    public var deviceName: String
    /// 这台设备的全部地址，第一个就是 host。只有一个时码里不写
    public var hosts: [String]

    public init(host: String, port: Int, deviceName: String, hosts: [String] = []) {
        self.host = host
        self.port = port
        self.deviceName = deviceName
        self.hosts = hosts
    }

    /// 一行 UTF-8 JSON，字段顺序固定为 app、kind、protocol、host、port、hosts、deviceName
    public var json: String? {
        guard ([host] + hosts).allSatisfy({ AddressInput.problem(host: $0, port: port) == nil }) else { return nil }
        let all = hosts.count > 1 ? "\"hosts\":[" + hosts.map { "\"\($0)\"" }.joined(separator: ",") + "]," : ""
        // host 过了 AddressInput 就只含 ASCII 字母数字与 .:[]%-_，不必转义，可以直接内插
        let prefix = "{\"app\":\"remotesync\",\"kind\":\"pair\",\"protocol\":1,\"host\":\"\(host)\",\"port\":\(port),\(all)\"deviceName\":\""
        // 系统 JSONEncoder 不保证键的输出顺序，字段顺序只能自己拼
        let nameBudget = Self.maxBytes - prefix.utf8.count - 2
        guard nameBudget >= 0 else { return nil }
        var name = deviceName
        var escaped = Self.escaped(name)
        while escaped.utf8.count > nameBudget, !name.isEmpty {
            name = String(name.dropLast())
            escaped = Self.escaped(name)
        }
        return prefix + escaped + "\"}"
    }

    /// JSON 字符串转义：引号、反斜杠与控制字符；中文与斜杠按 SPEC 原样输出
    private static func escaped(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case let control where control.value < 0x20:
                let hex = String(control.value, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}
