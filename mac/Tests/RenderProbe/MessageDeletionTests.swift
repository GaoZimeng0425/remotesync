import Foundation
import TestScratch
import Testing
@testable import RemoteSync
import RemoteSyncCore

/// 删除消息与清空会话从界面模型到落盘的整条路。在路上的消息不动，删不掉的文件和存不下来的记录都要说给用户
@MainActor
@Suite struct MessageDeletionTests {
    private func makeModel() throws -> (model: AppModel, peer: Peer) {
        let root = TestScratch.make("RemoteSyncMessageDeletion")
        let model = AppModel(paths: AppPaths(root: root))
        let peer = try model.peers.upsert(Peer(name: "平板", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        return (model, peer)
    }

    /// 造一份收到的文件，返回它所在的目录
    private func receive(_ name: String, in model: AppModel, from peer: Peer, at createdAt: Int64) throws -> URL {
        let directory = model.paths.receivedDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        try Data(repeating: 0, count: 16).write(to: url)
        try model.messages.append(
            Message(peerID: peer.id, direction: .received, kind: .file, fileName: name, fileURL: url, mimeType: "image/png", fileSize: 16, createdAt: createdAt)
        )
        return directory
    }

    /// 造一份自己发的文件，返回原文件的位置。原文件在数据目录外面
    private func send(_ name: String, in model: AppModel, to peer: Peer, at createdAt: Int64) throws -> URL {
        let url = TestScratch.make("RemoteSyncOriginal")
            .appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0, count: 16).write(to: url)
        try model.messages.append(
            Message(peerID: peer.id, direction: .sent, kind: .file, fileName: name, fileURL: url, mimeType: "image/png", fileSize: 16, createdAt: createdAt, state: .delivered)
        )
        return url
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    @Test func deletingAReceivedFileRemovesTheMessageAndTheFile() throws {
        let (model, peer) = try makeModel()
        let directory = try receive("截图.png", in: model, from: peer, at: 1)
        let message = try #require(model.messages.messages(for: peer.id).first)

        #expect(model.deleteMessage(message) == nil)
        #expect(model.messages.messages(for: peer.id).isEmpty)
        #expect(!exists(directory))
    }

    @Test func deletingASentFileKeepsTheOriginal() throws {
        let (model, peer) = try makeModel()
        let original = try send("草稿.pdf", in: model, to: peer, at: 1)
        let message = try #require(model.messages.messages(for: peer.id).first)

        #expect(model.deleteMessage(message) == nil)
        #expect(model.messages.messages(for: peer.id).isEmpty)
        #expect(exists(original))
    }

    @Test func deletingAMessageOnTheWayChangesNothing() throws {
        let (model, peer) = try makeModel()
        let original = TestScratch.make("RemoteSyncOriginal")
            .appending(path: "排队中的.pdf")
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0, count: 16).write(to: original)
        let queued = Message(peerID: peer.id, direction: .sent, kind: .file, fileName: "排队中的.pdf", fileURL: original, mimeType: "image/png", fileSize: 16, createdAt: 1)
        try model.messages.append(queued)
        let sending = Message(peerID: peer.id, direction: .sent, kind: .text, text: "发送中", createdAt: 2, state: .sending)
        try model.messages.append(sending)

        #expect(model.deleteMessage(queued) == nil)
        #expect(model.deleteMessage(sending) == nil)
        #expect(model.messages.messages(for: peer.id) == [queued, sending])
        #expect(exists(original))
    }

    @Test func cancellingAFileOnTheWayRemovesTheMessage() throws {
        let (model, peer) = try makeModel()
        let original = TestScratch.make("RemoteSyncOriginal")
            .appending(path: "排队中的.pdf")
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0, count: 16).write(to: original)
        let queued = Message(peerID: peer.id, direction: .sent, kind: .file, fileName: "排队中的.pdf", fileURL: original, mimeType: "image/png", fileSize: 16, createdAt: 1)
        try model.messages.append(queued)

        #expect(model.cancelSend(queued) == nil)
        #expect(model.messages.messages(for: peer.id).isEmpty)
        #expect(model.actionNotice == nil)
        #expect(exists(original))
    }

    @Test func cancellingATextOnTheWayChangesNothing() throws {
        let (model, peer) = try makeModel()
        let sending = Message(peerID: peer.id, direction: .sent, kind: .text, text: "发送中", createdAt: 1, state: .sending)
        try model.messages.append(sending)

        #expect(model.cancelSend(sending) == nil)
        #expect(model.messages.messages(for: peer.id) == [sending])
        #expect(model.actionNotice == nil)
    }

