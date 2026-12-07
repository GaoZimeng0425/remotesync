import Foundation
import Testing
@testable import RemoteSyncCore

@MainActor
@Suite struct ConfigStoreTests {
    @Test func firstLaunchPersistsTokenSoItSurvivesRestart() throws {
        let url = makeTempDirectory().appending(path: "config.json")
        let first = ConfigStore(fileURL: url, fallbackDeviceName: "我的 Mac")
        let second = ConfigStore(fileURL: url, fallbackDeviceName: "另一个名字")
        #expect(second.config == first.config)
        #expect(second.config.deviceName == "我的 Mac")
    }

    @Test func dataDirectoryOverrideTakesPrecedence() throws {
        let support = URL(filePath: "/Users/example/Library/Application Support", directoryHint: .isDirectory)
        #expect(AppPaths.resolve(applicationSupport: support, override: "/tmp/verify").root.path == "/tmp/verify")
        #expect(AppPaths.resolve(applicationSupport: support, override: "").root.path == "/Users/example/Library/Application Support/RemoteSync")
        #expect(AppPaths.resolve(applicationSupport: support, override: nil).messagesFile.path == "/Users/example/Library/Application Support/RemoteSync/messages.json")
    }

    @Test func bearerSnapshotFollowsTokenChanges() throws {
        let store = ConfigStore(fileURL: makeTempDirectory().appending(path: "config.json"), fallbackDeviceName: "我的 Mac")
        let before = store.config.token
        #expect(store.bearer.accepts(before))
        try store.regenerateToken()
        #expect(!store.bearer.accepts(before))
        #expect(store.bearer.accepts(store.config.token))
        #expect(!store.bearer.accepts(nil))
    }

    @Test func corruptPeersFileIsSetAside() throws {
        let url = makeTempDirectory().appending(path: "peers.json")
        try Data("[{oops".utf8).write(to: url)
        #expect(PeerStore(fileURL: url).peers.isEmpty)
        let backups = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("peers.json.corrupt-") }
        #expect(backups.count == 1)
    }

    @Test func corruptConfigIsReplacedWithAFreshOne() throws {
        let url = makeTempDirectory().appending(path: "config.json")
        try Data("{ 坏文件".utf8).write(to: url)
        let store = ConfigStore(fileURL: url, fallbackDeviceName: "我的 Mac")
        #expect(Tokens.looksValid(store.config.token))
        #expect(ConfigStore(fileURL: url, fallbackDeviceName: "x").config == store.config)
    }
}

@MainActor
@Suite struct MessageStoreTests {
    private func makeStore() -> MessageStore {
        MessageStore(fileURL: makeTempDirectory().appending(path: "messages.json"))
    }

    @Test func recentlyReceivedKeepsOnlyReceivedMessages() throws {
        let store = makeStore()
        let peer = UUID()
        try store.append(Message(peerID: peer, direction: .sent, kind: .text, text: "发一", createdAt: 1))
        try store.append(Message(peerID: peer, direction: .received, kind: .text, text: "收一", createdAt: 2, receivedAt: 2))
        try store.append(Message(peerID: peer, direction: .sent, kind: .text, text: "发二", createdAt: 3))
        #expect(store.recentlyReceived(limit: 10).map(\.text) == ["收一"])
    }

    @Test func recentlyReceivedIsNewestFirst() throws {
        let store = makeStore()
        let peer = UUID()
        for (index, moment) in [Int64(1), Int64(2), Int64(3)].enumerated() {
            try store.append(Message(peerID: peer, direction: .received, kind: .text, text: "第\(index)条", createdAt: moment, receivedAt: moment))
        }
        #expect(store.recentlyReceived(limit: 3).map(\.createdAt) == [3, 2, 1])
    }

    @Test func recentlyReceivedFollowsLocalReceiveTimeNotSenderClock() throws {
        let store = makeStore()
        let peer = UUID()
        // 发送方的时钟偏了几分钟：后到的那条，它自报的创建时间反而更早
        try store.append(Message(peerID: peer, direction: .received, kind: .text, text: "先到", createdAt: 300, receivedAt: 1))
        try store.append(Message(peerID: peer, direction: .received, kind: .text, text: "后到", createdAt: 100, receivedAt: 2))
        #expect(store.recentlyReceived(limit: 10).map(\.text) == ["后到", "先到"])
    }

    @Test func recentlyReceivedHonorsLimit() throws {
        let store = makeStore()
        let peer = UUID()
        for moment: Int64 in 1 ... 4 {
            try store.append(Message(peerID: peer, direction: .received, kind: .text, text: "收", createdAt: moment, receivedAt: moment))
        }
        let recent = store.recentlyReceived(limit: 2)
        #expect(recent.map(\.createdAt) == [4, 3])
    }

    @Test func recentlyReceivedWithNonPositiveLimitIsEmpty() throws {
        let store = makeStore()
        let peer = UUID()
        try store.append(Message(peerID: peer, direction: .received, kind: .text, text: "收", createdAt: 1, receivedAt: 1))
        #expect(store.recentlyReceived(limit: 0).isEmpty)
        #expect(store.recentlyReceived(limit: -1).isEmpty)
        #expect(MessageStore(fileURL: makeTempDirectory().appending(path: "messages.json")).recentlyReceived(limit: 5).isEmpty)
    }
}
