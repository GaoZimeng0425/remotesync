import Foundation

/// 谁能连进来（SPEC §3.1）。接收端在请求头阶段问它，换了连接方式立刻按新的判
public protocol Admission: Sendable {
    func admits(_ address: String) -> Bool
    /// 不放行时回给对方的 403
    var rejection: ProtocolError { get }
}

/// Tailscale 网络：放行 `100.64.0.0/10` 和 `fd7a:115c:a1e0::/48`
public struct TailscaleNetwork: Admission {
    public init() {}

    public func admits(_ address: String) -> Bool {
        NetPolicy.isAllowed(address, trusted: trusts)
    }

    public var rejection: ProtocolError { .forbiddenNetwork("只接受来自 Tailscale 网络的连接") }

    /// 在不在 Tailscale 网段里，回环不算
    func contains(_ raw: String) -> Bool {
        NetPolicy.lies(raw, within: trusts)
    }

    private func trusts(_ address: NetPolicy.Address) -> Bool {
        switch address {
        case .v4(let bytes): NetPolicy.isTailscaleV4(bytes)
        case .v6(let bytes): NetPolicy.isTailscaleV6(bytes)
        }
    }
}

/// 飞连网络：放行 IPv4 私网。飞连分给设备的地址取在公司自己选的私网网段里（SPEC §3.1）
public struct FeilianNetwork: Admission {
    public init() {}

    public func admits(_ address: String) -> Bool {
        NetPolicy.isAllowed(address, trusted: trusts)
    }

    public var rejection: ProtocolError { .forbiddenNetwork("只接受来自飞连或局域网的连接") }

    func contains(_ raw: String) -> Bool {
        NetPolicy.lies(raw, within: trusts)
    }

    /// 纯 IPv6 不是私网，飞连只分 IPv4 地址
    private func trusts(_ address: NetPolicy.Address) -> Bool {
        if case .v4(let bytes) = address { return NetPolicy.isPrivateV4(bytes) }
        return false
    }
}

public extension ConnectionMode {
    /// 这种连接方式下的网。加一种网只要加一个实现 Admission 的类型，在这里登记
    var network: any Admission {
        switch self {
        case .tailscale: TailscaleNetwork()
        case .feilian: FeilianNetwork()
        }
    }
}