    @Test func aFailedCancelKeepsTheMessageAndSaysSo() throws {
        let (model, peer) = try makeModel()
        let original = TestScratch.make("RemoteSyncOriginal")
            .appending(path: "排队中的.pdf")
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0, count: 16).write(to: original)
        let queued = Message(peerID: peer.id, direction: .sent, kind: .file, fileName: "排队中的.pdf", fileURL: original, mimeType: "image/png", fileSize: 16, createdAt: 1)
        try model.messages.append(queued)
        // 数据目录只读，取消要写的记录写不进盘
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: model.paths.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: model.paths.root.path) }

        let notice = model.cancelSend(queued)
        #expect(notice?.hasPrefix("没能取消发送：") == true)
        #expect(notice?.hasSuffix("它还在发送，可以稍后再试一次。") == true)
        #expect(model.messages.messages(for: peer.id) == [queued])
        #expect(exists(original))
    }

    @Test func aFileLeftBehindIsWordedExactly() throws {
        let (model, peer) = try makeModel()
        let directory = try receive("纪要.pdf", in: model, from: peer, at: 1)
        let message = try #require(model.messages.messages(for: peer.id).first)
        // 目录只读，里面的文件删不掉。以 root 跑的时候权限拦不住 root，这条用例不成立
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }

        #expect(
            model.deleteMessage(message)
                == "消息已删除，但它的文件没删掉。要腾出空间，可以在设置里点「收到的文件」旁边的「在访达中显示」，手动删除。"
        )
        #expect(model.messages.messages(for: peer.id).isEmpty)
        #expect(exists(directory))
    }

    @Test func aFailedWriteKeepsTheMessageAndSaysSo() throws {
        let (model, peer) = try makeModel()
        let directory = try receive("截图.png", in: model, from: peer, at: 1)
        let message = try #require(model.messages.messages(for: peer.id).first)
        // 数据目录只读，记录写不进盘
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: model.paths.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: model.paths.root.path) }

        let notice = model.deleteMessage(message)
        #expect(notice?.hasPrefix("没能删除这条消息：") == true)
        #expect(notice?.hasSuffix("它还留在会话里，可以稍后再试一次。") == true)
        #expect(model.messages.messages(for: peer.id) == [message])
        #expect(!exists(directory))
    }

    @Test func clearingRemovesSettledMessagesAndKeepsThoseOnTheWay() throws {
        let (model, peer) = try makeModel()
        let received = try receive("截图.png", in: model, from: peer, at: 1)
        let original = try send("草稿.pdf", in: model, to: peer, at: 2)
        let sentText = Message(peerID: peer.id, direction: .sent, kind: .text, text: "已送达", createdAt: 3, state: .delivered)
        try model.messages.append(sentText)
        let queued = Message(peerID: peer.id, direction: .sent, kind: .text, text: "排队中", createdAt: 4)
        try model.messages.append(queued)
        let sending = Message(peerID: peer.id, direction: .sent, kind: .text, text: "发送中", createdAt: 5, state: .sending)
        try model.messages.append(sending)

        #expect(model.clearConversation(peerID: peer.id) == nil)
        #expect(model.messages.messages(for: peer.id) == [queued, sending])
        #expect(!exists(received))
        #expect(exists(original))
        #expect(model.peers.peers == [peer])
    }

    @Test func clearingWithAFileLeftBehindIsWordedExactly() throws {
        let (model, peer) = try makeModel()
        let loose = try receive("截图.png", in: model, from: peer, at: 1)
        let stuck = try receive("纪要.pdf", in: model, from: peer, at: 2)
        // 目录只读，里面的文件删不掉。以 root 跑的时候权限拦不住 root，这条用例不成立
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path) }

        #expect(
            model.clearConversation(peerID: peer.id)
                == "已清空会话，但有 1 个文件没删掉。要腾出空间，可以在设置里点「收到的文件」旁边的「在访达中显示」，手动删除。"
        )
        #expect(model.messages.messages(for: peer.id).isEmpty)
        #expect(!exists(loose))
        #expect(exists(stuck))
    }

    @Test func clearingWithAFailedWriteKeepsTheMessagesAndSaysSo() throws {
        let (model, peer) = try makeModel()
        let directory = try receive("截图.png", in: model, from: peer, at: 1)
        let sentText = Message(peerID: peer.id, direction: .sent, kind: .text, text: "已送达", createdAt: 2, state: .delivered)
        try model.messages.append(sentText)
        // 数据目录只读，记录写不进盘
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: model.paths.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: model.paths.root.path) }

        let notice = model.clearConversation(peerID: peer.id)
        #expect(notice?.hasPrefix("没能清空会话：") == true)
        #expect(notice?.hasSuffix("消息还留在会话里，可以稍后再试一次。") == true)
        #expect(model.messages.messages(for: peer.id).count == 2)
        #expect(!exists(directory))
    }

    @Test func theLatestMessageStopsBeingTheDeletedOne() throws {
        let (model, peer) = try makeModel()
        let first = Message(peerID: peer.id, direction: .received, kind: .text, text: "先来", createdAt: 1)
        try model.messages.append(first)
        let last = Message(peerID: peer.id, direction: .sent, kind: .text, text: "后来", createdAt: 2, state: .delivered)
        try model.messages.append(last)
        #expect(model.messages.lastMessage(for: peer.id) == last)

        #expect(model.deleteMessage(last) == nil)
        #expect(model.messages.lastMessage(for: peer.id) == first)

        #expect(model.clearConversation(peerID: peer.id) == nil)
        #expect(model.messages.lastMessage(for: peer.id) == nil)
    }
}
