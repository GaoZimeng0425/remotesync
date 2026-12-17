import Foundation
import Synchronization
import Testing
@testable import RemoteSyncCore

/// 自己的会话替身，不和 ScreenshotClientTests 的 StubURLProtocol 共用静态状态
private final class HeaderStub: URLProtocol, @unchecked Sendable {
    private static let handler = Mutex<(@Sendable (URLRequest) -> (Int, [String: String], Data))?>(nil)
    private static let requests = Mutex<[URLRequest]>([])

    static func set(_ handler: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) {
        requests.withLock { $0 = [] }
        self.handler.withLock { $0 = handler }
    }

    static var recorded: [URLRequest] {
        requests.withLock { $0 }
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

/// 发出去的请求要带上自己的令牌头（SPEC §3.1），配对那一发除外
@MainActor
@Suite(.serialized)
struct PeerClientHeaderTests {
    private let peer = Peer(name: "平板", host: "100.64.1.8", port: 1, token: "peer-token-0123456789-abcdefghij")
    private nonisolated static let ownToken = "own-token-0123456789-abcdefghij"

    private func client() -> PeerClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeaderStub.self]
        return PeerClient(peer: peer, ownToken: { Self.ownToken }, session: URLSession(configuration: configuration))
    }

    @Test func authorizedRequestsCarryTheSenderTokenHeader() async throws {
        HeaderStub.set { request in
            switch request.url?.path {
            case Endpoint.info.path:
                (200, [:], Data(#"{"app":"remotesync","protocol":1,"deviceName":"对方","port":1}"#.utf8))
            case Endpoint.messages.path:
                (200, [:], Data(#"{"id":"0F3A9C2E-5B41-4F8D-9A27-6C1D2E3F4A5B","receivedAt":5}"#.utf8))
            default:
                (404, [:], Data(#"{"error":"not_found","message":"接口不存在"}"#.utf8))
            }
        }

        _ = try await client().fetchInfo()
        _ = try await client().sendText(TextPayload(text: "你好"))

        #expect(HeaderStub.recorded.count == 2)
        for request in HeaderStub.recorded {
            #expect(request.value(forHTTPHeaderField: "X-RemoteSync-From") == Self.ownToken)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(peer.token)")
        }
    }

    /// 配对用的是不带任何头的客户端：X-RemoteSync-From 和 Authorization 都不带
    @Test func thePairRequestCarriesNoSenderTokenHeader() throws {
        let request = try PeerClient.pairingClient(host: "100.64.1.8", port: 1).request("POST", Endpoint.pair.path)
        #expect(request.value(forHTTPHeaderField: "X-RemoteSync-From") == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    /// 2xx 的正文不是要的那份内容时，照解码错误往上抛，不另编一句话（SPEC §4「发送」）。Android 的 PeerClientTest 是同一条
    @Test func undecodableContentIsThrownAsIs() async throws {
        HeaderStub.set { _ in (200, [:], Data("不是 JSON".utf8)) }
        await #expect(throws: DecodingError.self) { try await client().fetchInfo() }
    }

    /// 自己的令牌每次发请求时读当前值：重新生成以后，发出去的头里就是新的。
    /// 接收方有两条只靠发送方令牌头分得出的对端（来源是回环，地址对不上任何一条），
    /// 消息落进谁的会话，头里带的就是谁的令牌
    @Test func theHeaderFollowsTheCurrentToken() async throws {
        let receiver = try Harness(deviceName: "甲")
        let server = HTTPServer(
            routes: receiver.service.routes, options: .init(port: 0, incomingDirectory: receiver.paths.incomingDirectory, bearer: receiver.config.bearer)
        )
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let old = try receiver.peers.upsert(Peer(name: "旧令牌的", host: "100.64.1.8", port: 1, token: "old-token-0123456789-abcdefghij"))
        let new = try receiver.peers.upsert(Peer(name: "新令牌的", host: "100.64.1.9", port: 1, token: "new-token-0123456789-abcdefghij"))

        let current = Box("old-token-0123456789-abcdefghij")
        let store = PeerStore(fileURL: makeTempDirectory().appending(path: "peers.json"))
        let peer = try store.upsert(Peer(name: "甲", host: "127.0.0.1", port: port, token: receiver.config.config.token))
        let sender = Sender(
            peers: store,
            messages: MessageStore(fileURL: makeTempDirectory().appending(path: "messages.json")),
            ownToken: { current.value }
        )

        let first = try #require(try sender.sendText("第一封", to: peer.id))
        _ = await sender.outcome(of: first)
        #expect(receiver.messages.find(id: first)?.peerID == old.id)

        // 相当于重新生成了令牌
        current.value = "new-token-0123456789-abcdefghij"
        let second = try #require(try sender.sendText("第二封", to: peer.id))
        _ = await sender.outcome(of: second)
        #expect(receiver.messages.find(id: second)?.peerID == new.id)
    }
}
