import Foundation
import Testing
@testable import RemoteSyncCore

/// 直接拿构造好的请求打 Router，覆盖准入、鉴权和每条错误分支
@MainActor
@Suite struct RouterTests {
    func request(_ method: String, _ path: String, token: String? = nil, body: Data? = nil, host: String = "100.64.1.1") -> HTTPRequest {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        return HTTPRequest(method: method, path: path, headers: headers, body: body, remoteHost: host)
    }

    @Test func rejectsConnectionsFromOutsideTailscale() async throws {
        let h = try Harness()
        for host in ["192.168.1.5", nil] {
            let response = await Router.handle(request("GET", "/v1/info", token: h.config.config.token, host: host ?? ""), receiver: h.service)
            #expect(response.status == 403)
        }
    }

    @Test func requiresBearerToken() async throws {
        let h = try Harness()
        for headers in [["authorization": "Basic abc"], ["authorization": "Bearer"], [:]] {
            let response = await Router.handle(HTTPRequest(method: "GET", path: "/v1/info", headers: headers, remoteHost: "100.64.1.1"), receiver: h.service)
            #expect(response.status == 401)
            #expect(try Wire.decode(ErrorResponse.self, from: response.body).error == "unauthorized")
        }
    }

    @Test func infoEchoesDeviceName() async throws {
        let h = try Harness()
        // /v1/info 也要认对端（SPEC §3.1）：来源地址对得上才告诉它这台设备在听
        try h.registerPeer(host: "100.64.1.1")
        let response = await Router.handle(request("GET", "/v1/info", token: h.config.config.token), receiver: h.service)
        #expect(response.status == 200)
        #expect(try Wire.decode(InfoResponse.self, from: response.body) == InfoResponse(deviceName: "接收方", port: 57_290))
        #expect(response.headers["content-type"] == Wire.contentType)
    }

    @Test func pairNeedsAnApprover() async throws {
        let h = try Harness()
        // 没有人能替用户点同意（例如界面还没起来）
        h.service.pairApprover = nil
        let body = try Wire.encode(PairRequest(deviceName: "发起方", port: 2, token: Tokens.generate()))
        let response = await Router.handle(request("POST", "/v1/pair", body: body), receiver: h.service)
        #expect(response.status == 409)
        #expect(try Wire.decode(ErrorResponse.self, from: response.body).error == "not_in_foreground")
    }

    @Test(arguments: [PairRequest(deviceName: "", port: 2, token: Tokens.generate()),
                      PairRequest(deviceName: "A", port: 70_000, token: Tokens.generate()),
                      PairRequest(deviceName: "A", port: 2, token: "太短")])
    func pairRejectsIncompleteRequests(bad: PairRequest) async throws {
        let h = try Harness()
        h.service.pairApprover = ScriptedApprover(decision: true)
        let response = await Router.handle(request("POST", "/v1/pair", body: try Wire.encode(bad)), receiver: h.service)
        #expect(response.status == 400)
        #expect(h.peers.peers.isEmpty)
    }

    @Test func declinedPairingIsNotRecorded() async throws {
        let h = try Harness()
        h.service.pairApprover = ScriptedApprover(decision: false)
        let body = try Wire.encode(PairRequest(deviceName: "发起方", port: 2, token: Tokens.generate()))
        let response = await Router.handle(request("POST", "/v1/pair", body: body), receiver: h.service)
        #expect(response.status == 403)
        #expect(try Wire.decode(ErrorResponse.self, from: response.body).error == "declined")
        #expect(h.peers.peers.isEmpty)
    }

