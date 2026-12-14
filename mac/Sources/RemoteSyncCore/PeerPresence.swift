import Foundation

/// 对端此刻的链接状态（SPEC §5.5「设备的在线状态」）
public enum PeerPresence: Equatable, Sendable {
    /// 还判断不了：本机的 Tailscale 没在运行、要重新登录，它的列表里没有这台设备，或者飞连方式下还没打过一轮招呼
    case unknown
    case offline(lastSeen: Date?)
    case online(direct: Bool)
    /// 飞连方式下上一轮打招呼回来了。飞连没有直连还是中继可说
    case reachable
    /// 飞连方式下上一轮没回。只说明这一次没回，分不清是对方关了还是路上不通
    case unreachable(lastSeen: Date?)

    /// 鼠标停在状态点上时的那一句
    public var description: String {
        switch self {
        case .unknown: ""
        case .online(direct: true): "在线，直连"
        case .online(direct: false): "在线，走中继"
        case .offline(let lastSeen): "不在线" + Formatters.lastSeen(lastSeen)
        case .reachable: "在线"
        case .unreachable(let lastSeen): "连不上" + Formatters.lastSeen(lastSeen)
        }
    }

    /// nil 是不显示点，真是在线，假是不在线
    public var isOnline: Bool? {
        switch self {
        case .unknown: nil
        case .offline, .unreachable: false
        case .online, .reachable: true
        }
    }
}

public extension TailscaleStatus {
    /// 按对端记的地址找：先看 host，找不到再看它知道的每一个 IP
    func presence(forHost host: String, addresses: [String]?) -> PeerPresence {
        switch backendState {
        case "Running", nil, "":
            break
        default:
            return .unknown
        }
        guard let device = device(forHost: host) ?? (addresses ?? []).compactMap({ device(address: $0) }).first
        else { return .unknown }
        guard device.online else { return .offline(lastSeen: device.lastSeen) }
        return .online(direct: !device.curAddr.isEmpty)
    }
}
