import Foundation

/// 谁能连进来（SPEC §3.1）。接收端在请求头阶段问它，换了连接方式立刻按新的判。
/// 不放行时回的拒绝由这种网自己带着，那句话是业务的，从构造参数传进来
public protocol Admission: Sendable {
    func admits(_ address: String) -> Bool
    /// 不放行时回给对方的 403
    var rejection: any HTTPRejection { get }
}

/// Tailscale 网络：放行 `100.64.0.0/10` 和 `fd7a:115c:a1e0::/48`
public struct TailscaleNetwork: Admission {
    public var rejection: any HTTPRejection

    public init(rejection: any HTTPRejection) {
        self.rejection = rejection
    }

    public func admits(_ address: String) -> Bool {
        NetPolicy.isAllowed(address, trusted: NetPolicy.isTailscale)
    }
}

/// 飞连网络：放行 IPv4 私网。飞连分给设备的地址取在公司自己选的私网网段里（SPEC §3.1）
public struct FeilianNetwork: Admission {
    public var rejection: any HTTPRejection

    public init(rejection: any HTTPRejection) {
        self.rejection = rejection
    }

    public func admits(_ address: String) -> Bool {
        NetPolicy.isAllowed(address, trusted: NetPolicy.isPrivate)
    }
}
