import Foundation
import enum RemoteLinkCore.AccessToken
import Synchronization
import Testing
@testable import RemoteSyncCore

/// 按对端缓存客户端：同一条对端记录复用，记录变了才换新的。发消息、取截图和打招呼共用这一份
struct PeerClientCacheTests {
    /// 记下建了几次客户端
    private final class Counter: Sendable {
        private let count = Mutex(0)
        func increment() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    private func cache(counting counter: Counter) -> PeerClientCache {
        PeerClientCache(make: { peer in
            counter.increment()
            return PeerClient(peer: peer, ownToken: { "own-token-0123456789-abcdefghij" })
        })
    }

    private static let peer = Peer(name: "甲", host: "127.0.0.1", port: 1, token: AccessToken.generate())

    @Test func theSamePeerKeepsItsClient() {
        let made = Counter()
        let cache = cache(counting: made)
        cache.client(for: Self.peer)
        cache.client(for: Self.peer)
        #expect(made.value == 1)
    }

    enum Change: CaseIterable {
        case host, port, token
    }

    @Test(arguments: Change.allCases)
    func aChangedPeerGetsANewClient(_ change: Change) {
        let made = Counter()
        let cache = cache(counting: made)
        var peer = Self.peer
        cache.client(for: peer)
        switch change {
        case .host: peer.host = "127.0.0.2"
        case .port: peer.port = 2
        case .token: peer.token = AccessToken.generate()
        }
        cache.client(for: peer)
        #expect(made.value == 2)
    }

    @Test func differentPeersGetTheirOwn() {
        let made = Counter()
        let cache = cache(counting: made)
        cache.client(for: Self.peer)
        cache.client(for: Peer(name: "乙", host: "127.0.0.1", port: 1, token: AccessToken.generate()))
        #expect(made.value == 2)
    }
}
