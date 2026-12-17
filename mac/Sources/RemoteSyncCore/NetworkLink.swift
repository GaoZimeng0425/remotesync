import Foundation

/// 这台设备在当前这种网上的情况。两种网各管各的，调用方只问它，不按连接方式分叉（SPEC §3.6、§5.1、§5.5）。
/// 和 Android 的 NetworkLink.kt 同名同义；Android 读不到 tailscale status，没有设备发现、诊断和在线状态
public protocol NetworkLink: Sendable {
    /// 网络名夹在中文句子里的写法：Tailscale 前后带空格，飞连不带
    var inlineName: String { get }

    /// 连不上 [host] 时能确切知道的原因：本机这种网没连上，或者对端在这种网络上确切不在线。
    /// 分不清是 nil，调用方照旧说连不上和超时，不猜
    func trouble(reaching host: String?) async -> String?

    /// 诊断的前两步（SPEC §5.5「设备连接诊断」）：本机在这种网络上连没连上，对端在这种网络上查不查得到。
    /// Tailscale 的状态只读一次，所以两步一起给
    func localSteps(for peer: Peer) async -> [ConnectionDiagnosis.Finding]

    /// 设备发现（SPEC §1）读不读得出设备列表。读不了时带上该怎么办的那句
    func devices() async -> DeviceList

    /// 这台设备在这种网络上可以对外报的地址，打招呼时现读（SPEC §3.6）。没有可用地址是 nil
    func ownAddress() async -> String?

    /// 地址会变的网每一轮都打招呼，对端才跟得上（SPEC §4.3）
    var announcesEveryRound: Bool { get }

    /// 这种链路是哪种渠道。渠道图标的说明拿它和对端记的地址比
    var channel: PeerChannel { get }

    /// 一台设备都没有时那句（SPEC §5.5）
    var emptySentence: String { get }

    /// 「这台 Mac 在 … 里的地址」里对这种网的叫法
    var networkPhrase: String { get }

    // 下面三样只看上一次读到的，不等任何东西，给界面和配对码用，所以只在主线程上问

    /// 配对二维码里放的主机（SPEC §3.6）。没有可用地址是 nil
    @MainActor var pairHost: String? { get }

    /// 给人看的本机地址。没有是 nil
    @MainActor var shownAddress: String? { get }

    /// 对端在这种网络上在线不在线（SPEC §5.5）。还没看到过是 .unknown
    @MainActor func presence(of peer: Peer) -> PeerPresence

    /// 这种网读不读得出设备列表（SPEC §1）。读不出的网，添加设备页只有二维码和手填
    var discoversDevices: Bool { get }

    /// 添加设备页开头的那句。二维码已经展开时 [showsQR] 为真
    func intro(showsQR: Bool) -> String

    /// 添加设备页手填地址那一栏的占位文字
    var addressPlaceholder: String { get }

    /// 添加设备页二维码旁边的一句
    var qrCaption: String { get }

    /// 添加设备页显示不了二维码时那句：这种网络上本机没有可用地址
    var qrUnavailable: String { get }
}

/// 设备发现（SPEC §1）读出来的东西
public enum DeviceList: Sendable {
    case list(TailscaleStatus)
    /// 这种网没有设备列表可读
    case none
    case unreadable(message: String)
}

public extension NetworkLink {
    /// 渠道图标悬停的那一句（SPEC §5.5）。对端记的地址属于哪种网、这台 Mac 现在用哪种网，对得上和对不上各有一句
    func help(for channel: PeerChannel) -> String {
        switch (channel, self.channel) {
        case (.feilian, .feilian): "走飞连：这台设备记的地址是飞连给的私网地址。"
        case (.tailscale, .tailscale): "走 Tailscale：这台设备记的地址在 Tailscale 网络里。"
        case (.feilian, .tailscale): "这台设备记的是飞连的地址，这台 Mac 现在用的是 Tailscale，连不上它。切到飞连，或者重新扫码配对。"
        case (.tailscale, .feilian): "这台设备记的还是 Tailscale 的地址，这台 Mac 现在用的是飞连，连不上它。要重新扫码配对。"
        }
    }
}