    @Test func acceptedPairingStoresRequesterAndReturnsOwnToken() async throws {
        let h = try Harness()
        let approver = RecordingApprover(decision: true)
        h.service.pairApprover = approver
        h.service.peerResolver = { address in
            address == "100.64.1.1" ? .init(host: "pad.tail.ts.net", platform: "android") : nil
        }
        let pairRequest = PairRequest(deviceName: "发起方", port: 2, token: Tokens.generate())
        let response = await Router.handle(request("POST", "/v1/pair", body: try Wire.encode(pairRequest)), receiver: h.service)

        #expect(response.status == 200)
        #expect(try Wire.decode(PairResponse.self, from: response.body) == PairResponse(deviceName: "接收方", port: 57_290, token: h.config.config.token))
        #expect(approver.calls.map(\.0) == [pairRequest])
        let stored = try #require(h.peers.peers.first)
        #expect(stored.name == "发起方")
        #expect(stored.host == "pad.tail.ts.net")
        #expect(stored.platform == "android")
        #expect(stored.addresses == ["100.64.1.1"])
        // 来源地址认得出它；换一种写法（mapped 形式）也认得出
        #expect(h.peers.peer(matchingAddress: "100.64.1.1")?.id == stored.id)
        #expect(h.peers.peer(matchingAddress: "::ffff:100.64.1.1")?.id == stored.id)
        #expect(h.peers.peer(matchingAddress: "pad.tail.ts.net")?.id == stored.id)
        #expect(h.peers.peer(matchingAddress: "100.64.1.2") == nil)
    }

    @Test func upsertMergesPeerKnownByIPAndByName() throws {
        let h = try Harness()
        try h.peers.upsert(Peer(name: "第一次没查到域名", host: "100.64.1.1", port: 2, token: "a"))
        try h.peers.upsert(Peer(name: "第二次查到了", host: "pad.ts.net", port: 2, token: "b", addresses: ["100.64.1.1"]))
        #expect(h.peers.peers.count == 1)
        #expect(h.peers.peers[0].name == "第二次查到了")
        #expect(h.peers.peers[0].host == "pad.ts.net")
        #expect(h.peers.peer(matchingAddress: "100.64.1.1")?.token == "b")
    }

    @Test func rePairingUpdatesInsteadOfDuplicating() async throws {
        let h = try Harness()
        try h.peers.upsert(Peer(name: "旧名字", host: "100.64.1.1", port: 2, token: "old-token-0123456789-abcdefghij"))
        h.service.pairApprover = ScriptedApprover(decision: true)
        let token = Tokens.generate()
        let body = try Wire.encode(PairRequest(deviceName: "新名字", port: 3, token: token))
        _ = await Router.handle(request("POST", "/v1/pair", body: body), receiver: h.service)
        #expect(h.peers.peers.count == 1)
        #expect(h.peers.peers[0].name == "新名字")
        #expect(h.peers.peers[0].token == token)
    }

    @Test func pairingTimesOut() async throws {
        let h = try Harness()
        h.service.pairTimeout = .milliseconds(50)
        let coordinator = PairingCoordinator()
        h.service.pairApprover = coordinator
        let body = try Wire.encode(PairRequest(deviceName: "发起方", port: 2, token: Tokens.generate()))
        let response = await Router.handle(request("POST", "/v1/pair", body: body), receiver: h.service)
        #expect(response.status == 504)
        #expect(try Wire.decode(ErrorResponse.self, from: response.body).error == "pair_timeout")
        // 超时后确认框也要收掉
        try await waitUntil { coordinator.pending == nil }
        #expect(h.peers.peers.isEmpty)
    }

    @Test func malformedBodyIsBadRequest() async throws {
        let h = try Harness()
        let response = await Router.handle(request("POST", "/v1/pair", body: Data("{".utf8)), receiver: h.service)
        #expect(response.status == 400)
        let response2 = await Router.handle(request("POST", "/v1/messages", token: h.config.config.token, body: Data("[]".utf8)), receiver: h.service)
        #expect(response2.status == 400)
    }

    @Test func unknownEndpointIsNotFound() async throws {
        let h = try Harness()
        let response = await Router.handle(request("DELETE", "/v1/everything", token: h.config.config.token), receiver: h.service)
        #expect(response.status == 404)
    }

    @Test func textMessageIsStoredAndReturnsReceipt() async throws {
        let h = try Harness()
        try h.registerPeer(host: "100.64.1.1")
        let payload = TextPayload(text: "hello", createdAt: 1_733_300_000_000)
        let response = await Router.handle(
            request("POST", "/v1/messages", token: h.config.config.token, body: try Wire.encode(payload)),
            receiver: h.service
        )
        #expect(response.status == 200)
        let stored = try #require(h.messages.find(id: payload.id))
        #expect(stored.direction == .received)
        #expect(stored.text == "hello")
        #expect(stored.state == .delivered)
        #expect(try Wire.decode(Receipt.self, from: response.body) == stored.receipt)
    }

