import Foundation
import Testing
@testable import RemoteSync
import RemoteSyncCore

/// 移除设备从界面模型到落盘的整条路。删不掉的文件和存不下来的记录都要说给用户，不能悄悄吞掉
@MainActor
@Suite struct PeerRemovalTests {
    private func makeModel() throws -> (model: AppModel, peer: Peer) {
        let root = FileManager.default.temporaryDirectory.appending(path: "RemoteSyncRemoval-\(UUID().uuidString)")
        let model = AppModel(paths: AppPaths(root: root))
        let peer = try model.peers.upsert(Peer(name: "平板", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        return (model, peer)
    }

    /// 造一份收到的文件，返回它所在的目录
    private func receive(_ name: String, in model: AppModel, from peer: Peer) throws -> URL {
        let directory = model.paths.receivedDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        try Data(repeating: 0, count: 16).write(to: url)
        try model.messages.append(
            Message(peerID: peer.id, direction: .received, kind: .file, fileName: name, fileURL: url, mimeType: "image/png", fileSize: 16, createdAt: 1)
        )
        return directory
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    @Test func cleanRemovalDeletesFilesConversationAndPeer() throws {
        let (model, peer) = try makeModel()
        let first = try receive("截图.png", in: model, from: peer)
        let second = try receive("纪要.pdf", in: model, from: peer)
        try model.messages.append(Message(peerID: peer.id, direction: .sent, kind: .text, text: "收到", createdAt: 2, state: .delivered))
        model.selectedPeerID = peer.id

        #expect(model.removePeer(peer) == nil)
        #expect(model.peers.peers.isEmpty)
        #expect(model.messages.messages.isEmpty)
        #expect(!exists(first))
        #expect(!exists(second))
        #expect(PeerStore(fileURL: model.paths.peersFile).peers.isEmpty)
        #expect(MessageStore(fileURL: model.paths.messagesFile).messages.isEmpty)
        #expect(model.selectedPeerID == nil)
    }

    @Test func undeletableFileIsReportedAndTheDeviceIsStillRemoved() throws {
        let (model, peer) = try makeModel()
        let loose = try receive("截图.png", in: model, from: peer)
        let stuck = try receive("纪要.pdf", in: model, from: peer)
        // 目录只读，里面的文件删不掉。以 root 跑的时候权限拦不住 root，这条用例不成立
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path) }

        #expect(
            model.removePeer(peer)
                == "已移除「平板」，但有 1 个收到的文件没删掉。要腾出空间，可以在设置里点「收到的文件」旁边的「在访达中显示」，手动删除。"
        )
        #expect(model.peers.peers.isEmpty)
        #expect(model.messages.messages.isEmpty)
        #expect(!exists(loose))
        #expect(exists(stuck))
    }

    @Test func unsavedConversationKeepsTheDeviceAndRetryingFinishesTheJob() throws {
        let (model, peer) = try makeModel()
        let file = try receive("截图.png", in: model, from: peer)
        try model.messages.append(Message(peerID: peer.id, direction: .sent, kind: .text, text: "收到", createdAt: 2, state: .delivered))
        // 数据目录只读，会话记录写不进盘
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: model.paths.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: model.paths.root.path) }

        let notice = model.removePeer(peer)
        #expect(notice?.hasPrefix("没能移除「平板」：") == true)
        #expect(notice?.hasSuffix("这台设备还留在列表里，可以稍后再试一次。") == true)
        #expect(model.peers.peers == [peer])
        #expect(model.messages.messages.count == 2)
        #expect(MessageStore(fileURL: model.paths.messagesFile).messages.count == 2)
        #expect(!exists(file))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: model.paths.root.path)
        #expect(model.removePeer(peer) == nil)
        #expect(model.peers.peers.isEmpty)
        #expect(model.messages.messages.isEmpty)
        #expect(PeerStore(fileURL: model.paths.peersFile).peers.isEmpty)
    }

    @Test func unsavedPeerListKeepsTheDeviceAndRetryingFinishesTheJob() throws {
        let (model, peer) = try makeModel()
        let file = try receive("截图.png", in: model, from: peer)
        // 把 peers.json 换成一个目录，写盘必失败
        try FileManager.default.removeItem(at: model.paths.peersFile)
        try FileManager.default.createDirectory(at: model.paths.peersFile, withIntermediateDirectories: true)

        let notice = model.removePeer(peer)
        #expect(notice?.hasPrefix("没能移除「平板」：") == true)
        #expect(notice?.hasSuffix("这台设备还留在列表里，可以稍后再试一次。") == true)
        #expect(model.peers.peers == [peer])
        #expect(model.messages.messages.isEmpty)
        #expect(!exists(file))

        try FileManager.default.removeItem(at: model.paths.peersFile)
        #expect(model.removePeer(peer) == nil)
        #expect(model.peers.peers.isEmpty)
        #expect(PeerStore(fileURL: model.paths.peersFile).peers.isEmpty)
    }
}
