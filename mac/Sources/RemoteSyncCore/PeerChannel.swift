import Foundation

/// 对端记的地址属于哪个渠道（SPEC §5.5「渠道图标」）
public enum PeerChannel: Equatable, Sendable {
    case tailscale
    case feilian

    public var title: String {
        switch self {
        case .tailscale: "Tailscale"
        case .feilian: "飞连"
        }
    }

    /// 按记下的地址判它属于哪个渠道（SPEC §5.5「渠道图标」）。先看 host，再按顺序看它知道的每一个地址
    public static func of(host: String, addresses: [String]?) -> PeerChannel? {
        if let found = of(host) { return found }
        for address in addresses ?? [] {
            if let found = of(address) { return found }
        }
        return nil
    }

    /// 名字以 `.ts.net` 结尾、或者在 Tailscale 网段里是 tailscale，在私网 IPv4 里是 feilian，都不是是 nil
    private static func of(_ raw: String) -> PeerChannel? {
        let name = raw.lowercased()
        if name.hasSuffix(".ts.net") || name.hasSuffix(".ts.net.") { return .tailscale }
        if TailscaleNetwork().contains(raw) { return .tailscale }
        if FeilianNetwork().contains(raw) { return .feilian }
        return nil
    }

    /// 鼠标停在渠道图标上的那一句。对端的渠道和这台 Mac 当前的连接方式对不上时它连不上，要说怎么办
    public func help(mode: ConnectionMode) -> String {
        switch (self, mode) {
        case (.feilian, .feilian): "走飞连：这台设备记的地址是飞连给的私网地址。"
        case (.tailscale, .tailscale): "走 Tailscale：这台设备记的地址在 Tailscale 网络里。"
        case (.feilian, .tailscale): "这台设备记的是飞连的地址，这台 Mac 现在用的是 Tailscale，连不上它。切到飞连，或者重新扫码配对。"
        case (.tailscale, .feilian): "这台设备记的还是 Tailscale 的地址，这台 Mac 现在用的是飞连，连不上它。要重新扫码配对。"
        }
    }
}

public extension Peer {
    /// 按记下的地址判，不按本机当前的连接方式：换了方式以后，还记着旧地址的设备从这里看得出来
    var channel: PeerChannel? { PeerChannel.of(host: host, addresses: addresses) }
}
