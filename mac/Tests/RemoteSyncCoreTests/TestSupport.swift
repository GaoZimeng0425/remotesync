import Foundation
import RemoteLinkCore
import Synchronization
import TestScratch
import Testing
@testable import RemoteSyncCore

struct TimeoutError: Error {}

extension NetworkLink {
    /// 读不到 Tailscale、本机连着局域网的链路：说不出连不上的原因，结果不跟着真机变
    static let offTheMap = NetworkLink(read: { nil }, interfaces: { .homeLan })
}

extension LocalInterfaces {
    static let homeLan = LocalInterfaces(
        entries: NetAddress("192.168.1.5").map { [LocalInterface(name: "en0", address: $0)] } ?? [], defaultName: "en0"
    )
}

func makeTempDirectory() -> URL {
    TestScratch.make("RemoteSyncTests")
}

/// 不用固定 sleep，快且稳
@MainActor
func waitUntil(timeout: Duration = .seconds(15), _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now > deadline { throw TimeoutError() }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
struct Harness {
    let root: URL
    let paths: AppPaths
    let config: ConfigStore
    let peers: PeerStore
    let messages: MessageStore
    let service: ReceiveService
    let pairing: PairingCoordinator

    init(deviceName: String = "接收方") throws {
        root = makeTempDirectory()
        paths = AppPaths(root: root)
        try paths.prepare()
        config = ConfigStore(fileURL: paths.configFile, fallbackDeviceName: deviceName)
        peers = PeerStore(fileURL: paths.peersFile)
        messages = MessageStore(fileURL: paths.messagesFile)
        service = ReceiveService(config: config, peers: peers, messages: messages, paths: paths)
        pairing = PairingCoordinator()
        service.pairApprover = pairing
        service.pairTimeout = .seconds(30)
    }

    @discardableResult
    func registerPeer(host: String, token: String = "peer-token-0123456789-abcdefghij") throws -> Peer {
        let peer = Peer(name: "对端", host: host, port: 57_290, token: token)
        try peers.upsert(peer)
        return peer
    }
}

struct ScriptedApprover: PairApprover {
    let decision: Bool
    func approve(_ request: PairRequest, from remote: RemoteHost, known: Peer?) async throws -> Bool { decision }
}

final class RecordingApprover: PairApprover, @unchecked Sendable {
    private(set) var calls: [(PairRequest, RemoteHost, Peer?)] = []
    let decision: Bool

    init(decision: Bool) {
        self.decision = decision
    }

    func approve(_ request: PairRequest, from remote: RemoteHost, known: Peer?) async throws -> Bool {
        calls.append((request, remote, known))
        return decision
    }
}

final class Box<T>: @unchecked Sendable {
    var value: T

    init(_ value: T) {
        self.value = value
    }
}

/// ControlServer 的 handler 跑在事件循环线程上，收到的行用带锁的记录类接住
final class LineRecorder: @unchecked Sendable {
    private let lines = Mutex([String]())

    func record(_ line: String) {
        lines.withLock { $0.append(line) }
    }

    var received: [String] {
        lines.withLock { $0 }
    }
}

func send(_ request: URLRequest) async throws -> (status: Int, headers: [String: String], data: Data) {
    let (data, response) = try await URLSession.shared.data(for: request)
    let http = try #require(response as? HTTPURLResponse)
    let headers = http.allHeaderFields.reduce(into: [String: String]()) { $0["\($1.key)".lowercased()] = "\($1.value)" }
    return (http.statusCode, headers, data)
}
