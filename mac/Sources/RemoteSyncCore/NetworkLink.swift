import Foundation

/// 这台设备在当前这种网上的情况。两种网各管各的，调用方只问它，不按连接方式分叉（SPEC §5.1） */
public protocol NetworkLink: Sendable {
    /// 网络名夹在中文句子里的写法：Tailscale 前后带空格，飞连不带 */
    var inlineName: String { get }

    /// 连不上 [host] 时能确切知道的原因：本机这种网没连上，或者对端在这种网络上确切不在线。
    /// 分不清是 nil，调用方照旧说连不上和超时，不猜 */
    func trouble(reaching host: String?) async -> String?

    /// 诊断的前两步（SPEC §5.5「设备连接诊断」）：本机在这种网络上连没连上，对端在这种网络上查不查得到。
    /// Tailscale 的状态只读一次，所以两步一起给 */
    func localSteps(for peer: Peer) async -> [ConnectionDiagnosis.Finding]
}

/// Tailscale 的链路。能确切知道的事都来自本机的 tailscale status */
public struct TailscaleLink: NetworkLink {
    /// 读本机的 tailscale status。读的过程出错就抛；测试里传定死的 */
    let read: @Sendable () async throws -> TailscaleStatus?

    public init(read: @escaping @Sendable () async throws -> TailscaleStatus? = { try await TailscaleStatus.current() }) {
        self.read = read
    }

    public var inlineName: String { " Tailscale " }

    public func trouble(reaching host: String?) async -> String? {
        guard let status = try? await read() else { return nil }
        if let local = FailureText.localTrouble(backendState: status.backendState) { return local }
        guard let host, let device = status.device(forHost: host), !device.online else { return nil }
        return "对方设备在 Tailscale 上不在线\(Formatters.lastSeen(device.lastSeen))。请在对方设备打开 Tailscale 后重试"
    }

    public func localSteps(for peer: Peer) async -> [ConnectionDiagnosis.Finding] {
        let status: TailscaleStatus?
        do {
            status = try await read()
        } catch {
            // 读不出来不算败：后面两步不靠它，照样查得下去
            return [
                .init(outcome: .warning, detail: "读不到本机的 Tailscale 状态"),
                .init(outcome: .skipped, detail: "读不到本机的 Tailscale 状态，没法查"),
            ]
        }
        if let trouble = FailureText.localTrouble(backendState: status?.backendState) {
            return [.init(outcome: .failed, detail: status?.backendState == "NeedsLogin" ? "要重新登录" : "没有连上", verdict: trouble)]
        }
        guard let status else {
            return [.init(outcome: .ok, detail: "已连上"), .init(outcome: .skipped, detail: "读不到本机的 Tailscale 状态，没法查")]
        }
        let presence = status.presence(forHost: peer.host, addresses: peer.addresses)
        // 不在线只是提醒：Tailscale 把几分钟没动静的设备也记成不在线，连不连得上由最后一步说了算
        let peerStep: ConnectionDiagnosis.Finding
        switch presence {
        case .unknown: peerStep = .init(outcome: .skipped, detail: "本机的 Tailscale 列表里没有这台设备")
        case .online: peerStep = .init(outcome: .ok, detail: presence.description)
        case .offline: peerStep = .init(outcome: .warning, detail: presence.description)
        // 这两种只有飞连的打招呼给得出，这一步读的是 Tailscale，到不了这里
        case .reachable, .unreachable: peerStep = .init(outcome: .skipped, detail: presence.description)
        }
        return [.init(outcome: .ok, detail: "已连上"), peerStep]
    }
}

/// 飞连的链路。读不到飞连自己的状态，只知道本机网卡上有没有私网地址 */
public struct FeilianLink: NetworkLink {
    let addresses: @Sendable () async -> [InterfaceAddress]

    public init(addresses: @escaping @Sendable () async -> [InterfaceAddress] = { LocalAddresses.systemAddresses() }) {
        self.addresses = addresses
    }

    public var inlineName: String { "飞连" }

    public func trouble(reaching host: String?) async -> String? {
        await hasPrivateAddress() ? nil : FailureText.feilianNotConnected
    }

    public func localSteps(for peer: Peer) async -> [ConnectionDiagnosis.Finding] {
        guard await hasPrivateAddress() else {
            return [.init(outcome: .failed, detail: "没有连上", verdict: FailureText.feilianNotConnected)]
        }
        return [.init(outcome: .ok, detail: "已连上"), .init(outcome: .skipped, detail: "飞连上查不到对方在不在线")]
    }

    /// 一张私网地址都没有，就是没连上飞连 */
    private func hasPrivateAddress() async -> Bool { LocalAddresses.hasPrivate(await addresses()) }
}

public extension ConnectionMode {
    /// 这种连接方式下的链路。[tailscale] 读本机的 Tailscale 状态，[addresses] 读本机网卡；默认真读系统，测试里传定死的 */
    func link(
        tailscale: @escaping @Sendable () async throws -> TailscaleStatus? = { try await TailscaleStatus.current() },
        addresses: @escaping @Sendable () async -> [InterfaceAddress] = { LocalAddresses.systemAddresses() }
    ) -> any NetworkLink {
        switch self {
        case .tailscale: TailscaleLink(read: tailscale)
        case .feilian: FeilianLink(addresses: addresses)
        }
    }
}
