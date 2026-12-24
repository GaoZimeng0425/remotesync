import Foundation
import enum RemoteLinkCore.AccessToken
import Synchronization
import Testing
@testable import RemoteSyncCore

/// 打招呼（SPEC §4.3）：启动发一轮，本机地址变了再发一轮，失败一律忽略也不抛
@MainActor
@Suite(.serialized)
struct AnnouncerTests {
    /// 自己的会话替身。静态状态不和 PeerClientHeaderTests 的 HeaderStub 共用，两组并跑互不干扰
    private final class Stub: URLProtocol, @unchecked Sendable {
        private static let handler = Mutex<(@Sendable (URLRequest) -> (Int, [String: String], Data))?>(nil)
        private static let requests = Mutex<[URLRequest]>([])

        static func set(_ handler: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) {
            requests.withLock { $0 = [] }
            self.handler.withLock { $0 = handler }
        }

        static var recorded: [URLRequest] {
            requests.withLock { $0 }
        }

        static func count(toHost host: String) -> Int {
            requests.withLock { $0.filter { $0.url?.host == host }.count }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.requests.withLock { $0.append(request) }
            guard let url = request.url,
                  let reply = Self.handler.withLock({ $0 })?(request),
                  let response = HTTPURLResponse(url: url, statusCode: reply.0, httpVersion: "HTTP/1.1", headerFields: reply.1)
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.2)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private nonisolated static let okReply = (200, [String: String](), Data(#"{"app":"remotesync","protocol":1,"deviceName":"对方","port":1}"#.utf8))

    private func make(
        peers: [Peer], addresses: @escaping @Sendable () -> [String] = { ["100.64.0.1"] }, needsProbe: @escaping @MainActor (Peer) -> Bool = { _ in false }
    ) -> (Announcer, PeerStore) {
        let store = PeerStore(fileURL: makeTempDirectory().appending(path: "peers.json"))
        for peer in peers {
            try? store.upsert(peer)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        let session = URLSession(configuration: configuration)
        let announcer = Announcer(
            peers: store, currentAddresses: addresses, needsProbe: needsProbe,
            client: { PeerClient(peer: $0, ownToken: { "own-token-0123456789-abcdefghij" }, session: session) }
        )
        return (announcer, store)
    }

    @Test func bothPeersGetOneInfoRequestEach() async throws {
        let pad = Peer(name: "平板", host: "100.64.1.8", port: 1, token: "pad-token-0123456789-abcdefghi")
        let phone = Peer(name: "手机", host: "100.64.1.9", port: 1, token: "phone-token-0123456789-abcdefgh")
        let (announcer, _) = make(peers: [pad, phone])
        Stub.set { _ in Self.okReply }

        await announcer.announceOnce()

        #expect(Stub.count(toHost: "100.64.1.8") == 1)
        #expect(Stub.count(toHost: "100.64.1.9") == 1)
        let sent = try #require(Stub.recorded.first { $0.url?.host == "100.64.1.8" })
        #expect(sent.url?.path == "/v1/info")
        #expect(sent.value(forHTTPHeaderField: "X-RemoteSync-From") == "own-token-0123456789-abcdefghij")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer \(pad.token)")
    }

    /// 地址变了向每台都发一轮，没变时只问看不出在不在线的那台
    @Test func onlyAChangedAddressReachesEveryPeer() async throws {
        let pad = Peer(name: "平板", host: "100.64.1.8", port: 1, token: AccessToken.generate())
        let phone = Peer(name: "手机", host: "192.168.1.9", port: 1, token: AccessToken.generate())
        let own = Mutex(["100.64.0.1"])
        let (announcer, _) = make(peers: [pad, phone], addresses: { own.withLock { $0 } }, needsProbe: { $0.host == phone.host })
        announcer.interval = .milliseconds(20)
        Stub.set { _ in Self.okReply }

        announcer.start()
        defer { announcer.stop() }
        try await waitUntil { Stub.count(toHost: phone.host) >= 3 }
        #expect(Stub.count(toHost: pad.host) == 1)
        own.withLock { $0 = ["100.64.0.1", "192.168.1.5"] }
        try await waitUntil { Stub.count(toHost: pad.host) == 2 }
    }

    /// 应答里带着对方此刻的地址，这边跟着记下来：配对过的设备不用重新扫码
    @Test func theReplyTeachesThePeersAddresses() async throws {
        let pad = Peer(name: "平板", host: "100.64.1.8", port: 1, token: AccessToken.generate())
        let (announcer, store) = make(peers: [pad])
        Stub.set { _ in (200, [:], Data(#"{"app":"remotesync","protocol":1,"deviceName":"对方","port":1,"addresses":["100.64.1.8","192.168.1.8"]}"#.utf8)) }

        await announcer.announceOnce()

        #expect(store.peers.first?.addresses == ["100.64.1.8", "192.168.1.8"])
        #expect(store.peers.first?.host == "100.64.1.8")
    }
}
