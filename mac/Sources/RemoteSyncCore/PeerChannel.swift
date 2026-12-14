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
    var channel: PeerChannel? { NetPolicy.channel(host: host, addresses: addresses) }
}
