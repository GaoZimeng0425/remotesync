import Foundation
import Testing
@testable import RemoteSyncCore

/// 诊断一台设备能不能连上（SPEC §5.5「设备连接诊断」）。要问外面的两处和链路都换成定死的
@MainActor
@Suite struct ConnectionDiagnosisTests {
    private nonisolated static let host = "pad.tail-net.ts.net"

    /// 给 @Sendable 的闭包记一笔
    private final class Probe<T>: @unchecked Sendable {
        var value: T

        init(_ value: T) {
            self.value = value
        }
    }

    /// 一份本机的 Tailscale 状态：自己，加上对方那一台（[listed] 为假时列表里没有它）
    private nonisolated static func status(backend: String = "Running", online: Bool? = true, lastSeen: String? = nil, listed: Bool = true) throws -> TailscaleStatus {
        var peers = ""
        if listed {
            var device = "\"ID\": \"1\", \"HostName\": \"pad\", \"DNSName\": \"\(Self.host).\", \"OS\": \"android\", \"TailscaleIPs\": [\"100.64.1.8\"], \"CurAddr\": \"\""
            if let online { device += online ? ", \"Online\": true" : ", \"Online\": false" }
            if let lastSeen { device += ", \"LastSeen\": \"\(lastSeen)\"" }
            peers = "\"Peer\": {\"pad\": {\(device)}}"
        }
        let text = """
        {
          "BackendState": "\(backend)",
          "Self": {"ID": "s", "HostName": "mac", "DNSName": "mac.tail-net.ts.net.", "OS": "macOS", "TailscaleIPs": ["100.64.0.1"]},
          \(peers)
        }
        """
        return try TailscaleStatus.parse(Data(text.utf8))
    }

    private nonisolated static func reply() -> Diagnoser.Reply {
        Diagnoser.Reply(info: InfoResponse(deviceName: "平板", port: 57_290), milliseconds: 12)
    }

    private nonisolated static func peer(host: String = host) -> Peer {
        Peer(name: "平板", host: host, port: 57_290, token: Tokens.generate())
    }

    /// Tailscale 的链路，读出来是定死的一份状态 */
    private func link(_ read: @escaping @Sendable () async throws -> TailscaleStatus? = { try Self.status() }) -> any NetworkLink {
        TailscaleLink(read: read)
    }

    private func probes(
        lookup: @escaping @Sendable (String) async throws -> [String] = { _ in ["100.64.1.8"] },
        connect: @escaping @Sendable (Peer, TimeInterval) async throws -> Diagnoser.Reply = { _, _ in
            Diagnoser.Reply(info: InfoResponse(deviceName: "平板", port: 57_290), milliseconds: 12)
        }
    ) -> Diagnoser.Probes {
        Diagnoser.Probes(lookup: lookup, connect: connect)
    }

    @Test func everythingReachableEndsWell() async throws {
        let diagnosis = await Diagnoser.run(peer: Self.peer(), probes: probes(
            lookup: { _ in ["100.64.1.8"] },
            connect: { _, _ in Self.reply() }
        ), link: link { try Self.status(online: true) })

        #expect(diagnosis.steps.map(\.name) == ConnectionDiagnosis.StepName.allCases)
        #expect(diagnosis.steps.map(\.outcome) == [.ok, .ok, .ok, .ok])
        #expect(diagnosis.steps.map(\.detail) == ["已连上", "在线，走中继", "解析到 100.64.1.8", "连得上，12 毫秒，对方是「平板」"])
        #expect(diagnosis.verdict == "能连上，发消息应该没问题。")
    }

    @Test(arguments: [
        ("NeedsLogin", "要重新登录", "这台设备的 Tailscale 需要重新登录。在菜单栏的 Tailscale 里登录后重试"),
        ("Stopped", "没有连上", "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试"),
    ])
    func aLocalTailscaleThatIsNotRunningStopsEverything(backend: String, detail: String, verdict: String) async throws {
        let lookedUp = Probe(false)
        let connected = Probe(false)
        let diagnosis = await Diagnoser.run(peer: Self.peer(), probes: probes(
            lookup: { _ in lookedUp.value = true; return [] },
            connect: { _, _ in connected.value = true; throw SendFailure.transport("不该查到这里") }
        ), link: link { try Self.status(backend: backend) })

        #expect(diagnosis.steps.map(\.outcome) == [.failed, .skipped, .skipped, .skipped])
        #expect(diagnosis.steps.map(\.detail) == [detail, "前面有一步没过，没查", "前面有一步没过，没查", "前面有一步没过，没查"])
        #expect(diagnosis.verdict == verdict)
        #expect(!lookedUp.value)
        #expect(!connected.value)
    }

