import Foundation
import Testing
@testable import RemoteSyncCore

/// Dock 图标上发送结果角标的记法（SPEC §4.3）
@Suite struct SendBadgeTests {
    @Test func aSettledMessageBecomesAMarkAndOneOnTheWayDoesNot() {
        #expect(SendBadge.Mark(.delivered) == .delivered)
        #expect(SendBadge.Mark(.failed(message: "对端不在线")) == .failed)
        #expect(SendBadge.Mark(.queued) == nil)
        #expect(SendBadge.Mark(.sending) == nil)
        #expect(SendBadge.Mark.delivered.label == "✓")
        #expect(SendBadge.Mark.failed.label == "!")
    }

    @Test func settlingWhileTheUserIsWatchingLeavesTheDockAlone() {
        var badge = SendBadge()

        let shown = badge.settle(.failed, peerID: UUID(), watching: true)

        #expect(!shown)
        #expect(badge.mark == nil)
    }

    @Test func aNewerOutcomeReplacesTheOlderOne() {
        var badge = SendBadge()
        let tablet = UUID()

        let first = badge.settle(.delivered, peerID: tablet, watching: false)
        let second = badge.settle(.failed, peerID: tablet, watching: false)
        #expect(first && second)
        #expect(badge.mark == .failed)
        #expect(badge.failedPeerID == tablet)

        let third = badge.settle(.delivered, peerID: UUID(), watching: false)
        #expect(third)
        #expect(badge.mark == .delivered)
        #expect(badge.failedPeerID == nil)
    }

    @Test func theCheckmarkGoesAwayWhenItsTimeIsUpButTheMarkStays() {
        var badge = SendBadge()
        badge.settle(.failed, peerID: UUID(), watching: false)
        let markStayed = !badge.lingerEnded()
        #expect(markStayed)
        #expect(badge.mark == .failed)

        badge.settle(.delivered, peerID: UUID(), watching: false)
        let checkWent = badge.lingerEnded()
        #expect(checkWent)
        #expect(badge.mark == nil)
        let nothingLeft = !badge.lingerEnded()
        #expect(nothingLeft)
    }

    @Test func comingBackToTheAppErasesEitherMark() {
        var badge = SendBadge()
        badge.settle(.delivered, peerID: UUID(), watching: false)
        let checkErased = badge.appActivated()
        #expect(checkErased)
        #expect(badge.mark == nil)
        let secondCall = !badge.appActivated()
        #expect(secondCall)

        badge.settle(.failed, peerID: UUID(), watching: false)
        let markErased = badge.appActivated()
        #expect(markErased)
        #expect(badge.mark == nil)
    }

    @Test func openingTheFailedConversationErasesOnlyTheMark() {
        var badge = SendBadge()
        let tablet = UUID()
        badge.settle(.failed, peerID: tablet, watching: false)

        let other = !badge.openedConversation(UUID())
        #expect(other)
        #expect(badge.mark == .failed)
        let same = badge.openedConversation(tablet)
        #expect(same)
        #expect(badge.mark == nil)
        #expect(badge.failedPeerID == nil)

        badge.settle(.delivered, peerID: tablet, watching: false)
        let noMarkToErase = !badge.openedConversation(tablet)
        #expect(noMarkToErase)
        #expect(badge.mark == .delivered)
    }
}

/// `Sender` 在一条消息有了结果时叫一次（SPEC §4.3）。送达、失败各一次，记录已经不在了的一次都不叫
@MainActor
@Suite struct SenderSettledTests {
    private struct Env {
        let receiver: Harness
        let server: HTTPServer
        let peers: PeerStore
        let messages: MessageStore
        let sender: Sender
        let peer: Peer
    }

    /// [rejected] 是发送端记错了对方的令牌，对方回 401
    private func makeEnv(rejected: Bool) async throws -> Env {
        let receiver = try Harness(deviceName: "甲")
        let server = HTTPServer(routes: receiver.service.routes, options: .init(port: 0, incomingDirectory: receiver.paths.incomingDirectory, bearer: receiver.config.bearer))
        let port = try await server.start()
        let root = makeTempDirectory()
        let peers = PeerStore(fileURL: root.appending(path: "peers.json"))
        let messages = MessageStore(fileURL: root.appending(path: "messages.json"))
        let peer = Peer(name: "甲", host: "127.0.0.1", port: port, token: rejected ? "wrong-token-0123456789-abcdefghi" : receiver.config.config.token)
        try peers.upsert(peer)
        try receiver.peers.upsert(Peer(name: "乙", host: "127.0.0.1", port: 1, token: Tokens.generate()))
        return Env(receiver: receiver, server: server, peers: peers, messages: messages, sender: Sender(peers: peers, messages: messages, link: { TailscaleLink(read: { nil }) }), peer: peer)
    }

    @Test func aDeliveredMessageIsReportedOnce() async throws {
        let env = try await makeEnv(rejected: false)
        defer { Task { await env.server.stop() } }
        let settled = Box<[DeliveryState]>([])
        env.sender.onSettled = { _, state in settled.value.append(state) }
        let queued = try env.sender.sendText("在吗", to: env.peer.id)
        let id = try #require(queued)

        try await waitUntil { env.messages.find(id: id)?.state == .delivered }
        try await Task.sleep(for: .milliseconds(200))

        #expect(settled.value == [.delivered])
    }

    @Test func aRejectedMessageIsReportedOnceAsFailed() async throws {
        let env = try await makeEnv(rejected: true)
        defer { Task { await env.server.stop() } }
        let settled = Box<[(id: UUID, state: DeliveryState)]>([])
        env.sender.onSettled = { message, state in settled.value.append((message.id, state)) }
        let queued = try env.sender.sendText("在吗", to: env.peer.id)
        let id = try #require(queued)

        try await waitUntil {
            if case .failed = env.messages.find(id: id)?.state { return true }
            return false
        }
        try await Task.sleep(for: .milliseconds(200))

        #expect(settled.value.map(\.id) == [id])
        guard case .failed = settled.value.first?.state else {
            Issue.record("报出来的不是失败：\(String(describing: settled.value.first))")
            return
        }
    }

    @Test func aMessageWhoseRecordIsAlreadyGoneIsNotReported() async throws {
        let env = try await makeEnv(rejected: false)
        defer { Task { await env.server.stop() } }
        let settled = Box<[DeliveryState]>([])
        env.sender.onSettled = { _, state in settled.value.append(state) }
        let queued = try env.sender.sendText("在吗", to: env.peer.id)
        let id = try #require(queued)
        let message = try #require(env.messages.find(id: id))
        // 这台设备连它的会话一起被移走了，记录不在了，这时迟到的 mark 不该报结果
        _ = try PeerRemoval.remove(env.peer, peers: env.peers, messages: env.messages)

        env.sender.mark(message, .delivered)
        env.sender.mark(message, .failed(message: "对端已被移除"))

        #expect(settled.value.isEmpty)
        #expect(env.messages.find(id: id) == nil)
    }
}
