import Foundation
import Testing
@testable import RemoteSyncCore

@MainActor
@Suite struct AgentRunnerTests {
    private func reason(_ command: AgentCommand, runner: AgentRunner) async -> String {
        do {
            _ = try await runner.run(command)
            Issue.record("应当失败，却成功了")
            return "却成功了"
        } catch let failure as AgentFailure {
            return failure.reason
        } catch {
            Issue.record("抛出的不是 AgentFailure：\(error)")
            return "抛出的不是 AgentFailure"
        }
    }

    /// 令牌跟着名字走：PeerStore.upsert 把令牌相等也当同一台设备合并，多台对端不能共用一个令牌
    private func peer(_ name: String, platform: String? = nil, host: String = "100.119.43.15", port: Int = 57_290) -> Peer {
        Peer(name: name, host: host, port: port, token: "peer-token-\(name)-0123456789", platform: platform)
    }

    /// 甲乙在回环上互配好，runner 站在甲这边
    struct Duo {
        let host: Harness
        let other: Harness
        let runner: AgentRunner
        let serverA: HTTPServer
        let serverB: HTTPServer

        func stop() async {
            await serverA.stop()
            await serverB.stop()
        }
    }

    private func pair() async throws -> Duo {
        let a = try Harness(deviceName: "甲")
        let b = try Harness(deviceName: "乙")
        let serverA = HTTPServer(routes: a.service.routes, options: .init(port: 0, incomingDirectory: a.paths.incomingDirectory, bearer: a.config.bearer))
        let serverB = HTTPServer(routes: b.service.routes, options: .init(port: 0, incomingDirectory: b.paths.incomingDirectory, bearer: b.config.bearer))
        let portA = try await serverA.start()
        let portB = try await serverB.start()
        try a.config.update { $0.port = portA }
        try b.config.update { $0.port = portB }
        b.service.pairApprover = ScriptedApprover(decision: true)
        let accepted = try await PeerClient.pair(host: "127.0.0.1", port: portB, announcing: a.config.config)
        try a.peers.upsert(Peer(name: "乙", host: "127.0.0.1", port: portB, token: accepted.token))
        return Duo(host: a, other: b, runner: AgentRunner(peers: a.peers, sender: Sender(peers: a.peers, messages: a.messages, link: { TailscaleLink(read: { nil }) })), serverA: serverA, serverB: serverB)
    }

    @Test func listDevicesNamesPlatformAndAddress() async throws {
        let host = try Harness()
        try host.peers.upsert(peer("MacBook Pro", platform: "macOS", host: "100.119.43.15"))
        try host.peers.upsert(peer("Xiaomi Pad 9 Pro Max", platform: "android", host: "xiaomi-pad-9-pro-max.tail31b91.ts.net"))
        // IPv6 的地址要带方括号，不然和端口分不开
        try host.peers.upsert(peer("Linux 台式机", host: "fd7a:115c:a1e0::1a2b"))
        let runner = AgentRunner(peers: host.peers, sender: Sender(peers: host.peers, messages: host.messages, link: { TailscaleLink(read: { nil }) }))
        let text = try await runner.run(.listDevices)
        #expect(text == "MacBook Pro（macOS） 100.119.43.15:57290\nXiaomi Pad 9 Pro Max（android） xiaomi-pad-9-pro-max.tail31b91.ts.net:57290\nLinux 台式机 [fd7a:115c:a1e0::1a2b]:57290")
    }

    @Test func listDevicesWithoutDevicesSaysToPair() async throws {
        let host = try Harness()
        let runner = AgentRunner(peers: host.peers, sender: Sender(peers: host.peers, messages: host.messages, link: { TailscaleLink(read: { nil }) }))
        #expect(await reason(.listDevices, runner: runner) == "还没有已配对的设备，请先在 RemoteSync 里配对")
        #expect(await reason(.sendText(device: "iPad", text: "在吗"), runner: runner) == "还没有已配对的设备，请先在 RemoteSync 里配对")
    }

    @Test func sendTextReachesTheOtherSide() async throws {
        let duo = try await pair()
        defer { Task { await duo.stop() } }
        let text = try await duo.runner.run(.sendText(device: "乙", text: "  你好乙  "))
        let sent = try #require(duo.host.messages.messages.first)
        #expect(text == "已把文字发到「乙」，消息 ID \(sent.id.uuidString)")
        #expect(duo.other.messages.messages.map(\.text) == ["你好乙"])
    }

    @Test func renamedDeviceIsNamedByTheAliasInTheSuccessMessage() async throws {
        let duo = try await pair()
        defer { Task { await duo.stop() } }
        let peer = try #require(duo.host.peers.peers.first)
        try duo.host.peers.rename(id: peer.id, alias: "平板")
        let text = try await duo.runner.run(.sendText(device: "平板", text: "在吗"))
        let sent = try #require(duo.host.messages.messages.first)
        #expect(text == "已把文字发到「平板」，消息 ID \(sent.id.uuidString)")
        #expect(duo.other.messages.messages.map(\.text) == ["在吗"])
    }

