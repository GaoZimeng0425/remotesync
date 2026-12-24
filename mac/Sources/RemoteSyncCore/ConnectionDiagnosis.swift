import Foundation
import RemoteLinkCore

/// 诊断一台设备能不能连上的结果（SPEC §5.5「设备连接诊断」）。只查不改
public struct ConnectionDiagnosis: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case ok
        /// 查到了值得说的事，但挡路的不是它
        case warning
        case failed
        case skipped
    }

    public enum StepName: String, Sendable, CaseIterable, Identifiable {
        case localNetworks = "本机的网络"
        case peerOnTailscale = "对方在 Tailscale 上"
        case nameLookup = "对方的名字"
        case remoteSync = "对方的 RemoteSync"

        public var id: Self { self }
    }

    /// 一步查出来的事。[verdict] 是这一步没过时结论里该说的那句；过了、只是提醒、没查是 nil
    public struct Finding: Equatable, Sendable {
        public let outcome: Outcome
        public let detail: String
        public let verdict: String?

        public init(outcome: Outcome, detail: String, verdict: String? = nil) {
            self.outcome = outcome
            self.detail = detail
            self.verdict = verdict
        }
    }

    public struct Step: Equatable, Sendable, Identifiable {
        public let name: StepName
        public let outcome: Outcome
        public let detail: String
        public var id: StepName { name }

        public init(name: StepName, outcome: Outcome, detail: String) {
            self.name = name
            self.outcome = outcome
            self.detail = detail
        }
    }

    public let steps: [Step]
    /// 第一个败的那一步给出的原因和该怎么办；都没败是能连上
    public let verdict: String

    public init(steps: [Step], verdict: String) {
        self.steps = steps
        self.verdict = verdict
    }
}

public enum Diagnoser {
    public struct Reply: Sendable {
        public let info: InfoResponse
        public let milliseconds: Int
        /// 走的是对方的哪个地址
        public let host: String

        public init(info: InfoResponse, milliseconds: Int, host: String) {
            self.info = info
            self.milliseconds = milliseconds
            self.host = host
        }
    }

    /// 诊断要问外面的两处，本机的情况由链路回答。单测换成定死的
    public struct Probes: Sendable {
        public var lookup: @Sendable (String) async throws -> [String]
        public var connect: @Sendable (Peer, TimeInterval) async throws -> Reply

        public init(
            lookup: @escaping @Sendable (String) async throws -> [String],
            connect: @escaping @Sendable (Peer, TimeInterval) async throws -> Reply
        ) {
            self.lookup = lookup
            self.connect = connect
        }

        /// 每次都从头挑一个地址，不用发消息那边记着的
        public static func live(
            ownToken: @escaping @Sendable () -> String, ownAddresses: @escaping @Sendable () -> [String] = { [] }
        ) -> Probes {
            Probes(
                lookup: { try await NameLookup.addresses(of: $0) },
                connect: { peer, timeout in
                    try await PeerClient(peer: peer, ownToken: ownToken, routes: PeerRoutes(ownAddresses: ownAddresses)).probe(timeout: timeout)
                }
            )
        }
    }

    public static let connectTimeout: TimeInterval = 5
    public static let allGood = "能连上，发消息应该没问题。"
    static let skippedBecauseEarlier = "前面有一步没过，没查"

    /// [link] 是本机此刻的链路：前两步问它，最后一步归因也问它（SPEC §5.5）
    public static func run(peer: Peer, probes: Probes, link: NetworkLink = NetworkLink()) async -> ConnectionDiagnosis {
        var steps: [ConnectionDiagnosis.Step] = []
        var failure: String?
        /// 没查到的步骤补成跳过，收尾
        func finish() -> ConnectionDiagnosis {
            for name in ConnectionDiagnosis.StepName.allCases where !steps.contains(where: { $0.name == name }) {
                steps.append(.init(name: name, outcome: .skipped, detail: skippedBecauseEarlier))
            }
            return ConnectionDiagnosis(steps: steps, verdict: failure ?? allGood)
        }

        let local = [ConnectionDiagnosis.StepName.localNetworks, .peerOnTailscale]
        for (name, finding) in zip(local, await link.localSteps(for: peer)) {
            steps.append(.init(name: name, outcome: finding.outcome, detail: finding.detail))
            if let verdict = finding.verdict {
                failure = verdict
                return finish()
            }
        }

        if NetAddress(peer.host) != nil {
            steps.append(.init(name: .nameLookup, outcome: .skipped, detail: "记的就是 IP"))
        } else {
            let addresses = try? await probes.lookup(peer.host)
            if let addresses, !addresses.isEmpty {
                steps.append(.init(name: .nameLookup, outcome: .ok, detail: "解析到 " + addresses.joined(separator: "、")))
            } else {
                // 还有别的地址可走时，名字解析不了挡不住路
                let hasOthers = peer.candidates.contains { $0 != HostName.canonical(peer.host) }
                steps.append(.init(name: .nameLookup, outcome: hasOthers ? .warning : .failed, detail: "解析不了这个名字"))
                if !hasOthers { failure = FailureText.nameNotResolved(peer.host) }
            }
        }
        if failure != nil { return finish() }

        do {
            let reply = try await probes.connect(peer, connectTimeout)
            steps.append(.init(name: .remoteSync, outcome: .ok, detail: "连得上，\(reply.milliseconds) 毫秒，走的是 \(reply.host)，对方是「\(reply.info.deviceName)」"))
        } catch {
            let trouble = await connectionTrouble(error, hosts: peer.candidates, link: link)
            steps.append(.init(name: .remoteSync, outcome: .failed, detail: trouble.detail))
            failure = trouble.verdict
        }
        return finish()
    }

    /// 连对方那一步没走通时，这一步的说明和结论。连接被拒说得最具体：机器是通的，端口上没有程序在听
    static func connectionTrouble(_ error: any Error, hosts: [String], link: NetworkLink) async -> (detail: String, verdict: String) {
        if case let SendFailure.rejected(code, _, _) = error {
            if code == 401 {
                return ("连得上，但对方不认这台设备", FailureText.pairingExpired)
            }
            let said = await FailureText.describe(error, hosts: hosts, link: link)
            return ("连得上，但对方拒绝了", said)
        }
        if let urlError = error as? URLError, urlError.errorCode == NSURLErrorCannotConnectToHost {
            return ("地址是通的，但那个端口上没有程序在听", FailureText.notListening)
        }
        let said = await FailureText.describe(error, hosts: hosts, link: link)
        return ("连不上", said)
    }
}
