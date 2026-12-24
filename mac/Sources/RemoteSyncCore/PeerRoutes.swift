import Foundation
import Synchronization

/// 对端有几个地址时，挑这次走哪个（SPEC §4「挑地址」）。和 Android 的 PeerRoutes.kt 同名同义。
/// 只有一个地址时直接用它，不问
public final class PeerRoutes: Sendable {
    /// 问一个地址上是不是 RemoteSync 在答话，不是就抛。问的时候不带任何令牌
    public typealias Knock = @Sendable (_ host: String, _ port: Int) async throws -> Void

    private struct Target: Hashable {
        let hosts: [String]
        let port: Int
    }

    private struct Reached {
        let host: String
        let at: ContinuousClock.Instant
    }

    private enum Event: Sendable {
        case answered(Int)
        case silent(Int, any Error)
        case graceOver
    }

    /// 走通过的地址多久以内优先
    static let memory: Duration = .seconds(30)
    /// 别的先答了，再等优先的那个多久
    static let grace: Duration = .seconds(1)
    /// 一个地址最多问多久
    static let patience: TimeInterval = 10

    /// 这台设备此刻的全部地址。报给对方，也拿来判断哪些地址不用问
    public let ownAddresses: @Sendable () -> [String]
    private let knock: Knock
    private let now: @Sendable () -> ContinuousClock.Instant
    private let reached = Mutex<[Target: Reached]>([:])

    /// [knock] 和 [now] 只在单测里换
    public init(
        ownAddresses: @escaping @Sendable () -> [String] = { [] },
        session: URLSession? = nil,
        knock: Knock? = nil,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.ownAddresses = ownAddresses
        self.now = now
        let session = session ?? URLSession(configuration: HTTPClient.makeConfiguration())
        self.knock = knock ?? { host, port in try await Self.ask(host: host, port: port, session: session) }
    }

    /// 这次走哪个地址。一个都没答话时抛排在最前面的那个失败的原因
    public func host(among hosts: [String], port: Int) async throws -> String {
        guard hosts.count > 1 else { return hosts.first ?? "" }
        let asked = connected(hosts)
        let recent = recentHost(Target(hosts: hosts, port: port)).flatMap(asked.firstIndex(of:))
        let tailscale = PeerChannel.of(asked[0])?.isPreferred == true ? 0 : nil
        return try await firstAnswering(asked, preferred: recent ?? tailscale, port: port)
    }

    /// 走通了 [host]，三十秒以内优先走它。一直走它也不延长，Tailscale 恢复以后才换得回去
    public func remember(_ host: String, among hosts: [String], port: Int) {
        let target = Target(hosts: hosts, port: port)
        guard recentHost(target) != host else { return }
        let time = now()
        reached.withLock {
            $0 = $0.filter { time - $0.value.at < Self.memory }
            $0[target] = Reached(host: host, at: time)
        }
    }

    /// 没走通，不再优先走它
    public func forget(_ hosts: [String], port: Int) {
        reached.withLock { $0[Target(hosts: hosts, port: port)] = nil }
    }

    private func recentHost(_ target: Target) -> String? {
        let time = now()
        return reached.withLock { $0[target] }.flatMap { time - $0.at < Self.memory ? $0.host : nil }
    }

    /// 本机没连着的那种网先去掉。去掉以后一个都不剩就全留着
    private func connected(_ hosts: [String]) -> [String] {
        let own = Set(ownAddresses().compactMap { PeerChannel.of($0) })
        let left = hosts.filter { host in PeerChannel.of(host).map(own.contains) ?? true }
        return own.isEmpty || left.isEmpty ? hosts : left
    }

    /// 谁先答就用谁，只有 [preferred] 还没答时再等它一会儿
    private func firstAnswering(_ hosts: [String], preferred: Int?, port: Int) async throws -> String {
        try await withThrowingTaskGroup(of: Event.self) { group in
            defer { group.cancelAll() }
            for (index, host) in hosts.enumerated() {
                group.addTask { [knock] in
                    do {
                        try await knock(host, port)
                        return .answered(index)
                    } catch {
                        return .silent(index, error)
                    }
                }
            }
            var fallback: Int?
            var failures: [Int: any Error] = [:]
            while let event = try await group.next() {
                switch event {
                case .answered(let index):
                    guard let preferred, index != preferred, failures[preferred] == nil else { return hosts[index] }
                    guard fallback == nil else { continue }
                    fallback = index
                    group.addTask {
                        try? await Task.sleep(for: Self.grace)
                        return .graceOver
                    }
                case .silent(let index, let error):
                    failures[index] = error
                    if index == preferred, let fallback { return hosts[fallback] }
                case .graceOver:
                    if let fallback { return hosts[fallback] }
                }
            }
            throw failures[0] ?? URLError(.cannotConnectToHost)
        }
    }

    /// 回 401 unauthorized 的才是 RemoteSync。私网地址会换主人，答话的可能是别的程序
    private static func ask(host: String, port: Int, session: URLSession) async throws {
        let client = HTTPClient(baseURL: { HTTPClient.baseURL(host: host, port: port) }, session: session)
        do {
            _ = try await client.data("GET", Endpoint.info.path, timeout: patience)
        } catch let rejected as HTTPClient.Rejected {
            if rejected.status == 401, rejected.code == ProtocolError.unauthorized.code { return }
            guard rejected.code != nil else { throw URLError(.cannotConnectToHost) }
            throw SendFailure.rejected(status: rejected.status, code: rejected.code, message: rejected.message)
        } catch HTTPClient.Failure.badAddress {
            throw SendFailure.badAddress(host: host, port: port)
        }
        throw URLError(.cannotConnectToHost)
    }
}
