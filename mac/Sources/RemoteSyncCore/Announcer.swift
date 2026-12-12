import Foundation

/// 打招呼（SPEC §4.3）：向每台对端发一次 `GET /v1/info`，对方按 §3.1 认对端后把这台设备的新地址记下来，
/// 一台设备的地址变了，另一台很快就跟上。发不出去什么都不做，不进会话，不弹提示。
/// 应用启动发一轮，之后本机在当前连接方式下的地址变了再发一轮。客户端工厂和间隔都可注入
@MainActor
public final class Announcer {
    /// 每轮之间隔多久看一次本机地址。测试里改小
    public var interval: Duration = .seconds(30)
    /// 本机此刻在当前连接方式下的地址，拿不到是 nil。拿不到时不动，也不更新上一次的值
    public var currentAddress: @Sendable () async -> String?
    /// 每台对端用什么客户端发。测试换成记数的
    public var client: @Sendable (Peer) -> PeerClient

    private let peers: PeerStore
    private var lastAddress: String?
    private var loop: Task<Void, Never>?

    public init(
        peers: PeerStore,
        currentAddress: @escaping @Sendable () async -> String?,
        client: @escaping @Sendable (Peer) -> PeerClient
    ) {
        self.peers = peers
        self.currentAddress = currentAddress
        self.client = client
    }

    /// 启动：先发一轮，之后每 [interval] 比一次地址。已经在跑时再调不重复起
    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            guard let self else { return }
            await self.announceOnce()
            lastAddress = await currentAddress()
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                await announceIfTheAddressChanged()
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// 一轮：每台对端各发一次，互不影响，5 秒没回就算了
    public func announceOnce() async {
        let targets = peers.peers
        await withTaskGroup(of: Void.self) { group in
            for peer in targets {
                let client = client(peer)
                group.addTask {
                    _ = try? await withTimeout(.seconds(5)) { try await client.fetchInfo() }
                }
            }
        }
    }

    private func announceIfTheAddressChanged() async {
        let current = await currentAddress()
        guard let current, current != lastAddress else { return }
        lastAddress = current
        await announceOnce()
    }
}
