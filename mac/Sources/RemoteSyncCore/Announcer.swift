import Foundation

/// 打招呼（SPEC §4.3）：向对端发一次 `GET /v1/info`，带着这台设备此刻的全部地址，对方按 §3.1 记下来；
/// 应答里带着对方的，这边也记下来。发不出去什么都不做，不进会话，不弹提示。
/// 应用启动向每台发一轮，本机地址变了再向每台发一轮；没变时只问 [needsProbe] 的那几台，侧栏的状态点靠它
@MainActor
public final class Announcer {
    /// 每轮之间隔多久看一次本机地址。测试里改小
    public var interval: Duration = .seconds(30)
    /// 本机此刻的全部地址。一个都没有时不动，也不更新上一次的值
    public var currentAddresses: @Sendable () -> [String]
    /// 每台对端用什么客户端发。测试换成记数的
    public var client: @Sendable (Peer) -> PeerClient
    /// 每一轮跑完叫一次，带上这一轮问过的对端此刻的链接状态
    public var onRound: ([UUID: PeerPresence]) -> Void = { _ in }
    /// 现在几点。测试换成定死的
    public var now: @Sendable () -> Date = { Date() }

    /// 一台对端最多等多久
    private static let patience: Duration = .seconds(10)

    private let peers: PeerStore
    /// 地址没变时这台对端要不要也问：别处看得出在不在线的不用问
    private let needsProbe: @MainActor (Peer) -> Bool
    private var lastAddresses: [String] = []
    private var loop: Task<Void, Never>?
    /// 每台对端最近一次打通是什么时候，只记在内存里
    private var reached: [UUID: Date] = [:]

    public init(
        peers: PeerStore,
        currentAddresses: @escaping @Sendable () -> [String],
        needsProbe: @escaping @MainActor (Peer) -> Bool = { _ in false },
        client: @escaping @Sendable (Peer) -> PeerClient
    ) {
        self.peers = peers
        self.currentAddresses = currentAddresses
        self.needsProbe = needsProbe
        self.client = client
    }

    /// 启动：先向每台发一轮，之后每 [interval] 看一次。已经在跑时再调不重复起
    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            guard let self else { return }
            lastAddresses = currentAddresses()
            await announceOnce()
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                await announceIfNeeded()
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// 向每台对端发一轮
    public func announceOnce() async {
        await announce(to: peers.peers)
    }

    /// 只问那些别处看不出在不在线的
    public func probe() async {
        await announce(to: peers.peers.filter(needsProbe))
    }

    private func announceIfNeeded() async {
        let current = currentAddresses()
        guard !current.isEmpty, current != lastAddresses else {
            await probe()
            return
        }
        lastAddresses = current
        await announceOnce()
    }

    /// 每台各发一次，互不影响。跑完把每台的状态交给 onRound
    private func announce(to targets: [Peer]) async {
        let time = now()
        var results: [UUID: PeerPresence] = [:]
        await withTaskGroup(of: (Peer, Diagnoser.Reply?).self) { group in
            for peer in targets {
                let client = client(peer)
                group.addTask {
                    (peer, try? await withTimeout(Self.patience) { try await client.probe(timeout: 10) })
                }
            }
            for await (peer, reply) in group {
                guard let reply else {
                    results[peer.id] = .unreachable(lastSeen: reached[peer.id])
                    continue
                }
                reached[peer.id] = time
                results[peer.id] = .reachable(via: PeerChannel.of(reply.host))
                if let reported = reply.info.addresses {
                    // 记不下来不影响这一轮，下一轮还会再记
                    _ = try? peers.learn(id: peer.id, addresses: reported, seenAt: reply.host)
                }
            }
        }
        // 设备被移走以后不留它的记录
        let alive = Set(peers.peers.map(\.id))
        reached = reached.filter { alive.contains($0.key) }
        onRound(results)
    }
}
