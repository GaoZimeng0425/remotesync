import Foundation
import RemoteLinkCore
import RemoteLinkHost

/// 让两台设备互通的三种网（SPEC §2）。网段和本机地址怎么认在 remote-link 里，加一种网在这里加一项
public enum LinkKind: CaseIterable, Sendable, Hashable {
    case tailscale
    case feilian
    case lan

    public var title: String {
        switch self {
        case .tailscale: "Tailscale"
        case .feilian: "飞连"
        case .lan: "局域网"
        }
    }

    var network: any LinkNetwork {
        switch self {
        case .tailscale: TailscaleNetwork()
        case .feilian: PrivateTunnelNetwork()
        case .lan: LocalAreaNetwork()
        }
    }
}

/// 这台设备在一种网上的地址
public struct OwnAddress: Hashable, Sendable {
    public let kind: LinkKind
    public let address: String

    public init(kind: LinkKind, address: String) {
        self.kind = kind
        self.address = address
    }
}

public extension LocalInterfaces {
    /// 一种网一个，只列此刻连着的，Tailscale 在前（SPEC §3.6）
    var ownAddresses: [OwnAddress] {
        LinkKind.allCases.compactMap { kind in
            kind.network.address(on: self).map { OwnAddress(kind: kind, address: $0.description) }
        }
    }
}

public extension NetworkAdmission {
    /// RemoteSync 的准入（SPEC §3.1）：三种网都放行
    static let anyLink = NetworkAdmission(
        policies: LinkKind.allCases.map(\.network),
        rejection: ProtocolError.forbiddenNetwork("只接受来自 Tailscale、飞连或局域网的连接")
    )
}

/// 这台设备此刻连着哪些网，和由此能确切知道的事（SPEC §4「链路」）。和 Android 的 NetworkLink.kt 同名同义；
/// Android 读不到 tailscale status，没有诊断的那两步和在线状态
public struct NetworkLink: Sendable {
    /// 现读本机的 tailscale status，读起来贵。读的过程出错就抛
    let read: @Sendable () async throws -> TailscaleStatus?
    /// 上一次读到的 tailscale status，应用每 30 秒和回到前台时更新
    let lastKnown: @MainActor () -> TailscaleStatus?
    /// 读本机的网卡
    let interfaces: @Sendable () -> LocalInterfaces
    /// 打招呼上一轮每台对端通没通（SPEC §5.5）
    let lastRound: @MainActor () -> [UUID: PeerPresence]

    /// 默认真读系统，测试里传定死的
    public init(
        read: @escaping @Sendable () async throws -> TailscaleStatus? = { try await TailscaleStatus.current() },
        lastKnown: @escaping @MainActor () -> TailscaleStatus? = { nil },
        interfaces: @escaping @Sendable () -> LocalInterfaces = { SystemInterfaces().read() },
        lastRound: @escaping @MainActor () -> [UUID: PeerPresence] = { [:] }
    ) {
        self.read = read
        self.lastKnown = lastKnown
        self.interfaces = interfaces
        self.lastRound = lastRound
    }

    public var ownAddresses: [OwnAddress] { interfaces().ownAddresses }

    /// 连不上 [hosts] 时能确切知道的原因（SPEC §5.1）。分不清是 nil，调用方照旧说连不上和超时，不猜
    public func trouble(reaching hosts: [String]) async -> String? {
        let own = Set(ownAddresses.map(\.kind))
        guard !own.isEmpty else { return FailureText.offline }
        let channels = hosts.map { PeerChannel.of($0) }
        guard let channel = channels.first ?? nil, channels.allSatisfy({ $0 == channel }) else { return nil }
        switch channel {
        case .privateNetwork:
            return own == [.tailscale] ? FailureText.noPrivateNetwork : nil
        case .tailscale:
            let status = try? await read()
            if let local = FailureText.localTrouble(backendState: status?.backendState) { return local }
            guard let status else { return own.contains(.tailscale) ? nil : FailureText.noTailscale }
            guard let device = hosts.lazy.compactMap({ status.device(forHost: $0) }).first, !device.online else { return nil }
            return "对方设备在 Tailscale 上不在线\(Formatters.lastSeen(device.lastSeen))。请在对方设备打开 Tailscale 后重试"
        }
    }

    /// 对端此刻在不在线（SPEC §5.5）：Tailscale 说在线就是在线，其余看打招呼的上一轮
    @MainActor public func presence(of peer: Peer) -> PeerPresence {
        let known = lastKnown()?.presence(forHost: peer.host, addresses: peer.addresses) ?? .unknown
        if case .online = known { return known }
        let round = lastRound()[peer.id] ?? .unknown
        if case .reachable = round { return round }
        return known == .unknown ? round : known
    }

    /// 此刻走的是哪种网：在线的按实际走通的那种，其余按记下的地址
    @MainActor public func channel(of peer: Peer) -> PeerChannel? {
        switch presence(of: peer) {
        case .online: .tailscale
        case .reachable(let via): via ?? peer.channel
        case .unknown, .offline, .unreachable: peer.channel
        }
    }

    /// Tailscale 说在线的不用每轮都问，省对方的电（SPEC §4.3）
    @MainActor public func needsProbe(_ peer: Peer) -> Bool {
        guard case .online = lastKnown()?.presence(forHost: peer.host, addresses: peer.addresses) else { return true }
        return false
    }

    /// 诊断的前两步（SPEC §5.5「设备连接诊断」）
    public func localSteps(for peer: Peer) async -> [ConnectionDiagnosis.Finding] {
        let own = ownAddresses
        guard !own.isEmpty else {
            return [.init(outcome: .failed, detail: "一种网都没有连上", verdict: FailureText.offline)]
        }
        let connected = "已连上 " + own.map(\.kind.title).joined(separator: "、")
        return [.init(outcome: .ok, detail: connected), await tailscaleStep(for: peer)]
    }

    /// 对端在 Tailscale 上查不查得到。从不算败：别的网可能通，连不连得上由最后一步说了算
    private func tailscaleStep(for peer: Peer) async -> ConnectionDiagnosis.Finding {
        guard let status = try? await read() else {
            return .init(outcome: .skipped, detail: "读不到本机的 Tailscale 状态，没法查")
        }
        if status.backendState == "NeedsLogin" {
            return .init(outcome: .warning, detail: "这台设备的 Tailscale 要重新登录")
        }
        if FailureText.localTrouble(backendState: status.backendState) != nil {
            return .init(outcome: .skipped, detail: "这台设备没有连上 Tailscale")
        }
        let presence = status.presence(forHost: peer.host, addresses: peer.addresses)
        return switch presence {
        case .online: .init(outcome: .ok, detail: presence.description)
        case .offline: .init(outcome: .warning, detail: presence.description)
        case .unknown, .reachable, .unreachable: .init(outcome: .skipped, detail: "本机的 Tailscale 列表里没有这台设备")
        }
    }
}
