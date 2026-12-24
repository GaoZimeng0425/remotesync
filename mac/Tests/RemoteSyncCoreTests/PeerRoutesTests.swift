import Foundation
import Synchronization
import Testing
@testable import RemoteSyncCore

/// 对端有几个地址时走哪个（SPEC §4「挑地址」）。和 Android 的 PeerRoutesTest 是同一组用例
struct PeerRoutesTests {
    private static let tailscale = "100.64.1.8"
    private static let feilian = "10.8.0.8"
    private static let lan = "192.168.1.8"

    /// 记下问过谁。[answers] 是每个地址多久以后答话，不在里面的一直不答直到失败
    private final class Knocks: Sendable {
        private let asked = Mutex<[String]>([])
        let answers: [String: Duration]
        init(_ answers: [String: Duration]) { self.answers = answers }
        var hosts: [String] { asked.withLock { $0 } }

        func knock(_ host: String, _: Int) async throws {
            asked.withLock { $0.append(host) }
            guard let delay = answers[host] else { throw URLError(host == PeerRoutesTests.tailscale ? .timedOut : .cannotConnectToHost) }
            try await Task.sleep(for: delay)
        }
    }

    private func routes(_ knocks: Knocks, own: [String] = [], now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) -> PeerRoutes {
        PeerRoutes(ownAddresses: { own }, knock: knocks.knock, now: now)
    }

    @Test func theOnlyAddressIsUsedWithoutAsking() async throws {
        let knocks = Knocks([:])
        #expect(try await routes(knocks).host(among: [Self.lan], port: 1) == Self.lan)
        #expect(knocks.hosts.isEmpty)
    }

    @Test func aDeadAddressDoesNotStandInTheWay() async throws {
        let knocks = Knocks([Self.lan: .zero])
        #expect(try await routes(knocks).host(among: [Self.tailscale, Self.feilian, Self.lan], port: 1) == Self.lan)
    }

    /// Tailscale 加密，慢一点也先走它；慢过一秒就不等了
    @Test func tailscaleIsPreferredWithinTheGracePeriod() async throws {
        let hosts = [Self.tailscale, Self.lan]
        #expect(try await routes(Knocks([Self.tailscale: .milliseconds(100), Self.lan: .zero])).host(among: hosts, port: 1) == Self.tailscale)
        #expect(try await routes(Knocks([Self.tailscale: .seconds(8), Self.lan: .zero])).host(among: hosts, port: 1) == Self.lan)
    }

    @Test func onlyTheNetworksThisDeviceIsOnAreAsked() async throws {
        let knocks = Knocks([Self.tailscale: .zero, Self.lan: .zero])
        #expect(try await routes(knocks, own: ["192.168.1.5"]).host(among: [Self.tailscale, Self.lan], port: 1) == Self.lan)
        #expect(knocks.hosts == [Self.lan])
        // 滤掉以后一个都不剩，就都问
        let all = Knocks([Self.lan: .zero])
        #expect(try await routes(all, own: ["100.64.0.1"]).host(among: [Self.feilian, Self.lan], port: 1) == Self.lan)
    }

    /// 走通过的局域网地址三十秒以内优先，不用每条都多等 Tailscale 一秒；一直走它也不延长
    @Test func aRecentRouteIsPreferredUntilItFailsOrAges() async throws {
        let hosts = [Self.tailscale, Self.lan]
        let start = ContinuousClock.now
        let clock = Mutex(start)
        let routes = routes(Knocks([Self.tailscale: .zero, Self.lan: .milliseconds(100)]), now: { clock.withLock { $0 } })
        routes.remember(Self.lan, among: hosts, port: 1)
        #expect(try await routes.host(among: hosts, port: 1) == Self.lan)
        routes.forget(hosts, port: 1)
        #expect(try await routes.host(among: hosts, port: 1) == Self.tailscale)
        routes.remember(Self.lan, among: hosts, port: 1)
        clock.withLock { $0 = start + .seconds(20) }
        routes.remember(Self.lan, among: hosts, port: 1)
        clock.withLock { $0 = start + .seconds(31) }
        #expect(try await routes.host(among: hosts, port: 1) == Self.tailscale)
    }