    @Test func sendFileReachesTheOtherSide() async throws {
        let duo = try await pair()
        defer { Task { await duo.stop() } }
        let url = makeTempDirectory().appending(path: "年度 报告.pdf")
        let bytes = Data((0 ..< 300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: url)
        let text = try await duo.runner.run(.sendFile(device: nil, path: url.path))
        let received = try #require(duo.other.messages.messages.first)
        // ByteCountFormatter 的 .file 样式按十进制换算
        #expect(text == "已把「年度 报告.pdf」（300 KB）发到「乙」，消息 ID \(received.id.uuidString)")
        #expect(received.mimeType == "application/pdf")
        #expect(try Data(contentsOf: received.fileURL!) == bytes)
        // 省略 device 时用的是甲这边唯一的那台
        #expect(duo.host.peers.peers.map(\.name) == ["乙"])
    }

    @Test func offlinePeerIsReportedWithTheSendFailure() async throws {
        let host = try Harness()
        // 端口 1 上没人听；不能用 57290，那上面可能正跑着用户真实的应用
        try host.peers.upsert(peer("乙", host: "127.0.0.1", port: 1))
        let runner = AgentRunner(peers: host.peers, sender: Sender(peers: host.peers, messages: host.messages, link: { TailscaleLink(read: { nil }) }))
        let url = makeTempDirectory().appending(path: "笔记.txt")
        try Data("你好".utf8).write(to: url)
        let expected = "没发到「乙」：无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线"
        #expect(await reason(.sendText(device: nil, text: "回信"), runner: runner) == expected)
        #expect(await reason(.sendFile(device: nil, path: url.path), runner: runner) == expected)
    }

    @Test func deviceProblemsListTheCandidates() async throws {
        let host = try Harness()
        let runner = AgentRunner(peers: host.peers, sender: Sender(peers: host.peers, messages: host.messages, link: { TailscaleLink(read: { nil }) }))
        // 地址各不相同，否则 PeerStore.upsert 会按同一台设备合并
        try host.peers.upsert(peer("MacBook Pro", host: "100.119.43.15"))
        try host.peers.upsert(peer("Mac mini", host: "100.119.43.16"))
        try host.peers.upsert(peer("Pixel", host: "100.119.43.17"))
        #expect(await reason(.sendText(device: "iPad", text: "在吗"), runner: runner) == "没有叫「iPad」的设备，已配对的是：MacBook Pro、Mac mini、Pixel")
        #expect(await reason(.sendText(device: "mac", text: "在吗"), runner: runner) == "「mac」对上了多台设备：MacBook Pro、Mac mini。请把 device 写得更具体一些")
        #expect(await reason(.sendText(device: nil, text: "在吗"), runner: runner) == "已配对的不止一台：MacBook Pro、Mac mini、Pixel。请用 device 指定一台")
    }

    @Test func filePathMustBeAnExistingFile() async throws {
        let duo = try await pair()
        defer { Task { await duo.stop() } }
        let folder = makeTempDirectory().appending(path: "资料", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(await reason(.sendFile(device: nil, path: "app-debug.apk"), runner: duo.runner) == "path 要写绝对路径，收到的是「app-debug.apk」")
        #expect(await reason(.sendFile(device: nil, path: "/no/such/app-debug.apk"), runner: duo.runner) == "找不到文件「/no/such/app-debug.apk」，请确认路径写对了")
        #expect(await reason(.sendFile(device: nil, path: folder.path), runner: duo.runner) == "「资料」是文件夹，暂不支持发送文件夹，可以先压缩成一个文件再发")
        // 三次都没入队
        #expect(duo.host.messages.messages.isEmpty)
    }

    @Test func blankTextIsNotSent() async throws {
        let duo = try await pair()
        defer { Task { await duo.stop() } }
        #expect(await reason(.sendText(device: nil, text: " \n "), runner: duo.runner) == "要发送的文字去掉首尾空白后是空的")
        #expect(duo.host.messages.messages.isEmpty)
    }

    @Test func listDevicesShowsTheAlias() async throws {
        let host = try Harness()
        var renamed = peer("MacBook Pro", platform: "macOS")
        renamed.alias = "平板"
        try host.peers.upsert(renamed)
        let runner = AgentRunner(peers: host.peers, sender: Sender(peers: host.peers, messages: host.messages, link: { TailscaleLink(read: { nil }) }))
        let text = try await runner.run(.listDevices)
        #expect(text == "平板（macOS） 100.119.43.15:57290")
    }

    @Test func renamedDeviceIsPickedByAliasAndByReportedName() async throws {
        let host = try Harness()
        // 端口 1 上没人听；不能用 57290，那上面可能正跑着用户真实的应用
        var renamed = peer("乙", host: "127.0.0.1", port: 1)
        renamed.alias = "平板"
        try host.peers.upsert(renamed)
        let runner = AgentRunner(peers: host.peers, sender: Sender(peers: host.peers, messages: host.messages, link: { TailscaleLink(read: { nil }) }))
        let expected = "没发到「平板」：无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线"
        #expect(await reason(.sendText(device: "平板", text: "回信"), runner: runner) == expected)
        #expect(await reason(.sendText(device: "乙", text: "回信"), runner: runner) == expected)
    }
}