/// Tailscale 的链路。能确切知道的事都来自本机的 tailscale status，它读起来贵，所以分现读和看上一次读到的两种问法
public struct TailscaleLink: NetworkLink {
    /// 现读本机的 tailscale status。读的过程出错就抛；测试里传定死的
    let read: @Sendable () async throws -> TailscaleStatus?

    /// 上一次读到的状态，应用每 30 秒和回到前台时更新。只看它不等，给配对码和状态点用；测试里传定死的
    let lastKnown: @MainActor () -> TailscaleStatus?

    public init(
        read: @escaping @Sendable () async throws -> TailscaleStatus? = { try await TailscaleStatus.current() },
        lastKnown: @escaping @MainActor () -> TailscaleStatus? = { nil }
    ) {
        self.read = read
        self.lastKnown = lastKnown
    }

    public var inlineName: String { " Tailscale " }
    public var channel: PeerChannel { .tailscale }
    public var announcesEveryRound: Bool { false }
    public var emptySentence: String { "添加一台 Tailscale 网络里的设备，就可以互发文字和文件。" }
    public var networkPhrase: String { "Tailscale 网络" }
    public var discoversDevices: Bool { true }
    public var addressPlaceholder: String { "或输入对方的 MagicDNS 名或 IP" }
    public var qrCaption: String { "在对方的 RemoteSync 里点「添加设备」，再点「扫码配对」。那台设备要先连上 Tailscale。" }
    public var qrUnavailable: String { "读不到这台 Mac 的 Tailscale 地址，显示不了配对二维码。可以在下面手动输入对方地址。" }

    public func intro(showsQR: Bool) -> String {
        showsQR
            ? "让手机、平板上的 RemoteSync 扫这个二维码发起配对。对方需要先打开 RemoteSync，并点「同意」。"
            : "选一台 Tailscale 网络里的设备发起配对，或者让手机、平板扫这台 Mac 的二维码。对方需要先打开 RemoteSync，并点「同意」。"
    }

    public func devices() async -> DeviceList {
        do {
            if let status = try await read() { return .list(status) }
            return .unreadable(message: "读取 Tailscale 设备列表失败；可以在下面手动输入对方地址。")
        } catch TailscaleStatus.Failure.executableNotFound {
            return .unreadable(message: "找不到 tailscale 命令，列不出设备；可以在下面手动输入对方地址。")
        } catch {
            return .unreadable(message: "读取 Tailscale 设备列表失败；可以在下面手动输入对方地址。")
        }
    }

    public func ownAddress() async -> String? {
        Self.pairHost(of: try? await read())
    }

    @MainActor public var pairHost: String? { Self.pairHost(of: lastKnown()) }

    @MainActor public var shownAddress: String? {
        guard let status = lastKnown() else { return nil }
        return status.selfDevice.dnsName ?? status.selfDevice.addresses.first
    }

    @MainActor public func presence(of peer: Peer) -> PeerPresence {
        lastKnown()?.presence(forHost: peer.host, addresses: peer.addresses) ?? .unknown
    }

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

    /// 进配对码的是本机的 IPv4：对方扫了要能直接连
    private static func pairHost(of status: TailscaleStatus?) -> String? {
        status?.selfDevice.addresses.first { NetPolicy.isIPAddress($0) && !$0.contains(":") }
    }
}

/// 飞连的链路。读不到飞连自己的状态，只看本机网卡；对端在不在线只有打招呼知道
public struct FeilianLink: NetworkLink {
    /// 读本机的网卡。只在主线程上问
    let addresses: @MainActor () -> [InterfaceAddress]
    let defaultInterface: @MainActor () -> String?

    /// 打招呼上一轮每台对端通没通（SPEC §5.5）
    let lastRound: @MainActor () -> [UUID: PeerPresence]