    /// 刚走通就换了网：不能不问就发到已经断掉的地址上
    @Test func aRecentRouteThatWentDeadIsNotUsedBlindly() async throws {
        let hosts = [Self.tailscale, Self.lan]
        let routes = routes(Knocks([Self.tailscale: .seconds(8), Self.lan: .zero]))
        routes.remember(Self.tailscale, among: hosts, port: 1)
        #expect(try await routes.host(among: hosts, port: 1) == Self.lan)
    }

    @Test func whenNobodyAnswersTheFirstFailureIsTheReason() async throws {
        let error = await #expect(throws: URLError.self) {
            try await routes(Knocks([:])).host(among: [Self.tailscale, Self.lan], port: 1)
        }
        #expect(error?.code == .timedOut)
    }
}

/// 问地址的那一发走真的客户端：不带令牌，只认 RemoteSync 的 401
@Suite(.serialized)
struct PeerRoutesRequestTests {
    private final class Stub: URLProtocol, @unchecked Sendable {
        /// 每个主机带令牌和不带令牌时各回什么状态码，没写的连不上
        static let replies = Mutex<[String: Int]>([:])
        static let requests = Mutex<[URLRequest]>([])

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            Self.requests.withLock { $0.append(request) }
            guard let url = request.url, let host = url.host, let status = Self.replies.withLock({ $0[host] }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            let trusted = request.value(forHTTPHeaderField: "Authorization") != nil
            let body = trusted || status == 200
                ? #"{"app":"remotesync","protocol":1,"deviceName":"对方","port":1}"#
                : #"{"error":"unauthorized","message":"配对已失效"}"#
            let response = HTTPURLResponse(url: url, statusCode: trusted ? 200 : status, httpVersion: "HTTP/1.1", headerFields: nil)
            client?.urlProtocol(self, didReceive: response ?? HTTPURLResponse(), cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func client(replies: [String: Int]) -> PeerClient {
        Stub.replies.withLock { $0 = replies }
        Stub.requests.withLock { $0 = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        let session = URLSession(configuration: configuration)
        return PeerClient(
            peer: Peer(name: "对方", host: "10.8.0.8", port: 1, token: "peer-token-0123456789-abcdefghij", addresses: ["10.8.0.8", "192.168.1.8"]),
            ownToken: { "own-token-0123456789-abcdefghij" },
            routes: PeerRoutes(ownAddresses: { ["100.64.0.1", "192.168.1.5"] }, session: session),
            session: session
        )
    }

    /// 令牌只交给答得出 RemoteSync 应答的那个地址，别的程序回 200 也不算
    @Test func theTokenGoesOnlyToTheAddressThatAnswersAsRemoteSync() async throws {
        _ = try await client(replies: ["10.8.0.8": 200, "192.168.1.8": 401]).fetchInfo()
        let trusted = Stub.requests.withLock { $0 }.filter { $0.value(forHTTPHeaderField: "Authorization") != nil }
        #expect(trusted.map(\.url?.host) == ["192.168.1.8"])
        #expect(trusted.first?.value(forHTTPHeaderField: "X-RemoteSync-Addresses") == "100.64.0.1,192.168.1.5")
        let knocks = Stub.requests.withLock { $0 }.filter { $0.value(forHTTPHeaderField: "Authorization") == nil }
        #expect(knocks.count == 2)
        #expect(knocks.allSatisfy { $0.value(forHTTPHeaderField: "X-RemoteSync-From") == nil })
    }

    @Test func withNobodyAnsweringTheTokenIsNeverSent() async throws {
        await #expect(throws: URLError.self) { try await client(replies: [:]).fetchInfo() }
        #expect(Stub.requests.withLock { $0 }.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
    }
}