    @Test func messageFromUnpairedDeviceIsRejected() async throws {
        let h = try Harness()
        try h.registerPeer(host: "100.64.9.9")
        let payload = TextPayload(text: "hello")
        let response = await Router.handle(
            request("POST", "/v1/messages", token: h.config.config.token, body: try Wire.encode(payload)),
            receiver: h.service
        )
        #expect(response.status == 401)
        #expect(h.messages.messages.isEmpty)
    }

    @Test func removedPeerResendingAnOldMessageGetsNothing() async throws {
        let h = try Harness()
        let peer = try h.registerPeer(host: "100.64.1.1")
        let payload = TextPayload(text: "曾经发过")
        _ = await Router.handle(request("POST", "/v1/messages", token: h.config.config.token, body: try Wire.encode(payload)), receiver: h.service)
        try h.peers.remove(id: peer.id)
        let response = await Router.handle(request("POST", "/v1/messages", token: h.config.config.token, body: try Wire.encode(payload)), receiver: h.service)
        #expect(response.status == 401)
        #expect(try Wire.decode(ErrorResponse.self, from: response.body).error == "unauthorized")
    }

    @Test func duplicateMessageReturnsOriginalReceipt() async throws {
        let h = try Harness()
        try h.registerPeer(host: "100.64.1.1")
        let payload = TextPayload(text: "只此一份")
        let first = await Router.handle(request("POST", "/v1/messages", token: h.config.config.token, body: try Wire.encode(payload)), receiver: h.service)
        let second = await Router.handle(request("POST", "/v1/messages", token: h.config.config.token, body: try Wire.encode(payload)), receiver: h.service)
        #expect(first.body == second.body)
        #expect(h.messages.messages.count == 1)
    }

    @Test func ownSentMessageIDDoesNotSwallowIncoming() async throws {
        let h = try Harness()
        let peer = try h.registerPeer(host: "100.64.1.1")
        let payload = TextPayload(text: "同一个 ID")
        try h.messages.append(Message(id: payload.id, peerID: peer.id, direction: .sent, kind: .text, text: "本机发过的"))
        let response = await Router.handle(
            request("POST", "/v1/messages", token: h.config.config.token, body: try Wire.encode(payload)),
            receiver: h.service
        )
        #expect(response.status == 200)
        #expect(h.messages.messages.map(\.direction) == [.sent, .received])
    }

    @Test func fileIsMovedIntoReceivedFolder() async throws {
        let h = try Harness()
        try h.registerPeer(host: "100.64.1.1")
        let meta = FileMeta(fileName: "../坏 名字/照片.jpg", mimeType: "image/jpeg", fileSize: 5, createdAt: 5)
        let temporary = h.paths.incomingDirectory.appending(path: "upload.part")
        try Data("hello".utf8).write(to: temporary)
        let response = await Router.handle(
            HTTPRequest(method: "POST", path: "/v1/files", headers: [
                "authorization": "Bearer \(h.config.config.token)",
                "x-remotesync-meta": meta.headerValue,
            ], uploadURL: temporary, remoteHost: "100.64.1.1"),
            receiver: h.service
        )
        #expect(response.status == 200)
        let stored = try #require(h.messages.find(id: meta.id))
        #expect(stored.kind == .file)
        #expect(stored.fileName == "../坏 名字/照片.jpg")
        #expect(stored.fileSize == 5)
        let saved = try #require(stored.fileURL)
        #expect(saved.lastPathComponent == "照片.jpg")
        #expect(saved.deletingLastPathComponent().lastPathComponent == meta.id.uuidString)
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
        #expect(try Data(contentsOf: saved) == Data("hello".utf8))
    }

    @Test func fileWithoutBodyIsRejected() async throws {
        let h = try Harness()
        try h.registerPeer(host: "100.64.1.1")
        let response = await Router.handle(request("POST", "/v1/files", token: h.config.config.token), receiver: h.service)
        #expect(response.status == 400)
    }
}

