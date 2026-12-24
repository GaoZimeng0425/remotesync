import Foundation
import RemoteLinkCore

/// 一个地址属于哪个渠道（SPEC §5.5「渠道图标」）
public enum PeerChannel: Equatable, Sendable {
    case tailscale
    /// 飞连和局域网的地址都是私网 IPv4，从地址上分不开
    case privateNetwork

    /// 先看 host，再按顺序看它知道的每一个地址
    public static func of(host: String, addresses: [String]?) -> PeerChannel? {
        ([host] + (addresses ?? [])).lazy.compactMap { of($0) }.first
    }

    /// 名字以 `.ts.net` 结尾、或者在 Tailscale 网段里是 tailscale，私网 IPv4 是 privateNetwork，都不是是 nil
    public static func of(_ raw: String) -> PeerChannel? {
        let name = raw.lowercased()
        if name.hasSuffix(".ts.net") || name.hasSuffix(".ts.net.") { return .tailscale }
        guard let address = NetAddress(raw) else { return nil }
        if [Subnet].tailscale.covers(address) { return .tailscale }
        if [Subnet].privateIPv4.covers(address) { return .privateNetwork }
        return nil
    }

    /// 能走就先走它：Tailscale 自己加密
    var isPreferred: Bool { self == .tailscale }

    /// 不同的局域网里会有同一个地址，不能只凭它认设备
    var isReused: Bool { self == .privateNetwork }

    /// 鼠标停在渠道图标上的那一句
    public var help: String {
        switch self {
        case .tailscale: "走 Tailscale"
        case .privateNetwork: "走飞连或局域网"
        }
    }
}
