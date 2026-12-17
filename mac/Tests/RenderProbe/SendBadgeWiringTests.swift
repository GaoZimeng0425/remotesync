import AppKit
import RemoteSyncCore
import TestScratch
import Testing
@testable import RemoteSync

/// Dock 图标的角标接到了「自己发的消息有了结果」这条路上（SPEC §4.3）。出口换成记数的，用例里不碰 Dock。
/// 激活通知发到每个模型自己的通知中心上：发到全进程共用的默认中心上，会擦掉别的用例正挂着的角标
@MainActor
@Suite struct SendBadgeWiringTests {
    private struct TimedOut: Error {}

    private struct Side {
        let model: AppModel
        let peer: Peer
        let server: HTTPServer
        let labels: () -> [String?]
        let notifications: NotificationCenter
    }

    /// 一直说自己最小化了。不上屏，只用来问 isMiniaturized
    private final class MiniaturizedWindow: NSWindow {
        override var isMiniaturized: Bool { true }
    }

    /// 不用固定 sleep，快且稳
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            if ContinuousClock.now > deadline { throw TimedOut() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func scratch() -> URL {
        TestScratch.make("RemoteSyncBadge")
    }

    /// 一个自己的数据目录和通知中心、出口换成记数的 AppModel
    private func makeModel(linger: Duration = .milliseconds(150)) -> (model: AppModel, labels: () -> [String?], notifications: NotificationCenter) {
        // 被禁止的应用不会成为前台应用
        NSApplication.shared.setActivationPolicy(.prohibited)
        let notifications = NotificationCenter()
        let model = AppModel(paths: AppPaths(root: scratch()), notifications: notifications)
        var labels: [String?] = []
        model.setDockBadge = { labels.append($0) }
        model.dockBadgeLinger = linger
        return (model, { labels }, notifications)
    }

    /// 接收方起在回环的随机端口上，AppModel 这边配对了它。[rejected] 是 AppModel 记错了对方的令牌，对方回 401
    private func makeSide(rejected: Bool = false) async throws -> Side {
        let receiverRoot = AppPaths(root: scratch())
        try receiverRoot.prepare()
        let config = ConfigStore(fileURL: receiverRoot.configFile, fallbackDeviceName: "甲")
        let receiverPeers = PeerStore(fileURL: receiverRoot.peersFile)
        let receiverMessages = MessageStore(fileURL: receiverRoot.messagesFile)
        let service = ReceiveService(config: config, peers: receiverPeers, messages: receiverMessages, paths: receiverRoot)
        let server = HTTPServer(
            routes: service.routes,
            options: .init(port: 0, incomingDirectory: receiverRoot.incomingDirectory, bearer: config.bearer, admission: { ConnectionMode.tailscale.network })
        )
        let port = try await server.start()
        // 接收端按来源地址认对端
        try receiverPeers.upsert(Peer(name: "乙", host: "127.0.0.1", port: 1, token: Tokens.generate()))

        let (model, labels, notifications) = makeModel()
        let peer = try model.peers.upsert(
            Peer(name: "甲", host: "127.0.0.1", port: port, token: rejected ? "wrong-token-0123456789-abcdefghi" : config.config.token)
        )
        // 配对完选中的就是它，和应用里一样
        model.selectedPeerID = peer.id
        return Side(model: model, peer: peer, server: server, labels: labels, notifications: notifications)
    }

    @Test func aDeliveredMessagePutsACheckmarkOnTheDockThatGoesAway() async throws {
        let side = try await makeSide()
        defer { Task { await side.server.stop() } }

        #expect(side.model.sendDraft("在吗", to: side.peer.id))

        try await waitUntil { side.labels().count == 2 }
        #expect(side.labels() == ["✓", nil])
        #expect(side.model.messages.messages(for: side.peer.id).last?.state == .delivered)
    }

    @Test func aRejectedMessagePutsAMarkOnTheDockUntilTheUserComesBack() async throws {
        let side = try await makeSide(rejected: true)
        defer { Task { await side.server.stop() } }

        #expect(side.model.sendDraft("在吗", to: side.peer.id))

        try await waitUntil { side.labels().last == "!" }
        // 比「✓」的停留时间久得多，「!」不自己走
        try await Task.sleep(for: .milliseconds(500))
        #expect(side.labels() == ["!"])

        side.notifications.post(name: NSApplication.didBecomeActiveNotification, object: NSApplication.shared)

        try await waitUntil { side.labels().count == 2 }
        #expect(side.labels() == ["!", nil])
    }

    @Test func openingTheFailedConversationErasesTheMark() async throws {
        let side = try await makeSide(rejected: true)
        defer { Task { await side.server.stop() } }
        let other = try side.model.peers.upsert(Peer(name: "乙", host: "127.0.0.2", port: 1, token: Tokens.generate()))

        #expect(side.model.sendDraft("在吗", to: side.peer.id))
        try await waitUntil { side.labels().last == "!" }

        side.model.selectedPeerID = other.id
        #expect(side.labels() == ["!"])
        side.model.selectedPeerID = side.peer.id
        #expect(side.labels() == ["!", nil])
    }

    /// 第二个「✓」要重新计时：第一个的闹钟到点时不能把它擦掉
    @Test func aSecondCheckmarkStartsItsTimeOver() async throws {
        let (model, labels, _) = makeModel(linger: .milliseconds(400))
        let peer = try model.peers.upsert(Peer(name: "甲", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        model.selectedPeerID = peer.id
        let message = Message(peerID: peer.id, direction: .sent, kind: .text, text: "在吗")

        model.sendSettled(message, state: .delivered)
        try await Task.sleep(for: .milliseconds(250))
        model.sendSettled(message, state: .delivered)
        // 第一个的 400 毫秒早过了，第二个的还没到
        try await Task.sleep(for: .milliseconds(300))
        #expect(labels().last == "✓")

        try await waitUntil { labels().count == 3 }
        #expect(labels() == ["✓", "✓", nil])
    }

    @Test func nothingIsShownWhileTheUserIsReadingThatConversation() throws {
        let (model, labels, _) = makeModel()
        let peer = try model.peers.upsert(Peer(name: "甲", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        model.selectedPeerID = peer.id
        model.isMainWindowShown = true
        let message = Message(peerID: peer.id, direction: .sent, kind: .text, text: "在吗")

        model.sendSettled(message, state: .delivered, appActive: true)
        model.sendSettled(message, state: .failed(message: "对端不在线"), appActive: true)
        #expect(labels().isEmpty)

        // 看的是别的会话，照标
        model.selectedPeerID = UUID()
        model.sendSettled(message, state: .delivered, appActive: true)
        #expect(labels() == ["✓"])
    }

    @Test func aMiniaturizedWindowDoesNotCountAsReading() throws {
        let (model, labels, _) = makeModel()
        let peer = try model.peers.upsert(Peer(name: "甲", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        model.selectedPeerID = peer.id
        model.isMainWindowShown = true
        model.attachMainWindow(MiniaturizedWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false))
        let message = Message(peerID: peer.id, direction: .sent, kind: .text, text: "在吗")

        model.sendSettled(message, state: .failed(message: "对端不在线"), appActive: true)

        #expect(labels() == ["!"])
    }

    /// 没换掉的两个默认值：出口写的就是 Dock 图标的角标，「✓」留 5 秒。测试进程被禁止上前台，没有 Dock 图标，写了也看不见
    @Test func theDefaultsWriteTheDockTileAndKeepTheCheckmarkForFiveSeconds() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = AppModel(paths: AppPaths(root: scratch()))
        let peer = try model.peers.upsert(Peer(name: "甲", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        model.selectedPeerID = peer.id
        defer { NSApplication.shared.dockTile.badgeLabel = nil }

        model.sendSettled(Message(peerID: peer.id, direction: .sent, kind: .text, text: "在吗"), state: .failed(message: "对端不在线"))

        #expect(NSApplication.shared.dockTile.badgeLabel == "!")
        #expect(model.dockBadgeLinger == .seconds(5))
    }
}
