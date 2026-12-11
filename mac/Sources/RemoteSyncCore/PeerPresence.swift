import Foundation

/// 对端此刻在 Tailscale 上的状态（SPEC §5.5「设备的在线状态」）
public enum PeerPresence: Equatable {
    /// 本机的 Tailscale 没在运行、要重新登录，或者它的列表里没有这台设备
    case unknown
    case offline(lastSeen: Date?)
    case online(direct: Bool)

    /// 鼠标停在状态点上时的那一句
    public var description: String {
        switch self {
        case .unknown: ""
        case .online(direct: true): "在线，直连"
        case .online(direct: false): "在线，走中继"
        case .offline(let lastSeen): "不在线" + Formatters.lastSeen(lastSeen)
        }
    }

    /// nil 是不显示点，真是在线，假是不在线
    public var isOnline: Bool? {
        switch self {
        case .unknown: nil
        case .offline: false
        case .online: true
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
