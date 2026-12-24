import Darwin
import Dispatch
import RemoteLinkCore

/// 域名换地址。收消息时按来源地址认对端，手填的又是域名时，发起方要把对方的 IP 一起记下
public enum NameLookup {
    /// 系统解析器给出的全部地址，规范形式。IP 字面量不查 DNS
    public static func addresses(of host: String) async throws -> [String] {
        let name = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if NetAddress(name) != nil { return [HostName.canonical(name)] }
        // getaddrinfo 会一直阻塞到有结果。放到 GCD 的队列上，别占着 Swift 并发那几个协作线程
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try lookup(name) })
            }
        }
    }

    private static func lookup(_ name: String) throws -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var found: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(name, nil, &hints, &found)
        defer { if let found { freeaddrinfo(found) } }
        guard status == 0, let first = found else { throw LookupFailure(code: status) }
        var result = Set<String>()
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
                let length = text.firstIndex(of: 0) ?? text.count
                let address = String(decoding: text[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                result.insert(HostName.canonical(address))
            }
            cursor = info.pointee.ai_next
        }
        return result.sorted()
    }
}

private struct LookupFailure: Error {
    let code: Int32
}