@MainActor
@Suite struct PairingCoordinatorTests {
    @Test func resolveReleasesWaitingApprove() async throws {
        let coordinator = PairingCoordinator()
        let request = PairRequest(deviceName: "A", port: 1, token: Tokens.generate())
        let decision = Task { try await coordinator.approve(request, from: RemoteHost(address: "100.64.1.1")) }
        try await waitUntil { coordinator.pending != nil }
        #expect(coordinator.pending?.request == request)
        #expect(coordinator.pending?.remote.address == "100.64.1.1")
        coordinator.resolve(true)
        #expect(try await decision.value)
        #expect(coordinator.pending == nil)
    }

    @Test func cancellationMeansDeclined() async throws {
        let coordinator = PairingCoordinator()
        let decision = Task { try await coordinator.approve(PairRequest(deviceName: "A", port: 1, token: Tokens.generate()), from: RemoteHost(address: "100.64.1.1")) }
        try await waitUntil { coordinator.pending != nil }
        decision.cancel()
        #expect(try await decision.value == false)
        try await waitUntil { coordinator.pending == nil }
    }

    @Test func secondConcurrentRequestIsBusy() async throws {
        let coordinator = PairingCoordinator()
        let request = PairRequest(deviceName: "A", port: 1, token: Tokens.generate())
        let first = Task { try await coordinator.approve(request, from: RemoteHost(address: "100.64.1.1")) }
        try await waitUntil { coordinator.pending != nil }
        await #expect(throws: ProtocolError.self) {
            try await coordinator.approve(request, from: RemoteHost(address: "100.64.1.2"))
        }
        coordinator.resolve(false)
        #expect(try await first.value == false)
    }
}

/// 认对端（SPEC §3.1）：发送方令牌头优先，来源地址兜底；带令牌的请求把对端跟到新地址
@MainActor
@Suite struct PeerRecognitionTests {
    private let token = "peer-token-0123456789-abcdefghij"
    private let otherToken = "other-token-0123456789-abcdefghi"

    /// h.request 在 RouterTests 里是 private，这里照抄一份
    func request(_ method: String, _ path: String, token: String?, from host: String, sender: String? = nil, body: Data? = nil) -> HTTPRequest {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        if let sender { headers["x-remotesync-from"] = sender }
        return HTTPRequest(method: method, path: path, headers: headers, body: body, remoteHost: host)
    }

    @Test func theSenderTokenHeaderFollowsAPeerToItsNewAddress() async throws {
        let h = try Harness()
        let stored = try h.peers.upsert(Peer(name: "对端", host: "100.64.1.1", port: 2, token: token, alias: "老朋友"))
        let payload = TextPayload(text: "换地址了")
        let response = await Router.handle(
            request("POST", "/v1/messages", token: h.config.config.token, from: "100.64.9.9", sender: token, body: try Wire.encode(payload)),
            receiver: h.service
        )
        #expect(response.status == 200)
        let moved = try #require(h.peers.peer(id: stored.id))
        #expect(moved.host == "100.64.9.9")
        #expect(moved.addresses == ["100.64.9.9"])
        #expect(moved.alias == "老朋友")
        #expect(moved.id == stored.id)
    }

    @Test func theTokenOfARemovedDeviceIsRejectedAndKeepsOtherRecordsIntact() async throws {
        let h = try Harness()
        let gone = try h.peers.upsert(Peer(name: "移除的", host: "100.64.1.1", port: 2, token: token))
        let kept = try h.peers.upsert(Peer(name: "还在的", host: "100.64.1.2", port: 2, token: otherToken))
        try h.peers.remove(id: gone.id)
        // 被移除的设备从它原来的地址重发：令牌对不上，地址也对不上任何记录
        let response = await Router.handle(
            request("POST", "/v1/messages", token: h.config.config.token, from: "100.64.1.1", sender: token, body: try Wire.encode(TextPayload(text: "冒充"))),
            receiver: h.service
        )
        #expect(response.status == 401)
        let unchanged = try #require(h.peers.peer(id: kept.id))
        #expect(unchanged.host == "100.64.1.2")
        #expect(unchanged.addresses == nil)
        #expect(h.messages.messages.isEmpty)
    }

    @Test func anOldPeerWithoutTheHeaderIsStillRecognizedByItsAddress() async throws {
        let h = try Harness()
        try h.registerPeer(host: "100.64.1.1", token: token)
        let response = await Router.handle(
            request("POST", "/v1/messages", token: h.config.config.token, from: "100.64.1.1", body: try Wire.encode(TextPayload(text: "旧版本"))),
            receiver: h.service
        )
        #expect(response.status == 200)
    }

