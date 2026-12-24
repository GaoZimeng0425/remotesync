import RemoteLinkCore

/// 谁能连进来（SPEC §3.1）。接收端在请求头阶段问它
public protocol Admission: Sendable {
    func admits(_ address: String) -> Bool
    /// 不放行时回给对方的 403
    var rejection: any HTTPRejection { get }
}

/// 几种网合起来的准入，有一种放行就放行。放行哪些来源由 remote-link 里的网说了算，不放行时回的那句话是业务的，从构造参数传进来
public struct NetworkAdmission: Admission {
    public let rejection: any HTTPRejection
    private let policies: [any SourcePolicy]

    public init(policies: [any SourcePolicy], rejection: any HTTPRejection) {
        self.policies = policies
        self.rejection = rejection
    }

    public func admits(_ address: String) -> Bool {
        guard let source = NetAddress(address) else { return false }
        return policies.contains { $0.admits(source) }
    }
}
