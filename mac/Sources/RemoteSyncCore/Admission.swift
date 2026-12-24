import RemoteLinkCore

/// 谁能连进来（SPEC §3.1）。接收端在请求头阶段问它，换了连接方式立刻按新的判
public protocol Admission: Sendable {
    func admits(_ address: String) -> Bool
    /// 不放行时回给对方的 403
    var rejection: any HTTPRejection { get }
}

/// 一种网的准入：放行哪些来源由 remote-link 里的网说了算，不放行时回的那句话是业务的，从构造参数传进来
public struct NetworkAdmission: Admission {
    public let rejection: any HTTPRejection
    private let policy: any SourcePolicy

    public init(policy: any SourcePolicy, rejection: any HTTPRejection) {
        self.policy = policy
        self.rejection = rejection
    }

    public func admits(_ address: String) -> Bool {
        NetAddress(address).map(policy.admits) ?? false
    }
}
