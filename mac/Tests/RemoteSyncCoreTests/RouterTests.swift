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
