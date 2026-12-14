import Foundation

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
        case localTailscale = "本机的 Tailscale"
        case peerOnTailscale = "对方在 Tailscale 上"
        case nameLookup = "对方的名字"
        case remoteSync = "对方的 RemoteSync"

        public var id: Self { self }

        /// 飞连方式下前两步的标题跟着换（SPEC §5.5）
        public func title(_ mode: ConnectionMode) -> String {
            switch (self, mode) {
            case (.localTailscale, .feilian): "本机的飞连"
            case (.peerOnTailscale, .feilian): "对方在飞连上"
            default: rawValue
            }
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

        public init(info: InfoResponse, milliseconds: Int) {
            self.info = info
            self.milliseconds = milliseconds
        }
    }

    /// 诊断要问外面的三处。单测换成定死的
    public struct Probes: Sendable {
        public var tailscale: @Sendable () async throws -> TailscaleStatus
        public var lookup: @Sendable (String) async throws -> [String]
        public var connect: @Sendable (Peer, TimeInterval) async throws -> Reply

        public init(
            tailscale: @escaping @Sendable () async throws -> TailscaleStatus,
            lookup: @escaping @Sendable (String) async throws -> [String],
            connect: @escaping @Sendable (Peer, TimeInterval) async throws -> Reply
        ) {
            self.tailscale = tailscale
            self.lookup = lookup
            self.connect = connect
        }

        public static func live(ownToken: @escaping @Sendable () -> String) -> Probes {
            Probes(
                tailscale: { try await TailscaleStatus.current() },
                lookup: { try await NameLookup.addresses(of: $0) },
                connect: { peer, timeout in try await PeerClient(peer: peer, ownToken: ownToken).probe(timeout: timeout) }
            )
        }
    }

    public static let connectTimeout: TimeInterval = 5
    public static let allGood = "能连上，发消息应该没问题。"
    static let skippedBecauseEarlier = "前面有一步没过，没查"

    /// [addresses] 是此刻本机的网卡地址，飞连方式的第一步按它判；Tailscale 方式下用不上
    public static func run(
        peer: Peer,
        probes: Probes,
        mode: ConnectionMode = .tailscale,
        addresses: [InterfaceAddress] = []
    ) async -> ConnectionDiagnosis {
        var steps: [ConnectionDiagnosis.Step] = []
        var failure: String?
        // 第一步读到的本机状态，最后一步归因还用得上；飞连方式下不读，是 nil
        var status: TailscaleStatus?
        /// 没查到的步骤补成跳过，收尾
        func finish() -> ConnectionDiagnosis {
            for name in ConnectionDiagnosis.StepName.allCases where !steps.contains(where: { $0.name == name }) {
                steps.append(.init(name: name, outcome: .skipped, detail: skippedBecauseEarlier))
            }
            return ConnectionDiagnosis(steps: steps, verdict: failure ?? allGood)
        }

        if mode == .feilian {
            // 不读 tailscale status：本机网卡上一张私网地址都没有，就是没连上飞连
            if LocalAddresses.hasPrivate(addresses) {
                steps.append(.init(name: .localTailscale, outcome: .ok, detail: "已连上"))
            } else {
                steps.append(.init(name: .localTailscale, outcome: .failed, detail: "没有连上"))
                failure = FailureText.feilianNotConnected
                return finish()
            }
            steps.append(.init(name: .peerOnTailscale, outcome: .skipped, detail: "飞连上查不到对方在不在线"))
        } else {
            // 读不出来不算败：后面两步不靠它，照样查得下去
            do {
                status = try await probes.tailscale()
                if let trouble = FailureText.localTrouble(backendState: status?.backendState) {
                    steps.append(.init(name: .localTailscale, outcome: .failed, detail: status?.backendState == "NeedsLogin" ? "要重新登录" : "没有连上"))
                    failure = trouble
                } else {
                    steps.append(.init(name: .localTailscale, outcome: .ok, detail: "已连上"))
                }
            } catch {
                steps.append(.init(name: .localTailscale, outcome: .warning, detail: "读不到本机的 Tailscale 状态"))
            }
            if failure != nil { return finish() }

            if let status {
                let presence = status.presence(forHost: peer.host, addresses: peer.addresses)
                // 不在线只是提醒：Tailscale 把几分钟没动静的设备也记成不在线，连不连得上由最后一步说了算
                switch presence {
                case .unknown:
                    steps.append(.init(name: .peerOnTailscale, outcome: .skipped, detail: "本机的 Tailscale 列表里没有这台设备"))
                case .online:
                    steps.append(.init(name: .peerOnTailscale, outcome: .ok, detail: presence.description))
                case .offline:
                    steps.append(.init(name: .peerOnTailscale, outcome: .warning, detail: presence.description))
                case .reachable, .unreachable:
                    // 这两种只有飞连的打招呼给得出，这一步读的是 Tailscale，到不了这里
                    steps.append(.init(name: .peerOnTailscale, outcome: .skipped, detail: presence.description))
                }
            } else {
                steps.append(.init(name: .peerOnTailscale, outcome: .skipped, detail: "读不到本机的 Tailscale 状态，没法查"))
            }
        }

        if NetPolicy.isIPAddress(peer.host) {
            steps.append(.init(name: .nameLookup, outcome: .skipped, detail: "记的就是 IP"))
        } else {
            let addresses = try? await probes.lookup(peer.host)
            if let addresses, !addresses.isEmpty {
                steps.append(.init(name: .nameLookup, outcome: .ok, detail: "解析到 " + addresses.joined(separator: "、")))
            } else {
                steps.append(.init(name: .nameLookup, outcome: .failed, detail: "解析不了这个名字"))
                failure = FailureText.nameNotResolved(peer.host, mode: mode)
            }
        }
        if failure != nil { return finish() }

        do {
            let reply = try await probes.connect(peer, connectTimeout)
            steps.append(.init(name: .remoteSync, outcome: .ok, detail: "连得上，\(reply.milliseconds) 毫秒，对方是「\(reply.info.deviceName)」"))
        } catch {
            let trouble = connectionTrouble(error, host: peer.host, status: status, mode: mode, hasPrivateAddress: LocalAddresses.hasPrivate(addresses))
            steps.append(.init(name: .remoteSync, outcome: .failed, detail: trouble.detail))
            failure = trouble.verdict
        }
        return finish()
    }

    /// 连对方那一步没走通时，这一步的说明和结论。连接被拒说得最具体：机器是通的，端口上没有程序在听
    static func connectionTrouble(
        _ error: any Error,
        host: String,
        status: TailscaleStatus?,
        mode: ConnectionMode = .tailscale,
        hasPrivateAddress: Bool = true
    ) -> (detail: String, verdict: String) {
        // 飞连方式下不问 Tailscale，状态一律不算数
        let tailscale = mode == .tailscale ? status : nil
        if case let SendFailure.rejected(code, _, _) = error {
            if code == 401 {
                return ("连得上，但对方不认这台设备", FailureText.pairingExpired)
            }
            return ("连得上，但对方拒绝了", FailureText.describe(error, host: host, status: tailscale, mode: mode, hasPrivateAddress: hasPrivateAddress))
        }
        if let urlError = error as? URLError, urlError.errorCode == NSURLErrorCannotConnectToHost {
            return ("地址是通的，但那个端口上没有程序在听", FailureText.notListening)
        }
        return ("连不上", FailureText.describe(error, host: host, status: tailscale, mode: mode, hasPrivateAddress: hasPrivateAddress))
    }
}
