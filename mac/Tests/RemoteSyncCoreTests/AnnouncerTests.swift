import Foundation
import Synchronization
import Testing
@testable import RemoteSyncCore

/// 打招呼（SPEC §4.3）：启动发一轮，本机地址变了再发一轮，失败一律忽略也不抛
@MainActor
@Suite(.serialized)
struct AnnouncerTests {
    /// 自己的会话替身。静态状态不和 ScreenshotClientTests 的 StubURLProtocol 共用，两组并跑互不干扰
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

    private func make(peers: [Peer], address: @escaping @Sendable () async -> String? = { "100.64.0.1" }) -> Announcer {
        let store = PeerStore(fileURL: makeTempDirectory().appending(path: "peers.json"))
        for peer in peers {
            try? store.upsert(peer)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        let session = URLSession(configuration: configuration)
        return Announcer(peers: store, currentAddress: address, client: { PeerClient(peer: $0, ownToken: { "own-token-0123456789-abcdefghij" }, session: session) })
    }

    @Test func bothPeersGetOneInfoRequestEach() async throws {
        let pad = Peer(name: "平板", host: "100.64.1.8", port: 1, token: "pad-token-0123456789-abcdefghi")
        let phone = Peer(name: "手机", host: "100.64.1.9", port: 1, token: "phone-token-0123456789-abcdefgh")
        let announcer = make(peers: [pad, phone])
        Stub.set { _ in Self.okReply }

        await announcer.announceOnce()

        #expect(Stub.count(toHost: "100.64.1.8") == 1)
        #expect(Stub.count(toHost: "100.64.1.9") == 1)
        let sent = try #require(Stub.recorded.first { $0.url?.host == "100.64.1.8" })
        #expect(sent.url?.path == "/v1/info")
        #expect(sent.value(forHTTPHeaderField: "X-RemoteSync-From") == "own-token-0123456789-abcdefghij")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer \(pad.token)")
    }

    /// 一台连不上：另一台照样发到，announceOnce 也不抛
    @Test func anUnreachablePeerDoesNotAffectTheOthersOrThrow() async throws {
        let down = Peer(name: "不在线", host: "100.64.1.8", port: 1, token: Tokens.generate())
        let up = Peer(name: "在线", host: "100.64.1.9", port: 1, token: Tokens.generate())
        let announcer = make(peers: [down, up])
        Stub.set { request in
            request.url?.host == "100.64.1.8" ? (500, [:], Data()) : Self.okReply
        }

        await announcer.announceOnce()

        #expect(Stub.count(toHost: "100.64.1.8") == 1)
        #expect(Stub.count(toHost: "100.64.1.9") == 1)
    }

    @Test func startAnnouncesOnceThenOnlyWhenTheAddressChanges() async throws {
        let pad = Peer(name: "平板", host: "100.64.1.8", port: 1, token: Tokens.generate())
        let address = Mutex<String?>("100.64.0.1")
        let announcer = make(peers: [pad], address: { address.withLock { $0 } })
        announcer.interval = .milliseconds(20)
        Stub.set { _ in Self.okReply }

        announcer.start()
        defer { announcer.stop() }
        // 启动那一轮
        try await waitUntil { Stub.recorded.count >= 1 }
        // 地址没变：一小段时间里不再发
        try await Task.sleep(for: .milliseconds(150))
        #expect(Stub.recorded.count == 1)
        // 地址变了：再发一轮
        address.withLock { $0 = "192.168.58.204" }
        try await waitUntil { Stub.recorded.count >= 2 }
    }

    @Test func anUnreadableAddressDoesNotAnnounceAgain() async throws {
        let pad = Peer(name: "平板", host: "100.64.1.8", port: 1, token: Tokens.generate())
        let address = Mutex<String?>("100.64.0.1")
        let announcer = make(peers: [pad], address: { address.withLock { $0 } })
        announcer.interval = .milliseconds(20)
        Stub.set { _ in Self.okReply }

        announcer.start()
        defer { announcer.stop() }
        try await waitUntil { Stub.recorded.count >= 1 }
        // 地址读不出来：不动，也不把上一次的值冲掉
        address.withLock { $0 = nil }
        try await Task.sleep(for: .milliseconds(150))
        #expect(Stub.recorded.count == 1)
        // 回到原值：仍然不算变化
        address.withLock { $0 = "100.64.0.1" }
        try await Task.sleep(for: .milliseconds(150))
        #expect(Stub.recorded.count == 1)
    }

    @Test func startingTwiceKeepsASingleLoop() async throws {
        let pad = Peer(name: "平板", host: "100.64.1.8", port: 1, token: Tokens.generate())
        let announcer = make(peers: [pad])
        announcer.interval = .milliseconds(20)
        Stub.set { _ in Self.okReply }

        announcer.start()
        announcer.start()
        defer { announcer.stop() }
        try await waitUntil { Stub.recorded.count >= 1 }
        // 地址一直是启动时的那个，只有启动那一轮；起了两条循环它会一路涨
        try await Task.sleep(for: .milliseconds(150))
        #expect(Stub.recorded.count == 1)
    }
}
