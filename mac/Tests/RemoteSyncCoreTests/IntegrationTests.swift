import Foundation
import Testing
@testable import RemoteSyncCore

@MainActor
@Suite struct EndToEndTests {
    struct Duo {
        let host: Harness
        let server: HTTPServer
        let port: Int
    }

    /// 接收方起在随机端口上，并把配置里的端口改成实际端口
    func startServer(_ harness: Harness) async throws -> Duo {
        let server = HTTPServer(routes: harness.service.routes, options: .init(port: 0, incomingDirectory: harness.paths.incomingDirectory, bearer: harness.config.bearer))
        let port = try await server.start()
        try harness.config.update { $0.port = port }
        return Duo(host: harness, server: server, port: port)
    }

    func settled(_ store: MessageStore, id: UUID) -> Bool {
        switch store.find(id: id)?.state {
        case .delivered, .failed: true
        default: false
        }
    }

    func state(_ store: MessageStore, id: UUID) -> DeliveryState? {
        store.find(id: id)?.state
    }

    @Test func pairingThenTextThenFileOverLoopback() async throws {
        let host = try Harness(deviceName: "甲")
        let a = try await startServer(host)
        defer { Task { await a.server.stop() } }

        // 乙发起配对，甲的确认框弹出后用户点同意
        let configB = LocalConfig(deviceName: "乙", port: 1)
        let pairing = Task { try await PeerClient.pair(host: "127.0.0.1", port: a.port, announcing: configB) }
        try await waitUntil { host.pairing.pending != nil }
        #expect(host.pairing.pending?.request.deviceName == "乙")
        host.pairing.resolve(true)
        let accepted = try await pairing.value
        #expect(accepted == PairResponse(deviceName: "甲", port: a.port, token: host.config.config.token))

        let clientB = PeerClient(peer: Peer(name: "甲", host: "127.0.0.1", port: a.port, token: accepted.token), ownToken: { configB.token })
        let text = TextPayload(text: "来自乙的问候")
        let receipt = try await clientB.sendText(text)
        let receivedText = try #require(host.messages.find(id: text.id))
        #expect(receipt == receivedText.receipt)
        #expect(receipt.id == text.id)
        #expect(receivedText.text == "来自乙的问候")

        let fileURL = makeTempDirectory().appending(path: "年度 报告.pdf")
        let bytes = Data((0 ..< 300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: fileURL)
        let progress = Box<[(sent: Int64, total: Int64)]>([])
        let meta = FileMeta(fileName: "年度 报告.pdf", mimeType: "application/pdf", fileSize: Int64(bytes.count))
        _ = try await clientB.sendFile(meta, fileURL: fileURL) { sent, total in progress.value.append((sent, total)) }
        let received = try #require(host.messages.find(id: meta.id))
        #expect(received.direction == .received)
        #expect(received.fileSize == Int64(bytes.count))
        #expect(received.mimeType == "application/pdf")
        #expect(try Data(contentsOf: received.fileURL!) == bytes)
        // 速度的具体数值跟着机器快慢走，不在这里断言
        #expect(progress.value.map { $0.sent } == progress.value.map { $0.sent }.sorted())
        #expect(progress.value.last?.sent == Int64(bytes.count))

        // 甲 → 乙：甲按配对时记下的地址回信，乙没有在听，失败原因要能看懂
        let peerB = try #require(host.peers.peers.first)
        #expect(peerB.port == 1)
        let senderA = Sender(peers: host.peers, messages: host.messages, link: { TailscaleLink(read: { nil }) })
        try senderA.sendText("回信", to: peerB.id)
        let reply = try #require(host.messages.messages.first { $0.direction == .sent })
        try await waitUntil { settled(host.messages, id: reply.id) }
        #expect(state(host.messages, id: reply.id) == .failed(message: "无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线"))
    }

    @Test func bothSidesRunServersAndExchange() async throws {
        let hostA = try Harness(deviceName: "甲")
        let hostB = try Harness(deviceName: "乙")
        let a = try await startServer(hostA)
        let b = try await startServer(hostB)
        defer { Task { await a.server.stop(); await b.server.stop() } }
        // 乙那边的确认框由脚本替用户点同意
        hostB.service.pairApprover = ScriptedApprover(decision: true)

        let accepted = try await PeerClient.pair(host: "127.0.0.1", port: b.port, announcing: hostA.config.config)
        #expect(accepted.port == b.port)
        let peerB = Peer(name: "乙", host: "127.0.0.1", port: b.port, token: accepted.token)
        try hostA.peers.upsert(peerB)
        #expect(hostB.peers.peer(matchingAddress: "127.0.0.1")?.name == "甲")
        #expect(hostB.peers.peers[0].port == a.port)

        let senderA = Sender(peers: hostA.peers, messages: hostA.messages, link: { TailscaleLink(read: { nil }) })
        try senderA.sendText("你好乙", to: peerB.id)
        let question = try #require(hostA.messages.messages.last)
        try await waitUntil { settled(hostA.messages, id: question.id) }
        #expect(state(hostA.messages, id: question.id) == .delivered)
        #expect(hostB.messages.messages.map(\.text) == ["你好乙"])

        let peerA = try #require(hostB.peers.peers.first)
        let senderB = Sender(peers: hostB.peers, messages: hostB.messages, link: { TailscaleLink(read: { nil }) })
        try senderB.sendText("你好甲", to: peerA.id)
        try await waitUntil { hostA.messages.messages.count == 2 }
        try await waitUntil { settled(hostB.messages, id: hostB.messages.messages[0].id) }
        #expect(hostA.messages.messages.last?.text == "你好甲")
        #expect(hostA.messages.messages.last?.direction == .received)
    }

    @Test func receivedFileKeepsTheSendersModificationDate() async throws {
        let hostA = try Harness(deviceName: "甲")
        let hostB = try Harness(deviceName: "乙")
        let b = try await startServer(hostB)
        defer { Task { await b.server.stop() } }
        hostB.service.pairApprover = ScriptedApprover(decision: true)
        let accepted = try await PeerClient.pair(host: "127.0.0.1", port: b.port, announcing: hostA.config.config)
        let peerB = Peer(name: "乙", host: "127.0.0.1", port: b.port, token: accepted.token)
        try hostA.peers.upsert(peerB)

        let fileURL = makeTempDirectory().appending(path: "旧文档.pdf")
        try Data(repeating: 7, count: 4096).write(to: fileURL)
        // 2020-01-02 03:04:05 UTC
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_577_934_245)], ofItemAtPath: fileURL.path
        )
        let senderA = Sender(peers: hostA.peers, messages: hostA.messages, link: { TailscaleLink(read: { nil }) })
        let id = try senderA.sendFile(at: fileURL, to: peerB.id)
        try await waitUntil { settled(hostA.messages, id: id) }
        #expect(state(hostA.messages, id: id) == .delivered)

        let received = try #require(hostB.messages.find(id: id))
        let url = try #require(received.fileURL)
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
        let stored = try #require(values.contentModificationDate)
        #expect(abs(stored.timeIntervalSince1970 - 1_577_934_245) < 1)
    }

    /// 旧版本发的请求里没有这个字段，接收方什么都不设
    @Test func receivedFileWithoutAModificationDateIsDatedNow() async throws {
        let host = try Harness(deviceName: "甲")
        let a = try await startServer(host)
        defer { Task { await a.server.stop() } }
        try host.peers.upsert(Peer(name: "乙", host: "127.0.0.1", port: 1, token: "乙的令牌"))
        let clientB = PeerClient(peer: Peer(name: "甲", host: "127.0.0.1", port: a.port, token: host.config.config.token), ownToken: { "" })

        let fileURL = makeTempDirectory().appending(path: "旧文档.pdf")
        try Data(repeating: 7, count: 4096).write(to: fileURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_577_934_245)], ofItemAtPath: fileURL.path
        )
        let meta = FileMeta(fileName: "旧文档.pdf", mimeType: "application/pdf", fileSize: 4096)
        let before = Date()
        _ = try await clientB.sendFile(meta, fileURL: fileURL)

        let received = try #require(host.messages.find(id: meta.id))
        let url = try #require(received.fileURL)
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
        let stored = try #require(values.contentModificationDate)
        #expect(abs(stored.timeIntervalSince(before)) < 60)
    }

    @Test func pairingByHostnameStillRecognizesThePeerLater() async throws {
        let initiator = try Harness(deviceName: "甲")
        let responder = try Harness(deviceName: "乙")
        // 甲先起服务端：它向乙报的端口得是真的，乙才连得回来
        let a = try await startServer(initiator)
        let b = try await startServer(responder)
        defer { Task { await a.server.stop(); await b.server.stop() } }
        responder.service.pairApprover = ScriptedApprover(decision: true)

        let stored = try await PeerClient.initiate(
            host: "localhost", port: b.port, announcing: initiator.config.config, peers: initiator.peers
        )
        #expect(stored.host == "localhost")

        let peerA = try #require(responder.peers.peers.first)
        let senderB = Sender(peers: responder.peers, messages: responder.messages, link: { TailscaleLink(read: { nil }) })
        try senderB.sendText("你好甲", to: peerA.id)
        let greeting = try #require(responder.messages.messages.first)
        try await waitUntil { settled(responder.messages, id: greeting.id) }
        #expect(state(responder.messages, id: greeting.id) == .delivered)
        #expect(initiator.messages.messages.map(\.text) == ["你好甲"])
    }

    @Test func pairingResolvesTheNameWhenTheListHasNoAddress() async throws {
        let initiator = try Harness(deviceName: "甲")
        let responder = try Harness(deviceName: "乙")
        let a = try await startServer(initiator)
        let b = try await startServer(responder)
        defer { Task { await a.server.stop(); await b.server.stop() } }
        responder.service.pairApprover = ScriptedApprover(decision: true)

        let stored = try await PeerClient.initiate(
            host: "localhost", port: b.port, announcing: initiator.config.config, addresses: [], peers: initiator.peers
        )
        #expect(stored.addresses?.contains("127.0.0.1") == true)
    }

    @Test func senderTrimsRecordsStatesAndExplainsRejection() async throws {
        let host = try Harness(deviceName: "甲")
        let a = try await startServer(host)
        defer { Task { await a.server.stop() } }
        host.service.pairApprover = ScriptedApprover(decision: true)
        let accepted = try await PeerClient.pair(host: "127.0.0.1", port: a.port, announcing: LocalConfig(deviceName: "乙"))

        let messagesB = MessageStore(fileURL: makeTempDirectory().appending(path: "m.json"))
        let peersB = PeerStore(fileURL: makeTempDirectory().appending(path: "p.json"))
        let peerA = Peer(name: "甲", host: "127.0.0.1", port: a.port, token: accepted.token)
        try peersB.upsert(peerA)
        let asked = Box(0)
        let senderB = Sender(peers: peersB, messages: messagesB, link: {
            TailscaleLink(read: {
                asked.value += 1
                return nil
            })
        })

        try senderB.sendText("  带空白  ", to: peerA.id)
        let sent = try #require(messagesB.messages.first)
        #expect(sent.text == "带空白")
        #expect(sent.state == .queued)
        try await waitUntil { settled(messagesB, id: sent.id) }
        #expect(state(messagesB, id: sent.id) == .delivered)
        #expect(host.messages.messages.map(\.text) == ["带空白"])

        var wrongToken = peerA
        wrongToken.token = Tokens.generate()
        try peersB.upsert(wrongToken)
        try senderB.sendText("冒充", to: peerA.id)
        let rejected = try #require(messagesB.messages.last)
        try await waitUntil { settled(messagesB, id: rejected.id) }
        #expect(state(messagesB, id: rejected.id) == .failed(message: "配对已失效，请重新配对"))
        #expect(host.messages.messages.count == 1)
        // 对方明确拒绝的失败不去问 Tailscale，那和它无关。前面送成了的那条也不问
        #expect(asked.value == 0)

        #expect(throws: SenderError.self) { try senderB.sendFile(at: makeTempDirectory(), to: peerA.id) }
        try senderB.sendText("   \n ", to: peerA.id)
        #expect(throws: SenderError.unknownPeer) { try senderB.sendText("给陌生人", to: UUID()) }
        #expect(messagesB.messages.count == 2)
    }

    @Test func retryResendsFailedMessage() async throws {
        let host = try Harness(deviceName: "甲")
        // 对端没上线时发一条，必然失败
        let messagesB = MessageStore(fileURL: makeTempDirectory().appending(path: "m.json"))
        let peersB = PeerStore(fileURL: makeTempDirectory().appending(path: "p.json"))
        let peerA = Peer(name: "甲", host: "127.0.0.1", port: 1, token: Tokens.generate())
        try peersB.upsert(peerA)
        let senderB = Sender(peers: peersB, messages: messagesB, link: { TailscaleLink(read: { nil }) })
        try senderB.sendText("等等我", to: peerA.id)
        let failed = try #require(messagesB.messages.first)
        try await waitUntil { settled(messagesB, id: failed.id) }
        guard case .failed = state(messagesB, id: failed.id) else { Issue.record("对端没上线时应当失败"); return }

        host.service.pairApprover = ScriptedApprover(decision: true)
        let a = try await startServer(host)
        defer { Task { await a.server.stop() } }
        let accepted = try await PeerClient.pair(host: "127.0.0.1", port: a.port, announcing: LocalConfig(deviceName: "乙"))
        var rePaired = peerA
        rePaired.port = a.port
        rePaired.token = accepted.token
        try peersB.upsert(rePaired)
        senderB.retry(id: failed.id)
        try await waitUntil { settled(messagesB, id: failed.id) }
        #expect(state(messagesB, id: failed.id) == .delivered)
        #expect(host.messages.messages.map(\.text) == ["等等我"])
    }

    @Test func rawHTTPRequestsSeeTheProtocol() async throws {
        let host = try Harness(deviceName: "甲")
        let a = try await startServer(host)
        defer { Task { await a.server.stop() } }
        let base = "http://127.0.0.1:\(a.port)"
        // /v1/info 也要认对端：回环上这条对端就是「不带头、来源地址对得上」的那条路
        try host.peers.upsert(Peer(name: "乙", host: "127.0.0.1", port: 1, token: Tokens.generate()))

        var info = URLRequest(url: try #require(URL(string: "\(base)/v1/info")))
        #expect(try await send(info).status == 401)

        info.setValue("Bearer \(host.config.config.token)", forHTTPHeaderField: "Authorization")
        let ok = try await send(info)
        #expect(ok.status == 200)
        #expect(ok.headers["content-type"] == Wire.contentType)
        #expect(try JSONDecoder().decode(InfoResponse.self, from: ok.data) == InfoResponse(deviceName: "甲", port: a.port))

        // 配对不带令牌也能到业务层：没有确认框时回 409
        host.service.pairApprover = nil
        var pair = URLRequest(url: try #require(URL(string: "\(base)/v1/pair")))
        pair.httpMethod = "POST"
        pair.httpBody = try Wire.encode(PairRequest(deviceName: "乙", port: 1, token: Tokens.generate()))
        let pending = try await send(pair)
        #expect(pending.status == 409)
        #expect(try JSONDecoder().decode(ErrorResponse.self, from: pending.data).error == "not_in_foreground")

        #expect(try await send(URLRequest(url: try #require(URL(string: "\(base)/nope")))).status == 404)

        // 文本体超限：照收完再回 413，连接还能继续用
        var big = URLRequest(url: try #require(URL(string: "\(base)/v1/messages")))
        big.httpMethod = "POST"
        big.setValue("Bearer \(host.config.config.token)", forHTTPHeaderField: "Authorization")
        big.httpBody = Data(repeating: 0x20, count: Endpoint.textLimit + 1)
        #expect(try await send(big).status == 413)
        let again = try await send(info)
        #expect(again.status == 200)
    }

    /// Mac 自己不提供取截图的三个端点：带对的令牌也回 404 not_found（SPEC §3.2）
    @Test func screenshotPathsAreUnknownOnTheMacSide() async throws {
        let host = try Harness(deviceName: "甲")
        let a = try await startServer(host)
        defer { Task { await a.server.stop() } }
        let base = "http://127.0.0.1:\(a.port)"
        let token = host.config.config.token

        var list = URLRequest(url: try #require(URL(string: "\(base)\(Endpoint.screenshotList.path)")))
        list.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let listed = try await send(list)
        #expect(listed.status == 404)
        #expect(try JSONDecoder().decode(ErrorResponse.self, from: listed.data).error == "not_found")

        var thumbnail = URLRequest(url: try #require(URL(string: "\(base)\(Endpoint.screenshotThumbnail.path(id: "7"))")))
        thumbnail.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let thumb = try await send(thumbnail)
        #expect(thumb.status == 404)
        #expect(try JSONDecoder().decode(ErrorResponse.self, from: thumb.data).error == "not_found")

        var fetch = URLRequest(url: try #require(URL(string: "\(base)\(Endpoint.screenshotFetch.path(id: "7"))")))
        fetch.httpMethod = "POST"
        fetch.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let fetched = try await send(fetch)
        #expect(fetched.status == 404)
        #expect(try JSONDecoder().decode(ErrorResponse.self, from: fetched.data).error == "not_found")
    }
}

@MainActor
@Suite struct SenderOutcomeTests {
    private func settled(_ store: MessageStore, id: UUID) -> Bool {
        switch store.find(id: id)?.state {
        case .delivered, .failed: true
        default: false
        }
    }

    @Test func outcomeReturnsTheFailureReasonWhenPeerIsDown() async throws {
        let host = try Harness(deviceName: "甲")
        let peer = Peer(name: "乙", host: "127.0.0.1", port: 1, token: Tokens.generate())
        try host.peers.upsert(peer)
        let sender = Sender(peers: host.peers, messages: host.messages, link: { TailscaleLink(read: { nil }) })
        try sender.sendText("回信", to: peer.id)
        let message = try #require(host.messages.messages.first)
        try await waitUntil { settled(host.messages, id: message.id) }
        let outcome = await sender.outcome(of: message.id)
        #expect(outcome == .failed(reason: "无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线"))
    }

    @Test func outcomeReturnsDeliveredOverLoopback() async throws {
        let hostA = try Harness(deviceName: "甲")
        let hostB = try Harness(deviceName: "乙")
        let serverA = HTTPServer(routes: hostA.service.routes, options: .init(port: 0, incomingDirectory: hostA.paths.incomingDirectory, bearer: hostA.config.bearer))
        let serverB = HTTPServer(routes: hostB.service.routes, options: .init(port: 0, incomingDirectory: hostB.paths.incomingDirectory, bearer: hostB.config.bearer))
        let portA = try await serverA.start()
        let portB = try await serverB.start()
        defer { Task { await serverA.stop(); await serverB.stop() } }
        try hostA.config.update { $0.port = portA }
        try hostB.config.update { $0.port = portB }
        hostB.service.pairApprover = ScriptedApprover(decision: true)
        let accepted = try await PeerClient.pair(host: "127.0.0.1", port: portB, announcing: hostA.config.config)
        let peerB = Peer(name: "乙", host: "127.0.0.1", port: portB, token: accepted.token)
        try hostA.peers.upsert(peerB)

        let senderA = Sender(peers: hostA.peers, messages: hostA.messages, link: { TailscaleLink(read: { nil }) })
        try senderA.sendText("你好乙", to: peerB.id)
        let message = try #require(hostA.messages.messages.first)
        let outcome = await senderA.outcome(of: message.id)
        #expect(outcome == .delivered)
        #expect(hostB.messages.messages.map(\.text) == ["你好乙"])
    }

    @Test func deletedMessagesCountAsFailure() async throws {
        let host = try Harness(deviceName: "甲")
        let sender = Sender(peers: host.peers, messages: host.messages, link: { TailscaleLink(read: { nil }) })
        let outcome = await sender.outcome(of: UUID())
        #expect(outcome == .failed(reason: "消息已被删除，不再等待发送结果"))
    }
}