    @Test(arguments: [
        TailscaleStatus.Failure.executableNotFound, .commandFailed(1), .unexpectedOutput,
    ])
    func anUnreadableLocalTailscaleIsOnlyAWarning(trouble: TailscaleStatus.Failure) async throws {
        let diagnosis = await Diagnoser.run(peer: Self.peer(), probes: probes(), link: TailscaleLink(read: { throw trouble }))

        #expect(diagnosis.steps.map(\.outcome) == [.warning, .skipped, .ok, .ok])
        #expect(diagnosis.steps.map(\.detail) == ["读不到本机的 Tailscale 状态", "读不到本机的 Tailscale 状态，没法查", "解析到 100.64.1.8", "连得上，12 毫秒，对方是「平板」"])
        #expect(diagnosis.verdict == "能连上，发消息应该没问题。")
    }

    @Test func anOfflinePeerIsAWarningAndTheLastStepDecides() async throws {
        let lastSeen = ISO8601DateFormatter().date(from: "2026-12-10T08:30:00Z")
        let offline: @Sendable () async throws -> TailscaleStatus = { try Self.status(online: false, lastSeen: "2026-12-10T08:30:00Z") }
        let reachable = await Diagnoser.run(peer: Self.peer(), probes: probes(), link: link(offline))
        let refused = await Diagnoser.run(peer: Self.peer(), probes: probes(connect: { _, _ in throw URLError(.cannotConnectToHost) }), link: link(offline))
        let timedOut = await Diagnoser.run(peer: Self.peer(), probes: probes(connect: { _, _ in throw URLError(.timedOut) }), link: link(offline))

        #expect(reachable.steps.map(\.outcome) == [.ok, .warning, .ok, .ok])
        #expect(reachable.steps.map(\.detail)[1] == "不在线" + Formatters.lastSeen(lastSeen))
        #expect(reachable.verdict == "能连上，发消息应该没问题。")
        #expect(timedOut.steps.map(\.outcome) == [.ok, .warning, .ok, .failed])
        // 结论和发不出去时的原因走同一个函数，所以对方不在线时说的也是那一句
        #expect(timedOut.verdict == "对方设备在 Tailscale 上不在线" + Formatters.lastSeen(lastSeen) + "。请在对方设备打开 Tailscale 后重试")
        // 地址是通的却被拒，说明那台机器在，只是没开 RemoteSync
        #expect(refused.verdict == "对方多半没有打开 RemoteSync。请在对方设备打开 RemoteSync 后重试")
    }

    @Test func aPeerMissingFromTailscaleIsSkippedNotFailed() async throws {
        let diagnosis = await Diagnoser.run(peer: Self.peer(), probes: probes(), link: link { try Self.status(listed: false) })

        #expect(diagnosis.steps.map(\.outcome) == [.ok, .skipped, .ok, .ok])
        #expect(diagnosis.steps.map(\.detail)[1] == "本机的 Tailscale 列表里没有这台设备")
        #expect(diagnosis.verdict == "能连上，发消息应该没问题。")
    }

    @Test func anAddressIsNotLookedUp() async throws {
        let lookedUp = Probe(false)
        let diagnosis = await Diagnoser.run(peer: Self.peer(host: "100.64.1.8"), probes: probes(
            lookup: { _ in lookedUp.value = true; return [] }
        ), link: link())

        #expect(diagnosis.steps.map(\.outcome) == [.ok, .ok, .skipped, .ok])
        #expect(diagnosis.steps.map(\.detail)[2] == "记的就是 IP")
        #expect(!lookedUp.value)
    }

    @Test(arguments: [false, true])
    func aNameThatDoesNotResolveStopsBeforeConnecting(emptyAnswer: Bool) async throws {
        let connected = Probe(false)
        let askedName = Probe("")
        let diagnosis = await Diagnoser.run(peer: Self.peer(), probes: probes(
            lookup: { name in
                askedName.value = name
                if emptyAnswer { return [] }
                throw URLError(.cannotFindHost)
            },
            connect: { _, _ in connected.value = true; return Self.reply() }
        ), link: link())

        // 结论里写的是对端记的 host
        #expect(askedName.value == "pad.tail-net.ts.net")
        #expect(diagnosis.steps.map(\.outcome) == [.ok, .ok, .failed, .skipped])
        #expect(diagnosis.steps.map(\.detail)[2] == "解析不了这个名字")
        #expect(diagnosis.verdict == "解析不了对方的名字「pad.tail-net.ts.net」。请确认这台设备的 Tailscale 已连接，再检查地址有没有填对")
        #expect(!connected.value)
    }

    enum Trouble: CaseIterable, Sendable {
        case refused, timedOut, nameLost, unauthorized, forbiddenNetwork, transport

