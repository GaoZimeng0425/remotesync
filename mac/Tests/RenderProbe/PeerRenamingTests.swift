import AppKit
import Foundation
import RemoteSyncCore
import TestScratch
import Testing
@testable import RemoteSync

/// 改名从界面模型到落盘的整条路（SPEC §5.5「设备改名」）。存不下来要说给用户，名字不能变
@MainActor
@Suite struct PeerRenamingTests {
    private func makeModel() throws -> (model: AppModel, peer: Peer) {
        // 被禁止的应用不会成为前台应用，也弹不出提示条
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = TestScratch.make("RemoteSyncRename")
        let model = AppModel(paths: AppPaths(root: root))
        let peer = try model.peers.upsert(Peer(name: "麦Book", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        return (model, peer)
    }

    /// peers.json 里第一条的键值；键不存在时是 nil
    private func savedField(_ key: String, in model: AppModel) throws -> Any? {
        let data = try Data(contentsOf: model.paths.peersFile)
        let array = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let first = try #require(array.first)
        return first[key]
    }

    @Test func renamingTrimsTheInputAndPersistsTheAlias() throws {
        let (model, peer) = try makeModel()

        #expect(model.renamePeer(peer, to: "  平板  ") == nil)
        #expect(model.peers.peer(id: peer.id)?.displayName == "平板")
        #expect(try savedField("alias", in: model) as? String == "平板")
    }

    @Test func blankInputClearsTheAliasAndTheNameFallsBack() throws {
        let (model, peer) = try makeModel()
        #expect(model.renamePeer(peer, to: "  平板  ") == nil)

        #expect(model.renamePeer(peer, to: "   ") == nil)
        #expect(model.peers.peer(id: peer.id)?.displayName == "麦Book")
        // 合成 Codable 对 nil 不写键，落盘的 JSON 里没有 alias 这个键
        #expect(try savedField("alias", in: model) == nil)
    }

    @Test func unwritableFileKeepsTheNameAndReportsIt() throws {
        let (model, peer) = try makeModel()
        // 把 peers.json 换成一个目录，写盘必失败
        try FileManager.default.removeItem(at: model.paths.peersFile)
        try FileManager.default.createDirectory(at: model.paths.peersFile, withIntermediateDirectories: true)

        let notice = model.renamePeer(peer, to: "平板")
        #expect(notice?.hasPrefix("名字没能保存下来：") == true)
        #expect(notice?.hasSuffix("可以稍后再试一次。") == true)
        #expect(model.peers.peer(id: peer.id)?.displayName == "麦Book")
    }

    @Test func arrivalBannerShowsTheDisplayName() throws {
        let (model, peer) = try makeModel()
        #expect(model.renamePeer(peer, to: "  平板  ") == nil)
        var shown: [ArrivalNotice.Item] = []
        model.soundAndBounce = {}
        model.showNotice = { shown.append($0) }

        model.announce(Message(peerID: peer.id, direction: .received, kind: .text, text: "在吗"))

        #expect(shown.count == 1)
        #expect(shown.first?.sender == "平板")
    }

    @Test func failedRemovalNoticeUsesTheDisplayName() throws {
        let (model, peer) = try makeModel()
        #expect(model.renamePeer(peer, to: "平板") == nil)
        let renamed = try #require(model.peers.peer(id: peer.id))
        // 把 peers.json 换成一个目录，写盘必失败
        try FileManager.default.removeItem(at: model.paths.peersFile)
        try FileManager.default.createDirectory(at: model.paths.peersFile, withIntermediateDirectories: true)

        let notice = model.removePeer(renamed)

        #expect(notice?.hasPrefix("没能移除「平板」：") == true)
    }

    @Test func removalNoticeWithLeftoverFilesUsesTheDisplayName() throws {
        let (model, peer) = try makeModel()
        #expect(model.renamePeer(peer, to: "平板") == nil)
        let renamed = try #require(model.peers.peer(id: peer.id))
        // 目录只读，里面的文件删不掉。以 root 跑的时候权限拦不住 root，这条用例不成立
        let directory = model.paths.receivedDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stuck = directory.appending(path: "纪要.pdf")
        try Data(repeating: 0, count: 16).write(to: stuck)
        try model.messages.append(
            Message(peerID: peer.id, direction: .received, kind: .file, fileName: "纪要.pdf", fileURL: stuck, mimeType: "application/pdf", fileSize: 16, createdAt: 1)
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }

        let notice = model.removePeer(renamed)

        #expect(notice?.hasPrefix("已移除「平板」，但有 1 个收到的文件没删掉。") == true)
    }
}