    public init(
        addresses: @escaping @MainActor () -> [InterfaceAddress] = { LocalAddresses.systemAddresses() },
        defaultInterface: @escaping @MainActor () -> String? = { LocalAddresses.defaultInterfaceName() },
        lastRound: @escaping @MainActor () -> [UUID: PeerPresence] = { [:] }
    ) {
        self.addresses = addresses
        self.defaultInterface = defaultInterface
        self.lastRound = lastRound
    }

    public var inlineName: String { "飞连" }
    public var channel: PeerChannel { .feilian }
    public var announcesEveryRound: Bool { true }
    public var emptySentence: String { "添加一台连着飞连、或者在同一个局域网里的设备，就可以互发文字和文件。" }
    public var networkPhrase: String { "飞连或局域网" }
    public var discoversDevices: Bool { false }
    public var addressPlaceholder: String { "或输入对方的 IP" }
    public var qrCaption: String { "在对方的 RemoteSync 里点「添加设备」，再点「扫码配对」。两台设备要先连上飞连。" }
    public var qrUnavailable: String { "这台 Mac 现在没有可用于飞连的地址。请先连上飞连，或者连上一个局域网。" }

    public func intro(showsQR: Bool) -> String {
        "让手机、平板上的 RemoteSync 扫这个二维码发起配对，或在下面输入对方的 IP。对方需要先打开 RemoteSync，并点「同意」。"
    }

    public func devices() async -> DeviceList { .none }

    public func ownAddress() async -> String? { await MainActor.run { pairHost } }

    @MainActor public var pairHost: String? {
        LocalAddresses.advertised(addresses(), defaultInterface: defaultInterface())
    }

    @MainActor public var shownAddress: String? { pairHost }

    @MainActor public func presence(of peer: Peer) -> PeerPresence { lastRound()[peer.id] ?? .unknown }

    public func trouble(reaching host: String?) async -> String? {
        await hasPrivateAddress() ? nil : FailureText.feilianNotConnected
    }

    public func localSteps(for peer: Peer) async -> [ConnectionDiagnosis.Finding] {
        guard await hasPrivateAddress() else {
            return [.init(outcome: .failed, detail: "没有连上", verdict: FailureText.feilianNotConnected)]
        }
        return [.init(outcome: .ok, detail: "已连上"), .init(outcome: .skipped, detail: "飞连上查不到对方在不在线")]
    }

    /// 一张私网地址都没有，就是没连上飞连
    private func hasPrivateAddress() async -> Bool {
        await MainActor.run { LocalAddresses.hasPrivate(addresses()) }
    }
}

public extension ConnectionMode {
    /// 这种连接方式下的链路。Tailscale 用 [tailscale] 现读状态、[lastKnown] 看上一次读到的；飞连用 [addresses] 和
    /// [defaultInterface] 读网卡、[lastRound] 看打招呼的上一轮。默认真读系统，测试里传定死的
    func link(
        tailscale: @escaping @Sendable () async throws -> TailscaleStatus? = { try await TailscaleStatus.current() },
        lastKnown: @escaping @MainActor () -> TailscaleStatus? = { nil },
        addresses: @escaping @MainActor () -> [InterfaceAddress] = { LocalAddresses.systemAddresses() },
        defaultInterface: @escaping @MainActor () -> String? = { LocalAddresses.defaultInterfaceName() },
        lastRound: @escaping @MainActor () -> [UUID: PeerPresence] = { [:] }
    ) -> any NetworkLink {
        switch self {
        case .tailscale: TailscaleLink(read: tailscale, lastKnown: lastKnown)
        case .feilian: FeilianLink(addresses: addresses, defaultInterface: defaultInterface, lastRound: lastRound)
        }
    }

    /// 这种连接方式下的网。加一种网只要加一个实现 Admission 的类型，在这里登记；不放行时回的那句话也在这里给（SPEC §3.5）
    var network: any Admission {
        switch self {
        case .tailscale: TailscaleNetwork(rejection: ProtocolError.forbiddenNetwork("只接受来自 Tailscale 网络的连接"))
        case .feilian: FeilianNetwork(rejection: ProtocolError.forbiddenNetwork("只接受来自飞连或局域网的连接"))
        }
    }
}