    @Test func aSourceAddressThatMatchesNothingIsUnauthorized() async throws {
        let h = try Harness()
        try h.registerPeer(host: "100.64.1.1", token: token)
        let response = await Router.handle(
            request("POST", "/v1/messages", token: h.config.config.token, from: "100.64.9.9", body: try Wire.encode(TextPayload(text: "陌生人"))),
            receiver: h.service
        )
        #expect(response.status == 401)
    }

    @Test func theTokenWinsWhenTheSourceAddressBelongsToAnotherPeer() async throws {
        let h = try Harness()
        let first = try h.peers.upsert(Peer(name: "甲", host: "100.64.1.1", port: 2, token: token))
        let second = try h.peers.upsert(Peer(name: "乙", host: "100.64.1.2", port: 2, token: otherToken))
        let response = await Router.handle(
            request("POST", "/v1/messages", token: h.config.config.token, from: "100.64.1.2", sender: token, body: try Wire.encode(TextPayload(text: "我是甲"))),
            receiver: h.service
        )
        #expect(response.status == 200)
        #expect(h.messages.messages.first?.peerID == first.id)
        #expect(h.peers.peer(id: second.id)?.host == "100.64.1.2")
    }

    @Test func infoRecognizesTheSenderAndMovesThePeerAlong() async throws {
        let h = try Harness()
        try h.registerPeer(host: "100.64.1.1", token: token)
        let ok = await Router.handle(
            request("GET", "/v1/info", token: h.config.config.token, from: "100.64.9.9", sender: token),
            receiver: h.service
        )
        #expect(ok.status == 200)
        #expect(h.peers.peers[0].host == "100.64.9.9")

        let stranger = await Router.handle(
            request("GET", "/v1/info", token: h.config.config.token, from: "100.64.1.1", sender: "unknown-token-0123456789-abc"),
            receiver: h.service
        )
        #expect(stranger.status == 401)
    }

    /// Authorization 是接收方的，X-RemoteSync-From 是发送方的；带反了两个都对不上
    @Test func theTwoHeadersSwappedAreUnauthorized() async throws {
        let h = try Harness()
        try h.registerPeer(host: "100.64.1.1", token: token)
        let response = await Router.handle(
            request("POST", "/v1/messages", token: token, from: "100.64.1.1", sender: h.config.config.token, body: try Wire.encode(TextPayload(text: "带反了"))),
            receiver: h.service
        )
        #expect(response.status == 401)
        #expect(h.messages.messages.isEmpty)
    }

    /// 同一令牌再来配对：还是一条记录，host、port、name 照新的换，id、createdAt、别名留旧的，addresses 只有新地址
    @Test func rePairingWithTheSameTokenReplacesInsteadOfDuplicating() async throws {
        let h = try Harness()
        let stored = try h.peers.upsert(Peer(name: "旧名字", host: "100.64.1.1", port: 2, token: token, alias: "老朋友"))
        h.service.pairApprover = ScriptedApprover(decision: true)
        let body = try Wire.encode(PairRequest(deviceName: "新名字", port: 3, token: token))
        let response = await Router.handle(request("POST", "/v1/pair", token: nil, from: "100.64.9.9", body: body), receiver: h.service)
        #expect(response.status == 200)
        #expect(h.peers.peers.count == 1)
        let merged = h.peers.peers[0]
        #expect(merged.id == stored.id)
        #expect(merged.createdAt == stored.createdAt)
        #expect(merged.alias == "老朋友")
        #expect(merged.name == "新名字")
        #expect(merged.host == "100.64.9.9")
        #expect(merged.port == 3)
        #expect(merged.addresses == ["100.64.9.9"])
    }