        var error: any Error {
            switch self {
            case .refused: URLError(.cannotConnectToHost)
            case .timedOut: URLError(.timedOut)
            case .nameLost: URLError(.dnsLookupFailed)
            case .unauthorized: SendFailure.rejected(status: 401, code: "unauthorized", message: "配对已失效")
            case .forbiddenNetwork: SendFailure.rejected(status: 403, code: "forbidden_network", message: "只接受来自 Tailscale 网络的连接")
            case .transport: SendFailure.transport("证书不对")
            }
        }
    }

    @Test(arguments: Trouble.allCases)
    func connectionTroublesSayWhatWentWrong(trouble: Trouble) async throws {
        let expected: (detail: String, verdict: String)
        switch trouble {
        case .refused:
            expected = ("地址是通的，但那个端口上没有程序在听", "对方多半没有打开 RemoteSync。请在对方设备打开 RemoteSync 后重试")
        case .timedOut:
            expected = ("连不上", "无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线")
        case .nameLost:
            expected = ("连不上", "解析不了对方的名字「pad.tail-net.ts.net」。请确认这台设备的 Tailscale 已连接，再检查地址有没有填对")
        case .unauthorized:
            expected = ("连得上，但对方不认这台设备", "配对已失效，请重新配对")
        case .forbiddenNetwork:
            expected = ("连得上，但对方拒绝了", "对方拒绝了请求：只接受来自 Tailscale 网络的连接")
        case .transport:
            expected = ("连不上", "证书不对")
        }
        let diagnosis = await Diagnoser.run(peer: Self.peer(), probes: probes(connect: { _, _ in throw trouble.error }), link: link())

        #expect(diagnosis.steps.map(\.outcome) == [.ok, .ok, .ok, .failed])
        let last = try #require(diagnosis.steps.last)
        #expect(last.detail == expected.detail)
        #expect(diagnosis.verdict == expected.verdict)
    }

    @Test func connectingWaitsAtMostFiveSeconds() async throws {
        let asked = Probe<TimeInterval?>(nil)
        _ = await Diagnoser.run(peer: Self.peer(), probes: probes(connect: { _, timeout in asked.value = timeout; return Self.reply() }), link: link())

        #expect(asked.value == 5)
        #expect(Diagnoser.connectTimeout == 5)
    }
}

/// `PeerClient.probe` 对着真的接收方走一遍（SPEC §5.5「设备连接诊断」）
@MainActor
@Suite struct ProbeTests {
    @Test func aReachablePeerAnswersItsNameInMilliseconds() async throws {
        let receiver = try Harness(deviceName: "客厅的 Mac")
        let server = HTTPServer(
            routes: receiver.service.routes, options: .init(port: 0, incomingDirectory: receiver.paths.incomingDirectory, bearer: receiver.config.bearer)
        )
        let port = try await server.start()
        defer { Task { await server.stop() } }
        try receiver.peers.upsert(Peer(name: "乙", host: "127.0.0.1", port: 1, token: Tokens.generate()))
        let client = PeerClient(peer: Peer(name: "甲", host: "127.0.0.1", port: port, token: receiver.config.config.token), ownToken: { "" })

        let reply = try await client.probe(timeout: 5)

        #expect(reply.info.deviceName == "客厅的 Mac")
        #expect(reply.info.port == receiver.config.config.port)
        #expect(reply.milliseconds >= 0)
    }

    @Test func aPeerThatDoesNotKnowThisDeviceRejectsTheProbe() async throws {
        let receiver = try Harness(deviceName: "客厅的 Mac")
        let server = HTTPServer(
            routes: receiver.service.routes, options: .init(port: 0, incomingDirectory: receiver.paths.incomingDirectory, bearer: receiver.config.bearer)
        )
        let port = try await server.start()
        defer { Task { await server.stop() } }
        try receiver.peers.upsert(Peer(name: "乙", host: "127.0.0.1", port: 1, token: Tokens.generate()))
        let client = PeerClient(peer: Peer(name: "甲", host: "127.0.0.1", port: port, token: "wrong-token-0123456789-abcdefghi"), ownToken: { "" })

        await #expect(throws: SendFailure.rejected(status: 401, code: "unauthorized", message: "配对已失效")) {
            try await client.probe(timeout: 5)
        }
    }

    @Test func millisecondsAreCountedFromSecondsAndAttoseconds() {
        let start = ContinuousClock.now.advanced(by: .seconds(-3))
        let end = start.advanced(by: .milliseconds(1_500))

        #expect(PeerClient.milliseconds(from: start, to: end) == 1_500)
        #expect(PeerClient.milliseconds(from: end, to: end) == 0)
    }
}

