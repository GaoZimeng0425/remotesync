import Foundation
import SystemConfiguration

/// 本机网卡上的一张 IPv4 地址
public struct InterfaceAddress: Sendable, Hashable {
    public let name: String
    public let address: String

    public init(name: String, address: String) {
        self.name = name
        self.address = address
    }
}

/// 本机在当前连接方式下用哪个地址见人（SPEC §3.6、§5.5）。纯函数收一张地址表，顺序就是传入的顺序，
/// 读系统的那一步单独一个函数，测试里注入列表
public enum LocalAddresses {
    private static func isTunnel(_ entry: InterfaceAddress) -> Bool { entry.name.hasPrefix("utun") }
    private static func isLoopback(_ entry: InterfaceAddress) -> Bool { entry.name.hasPrefix("lo") }
    private static func isPrivate(_ entry: InterfaceAddress) -> Bool { NetPolicy.isPrivateIPv4(entry.address) }

    /// 隧道网卡上第一个私网 IPv4，飞连分给这台 Mac 的地址
    public static func tunnelPrivate(_ addresses: [InterfaceAddress]) -> String? {
        addresses.first { isTunnel($0) && isPrivate($0) }?.address
    }

    /// 普通网卡上的私网 IPv4：先取当前默认网络那张网卡上的（手机上蜂窝网卡的地址也是私网，
    /// 不能让它排在 Wi-Fi 前面，SPEC §3.6），列表里没有这张网卡或它上面没有私网地址时，
    /// 按传入顺序取第一个
    public static func lanPrivate(_ addresses: [InterfaceAddress], defaultInterface: String? = nil) -> String? {
        if let defaultInterface,
           let onDefault = addresses.first(where: { $0.name == defaultInterface && !isLoopback($0) && isPrivate($0) }) {
            return onDefault.address
        }
        return addresses.first { !isTunnel($0) && !isLoopback($0) && isPrivate($0) }?.address
    }

    /// 对外报的地址：先隧道后局域网，都没有是 nil
    public static func advertised(_ addresses: [InterfaceAddress], defaultInterface: String? = nil) -> String? {
        tunnelPrivate(addresses) ?? lanPrivate(addresses, defaultInterface: defaultInterface)
    }

    /// 任何非回环网卡上有私网 IPv4，飞连这条路就走得通
    public static func hasPrivate(_ addresses: [InterfaceAddress]) -> Bool {
        addresses.contains { !isLoopback($0) && isPrivate($0) }
    }

    /// 这台机器的工具链上 [CChar] 版的 String(cString:) 已弃用，截到 0 再解
    private static func text(_ buffer: [CChar]) -> String {
        let length = buffer.firstIndex(of: 0) ?? buffer.count
        return String(decoding: buffer[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// 正在运行的接口上的 IPv4，顺序按系统给的
    public static func systemAddresses() -> [InterfaceAddress] {
        var result: [InterfaceAddress] = []
        var start: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&start) == 0, let first = start else { return [] }
        defer { freeifaddrs(start) }
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            current = entry.pointee.ifa_next
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0,
                  let socket = entry.pointee.ifa_addr, socket.pointee.sa_family == UInt8(AF_INET)
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(socket, socklen_t(socket.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            result.append(InterfaceAddress(name: String(cString: entry.pointee.ifa_name), address: text(host)))
        }
        return result
    }
}

public extension LocalAddresses {
    /// 当前默认网络那张网卡的名字（SPEC §3.6 的退路要靠它），读不到是 nil。
    /// 单独一个函数，测试里注入
    static func defaultInterfaceName() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "RemoteSync" as CFString, nil, nil),
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let name = value["PrimaryInterface"] as? String
        else { return nil }
        return name
    }
}