    /// 交叉场景（SPEC §3.4）：乙的地址上来了一个带甲令牌的配对。查找分两步、令牌优先，
    /// 更新的是甲不是乙；乙一个字都不动，列表里还是两条
    @Test func pairingWithATokenFromAnotherPeersAddressUpdatesTheTokenOwner() async throws {
        let h = try Harness()
        let jia = try h.peers.upsert(Peer(name: "甲", host: "100.64.1.1", port: 2, token: token, alias: "老甲"))
        let yi = try h.peers.upsert(Peer(name: "乙", host: "100.64.9.9", port: 2, token: otherToken))
        h.service.pairApprover = ScriptedApprover(decision: true)
        let body = try Wire.encode(PairRequest(deviceName: "甲的新名字", port: 3, token: token))
        let response = await Router.handle(request("POST", "/v1/pair", token: nil, from: "100.64.9.9", body: body), receiver: h.service)
        #expect(response.status == 200)
        #expect(h.peers.peers.count == 2)
        let updatedJia = try #require(h.peers.peer(id: jia.id))
        #expect(updatedJia.name == "甲的新名字")
        #expect(updatedJia.host == "100.64.9.9")
        #expect(updatedJia.port == 3)
        #expect(updatedJia.alias == "老甲")
        #expect(updatedJia.addresses == ["100.64.9.9"])
        #expect(h.peers.peer(id: yi.id) == yi)
    }

    /// 确认框要分清「原来那台换了地址」和「别的设备冒充它」（SPEC §3.4、§5.5）：
    /// approver 拿到请求令牌对上的那条记录，对不上时是 nil
    @Test func pairingHandsTheKnownPeerToTheApprover() async throws {
        let h = try Harness()
        let stored = try h.peers.upsert(Peer(name: "旧名字", host: "100.64.1.1", port: 2, token: token))
        let coordinator = PairingCoordinator()
        h.service.pairApprover = coordinator

        // 先来一个陌生人：请求里的令牌对不上任何记录
        let strangerBody = try Wire.encode(PairRequest(deviceName: "陌生人", port: 3, token: Tokens.generate()))
        let stranger = Task {
            await Router.handle(
                request("POST", "/v1/pair", token: nil, from: "100.64.9.9", body: strangerBody),
                receiver: h.service
            )
        }
        try await waitUntil { coordinator.pending != nil }
        // pending?.known 是双重可选，比 nil 会被内层的 nil 骗过去，先取出来
        let strangerPending = try #require(coordinator.pending)
        #expect(strangerPending.known == nil)
        #expect(strangerPending.remote.address == "100.64.9.9")
        coordinator.resolve(false)
        #expect(await stranger.value.status == 403)

        // 同一台设备换了地址再来：approver 拿到它原来的那条记录
        let returningBody = try Wire.encode(PairRequest(deviceName: "新名字", port: 3, token: token))
        let returning = Task {
            await Router.handle(
                request("POST", "/v1/pair", token: nil, from: "100.64.9.9", body: returningBody),
                receiver: h.service
            )
        }
        try await waitUntil { coordinator.pending != nil }
        let returningPending = try #require(coordinator.pending)
        #expect(returningPending.known?.id == stored.id)
        #expect(returningPending.known?.host == "100.64.1.1")
        coordinator.resolve(false)
        #expect(await returning.value.status == 403)
        // 拒绝了就不动记录
        #expect(h.peers.peers[0].host == "100.64.1.1")
    }
}

/// 准入跟着此刻的连接方式走（SPEC §3.1、§6 第 48 条）
@MainActor
@Suite struct AdmissionModeTests {
    func request(from host: String?) -> HTTPRequest {
        HTTPRequest(method: "GET", path: "/v1/info", headers: [:], remoteHost: host)
    }

    @Test func feilianModeAcceptsPrivateSourcesAndRejectsTailscaleOnes() async throws {
        let h = try Harness()
        let allowed = await Router.handle(request(from: "192.168.58.204"), receiver: h.service, mode: { .feilian })
        #expect(allowed.status == 401)
        let rejected = await Router.handle(request(from: "100.64.1.1"), receiver: h.service, mode: { .feilian })
        #expect(rejected.status == 403)
        #expect(try Wire.decode(ErrorResponse.self, from: rejected.body).message == "只接受来自飞连或局域网的连接")
    }

    @Test func tailscaleModeRejectsPrivateSourcesWithItsOwnMessage() async throws {
        let h = try Harness()
        let rejected = await Router.handle(request(from: "192.168.58.204"), receiver: h.service, mode: { .tailscale })
        #expect(rejected.status == 403)
        #expect(try Wire.decode(ErrorResponse.self, from: rejected.body).message == "只接受来自 Tailscale 网络的连接")
    }
}
