import Foundation

public enum NetPolicy {
    public static func isAllowed(host: String) -> Bool {
        guard let address = parse(host) else { return false }
        switch address {
        case .v4(let bytes):
            return isLoopbackV4(bytes) || isTailscaleV4(bytes)
        case .v6(let bytes):
            if let mapped = IPv4.mapped(from: bytes) {
                return isLoopbackV4(mapped) || isTailscaleV4(mapped)
            }
            return isLoopbackV6(bytes) || isTailscaleV6(bytes)
        }
    }

    /// 地址的规范写法，用来比较「是不是同一台设备」：
    /// IPv4-mapped IPv6 还原成 IPv4，IPv6 用系统压缩小写形式，域名只做去空白转小写。
    /// 双栈监听时回环来源会显示成 ::ffff:127.0.0.1，直接比字符串会和 127.0.0.1 对不上。
    public static func canonicalAddress(_ raw: String) -> String {
        guard let address = parse(raw) else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        switch address {
        case .v4(let bytes):
            return dotted(bytes)
        case .v6(let bytes):
            if let v4 = IPv4.mapped(from: bytes) { return dotted(v4) }
            var v6 = in6_addr()
            withUnsafeMutableBytes(of: &v6) { buffer in
                for (index, byte) in bytes.enumerated() { buffer[index] = byte }
            }
            var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            inet_ntop(AF_INET6, &v6, &text, socklen_t(INET6_ADDRSTRLEN))
            let length = text.firstIndex(of: 0) ?? text.count
            return String(decoding: text[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    public static func sameAddress(_ lhs: String, _ rhs: String) -> Bool {
        canonicalAddress(lhs) == canonicalAddress(rhs)
    }

    public static func isIPAddress(_ raw: String) -> Bool {
        parse(raw) != nil
    }

    private static func dotted(_ bytes: [UInt8]) -> String {
        bytes.map(String.init).joined(separator: ".")
    }

    enum Address {
        case v4([UInt8])
        case v6([UInt8])
    }

    enum IPv4 {
        static func mapped(from v6: [UInt8]) -> [UInt8]? {
            guard v6.count == 16, Array(v6[0 ... 9]).allSatisfy({ $0 == 0 }),
                  v6[10] == 0xff, v6[11] == 0xff else { return nil }
            return Array(v6[12 ... 15])
        }
    }

    private static func parse(_ raw: String) -> Address? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("["), text.hasSuffix("]") {
            text = String(text.dropFirst().dropLast())
        }
        if let scope = text.firstIndex(of: "%") {
            text = String(text[..<scope])
        }
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            return .v4(withUnsafeBytes(of: v4) { Array($0) })
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, text, &v6) == 1 {
            return .v6(withUnsafeBytes(of: v6) { Array($0) })
        }
        return nil
    }

    private static func isLoopbackV4(_ v4: [UInt8]) -> Bool { v4[0] == 127 }

    private static func isLoopbackV6(_ v6: [UInt8]) -> Bool { v6[0 ... 14].allSatisfy { $0 == 0 } && v6[15] == 1 }

    /// 100.64.0.0/10
    private static func isTailscaleV4(_ v4: [UInt8]) -> Bool { v4[0] == 100 && (64 ... 127).contains(v4[1]) }

    /// fd7a:115c:a1e0::/48
    private static func isTailscaleV6(_ v6: [UInt8]) -> Bool {
        Array(v6[0 ... 5]) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]
    }
}