/// 飞连方式下的诊断（SPEC §5.5）：前两步换了标题，第一步看本机有没有私网地址，第二步跳过
@MainActor
@Suite struct FeilianDiagnosisTests {
    private nonisolated static func status(backend: String = "Running") throws -> TailscaleStatus {
        let text = """
        {"BackendState": "\(backend)", "Self": {"ID": "s", "HostName": "mac", "DNSName": "mac.tail-net.ts.net.", "OS": "macOS", "TailscaleIPs": ["100.64.0.1"]}}
        """
        return try TailscaleStatus.parse(Data(text.utf8))
    }

    private func probes(
        lookup: @escaping @Sendable (String) async throws -> [String] = { _ in ["192.168.58.151"] },
        connect: @escaping @Sendable (Peer, TimeInterval) async throws -> Diagnoser.Reply = { _, _ in
            Diagnoser.Reply(info: InfoResponse(deviceName: "平板", port: 57_290), milliseconds: 12)
        }
    ) -> Diagnoser.Probes {
        Diagnoser.Probes(lookup: lookup, connect: connect)
    }

    /// 飞连的链路，本机网卡读出来是定死的 [addresses] */
    private func link(_ addresses: [InterfaceAddress]) -> any NetworkLink {
        ConnectionMode.feilian.link(addresses: { addresses })
    }

    private let peer = Peer(name: "平板", host: "192.168.58.151", port: 57_290, token: Tokens.generate())

    @Test func theFirstStepReadsTheLocalAddressesAndTheSecondIsSkipped() async throws {
        let askedTailscale = Box(false)
        let diagnosis = await Diagnoser.run(
            peer: peer,
            probes: probes(),
            link: ConnectionMode.feilian.link(
                tailscale: { askedTailscale.value = true; return try Self.status() },
                addresses: { [InterfaceAddress(name: "utun5", address: "192.168.58.204")] }
            )
        )
        #expect(!askedTailscale.value)
        #expect(diagnosis.steps.map(\.outcome) == [.ok, .skipped, .skipped, .ok])
        #expect(diagnosis.steps.map(\.detail) == ["已连上", "飞连上查不到对方在不在线", "记的就是 IP", "连得上，12 毫秒，对方是「平板」"])
        #expect(diagnosis.verdict == Diagnoser.allGood)
    }

    @Test func withoutAPrivateAddressTheDiagnosisStopsAtTheFirstStep() async throws {
        let connected = Box(false)
        let diagnosis = await Diagnoser.run(
            peer: peer,
            probes: probes(connect: { _, _ in connected.value = true; throw URLError(.timedOut) }),
            link: link([InterfaceAddress(name: "lo0", address: "127.0.0.1")])
        )
        #expect(diagnosis.steps.map(\.outcome) == [.failed, .skipped, .skipped, .skipped])
        #expect(diagnosis.steps[0].detail == "没有连上")
        #expect(diagnosis.verdict == "这台设备没有连上飞连。请先连上飞连再重试")
        #expect(!connected.value)
    }

    /// 连不上时说的是飞连那一句，tailscale status 即使给到了也不看
    @Test func aFailedConnectionSpeaksFeilian() async throws {
        let diagnosis = await Diagnoser.run(
            peer: peer,
            probes: probes(connect: { _, _ in throw URLError(.timedOut) }),
            link: link([InterfaceAddress(name: "utun5", address: "192.168.58.204")])
        )
        #expect(diagnosis.verdict == "无法连接到对方设备，请确认对方已打开 RemoteSync 且飞连在线")
    }

    @Test func aNameThatDoesNotResolveSpeaksFeilian() async throws {
        let diagnosis = await Diagnoser.run(
            peer: Peer(name: "平板", host: "pad.example.com", port: 57_290, token: Tokens.generate()),
            probes: probes(lookup: { _ in throw URLError(.cannotFindHost) }),
            link: link([InterfaceAddress(name: "utun5", address: "192.168.58.204")])
        )
        #expect(diagnosis.verdict == "解析不了对方的名字「pad.example.com」。请确认这台设备的飞连已连接，再检查地址有没有填对")
    }

    @Test func theFirstTwoTitlesFollowTheLink() {
        let feilian = link([])
        #expect(ConnectionDiagnosis.StepName.localTailscale.title(feilian) == "本机的飞连")
        #expect(ConnectionDiagnosis.StepName.peerOnTailscale.title(feilian) == "对方在飞连上")
        #expect(ConnectionDiagnosis.StepName.nameLookup.title(feilian) == "对方的名字")
        #expect(ConnectionDiagnosis.StepName.remoteSync.title(feilian) == "对方的 RemoteSync")
        let tailscale = TailscaleLink(read: { nil })
        #expect(ConnectionDiagnosis.StepName.localTailscale.title(tailscale) == "本机的 Tailscale")
        #expect(ConnectionDiagnosis.StepName.peerOnTailscale.title(tailscale) == "对方在 Tailscale 上")
    }
}
