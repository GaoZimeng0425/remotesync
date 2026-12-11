import Foundation
import TestScratch
import Testing
@testable import RemoteSyncCore

/// 删掉一组消息和它们带着的文件。文件先走、记录后走，记录写不下来要停住，删不掉的文件要报上来
@MainActor
struct MessageRemovalTests {
    private func makeStore() throws -> (paths: AppPaths, store: MessageStore) {
        let paths = AppPaths(root: TestScratch.make("RemoteSyncMessageRemoval"))
        try paths.prepare()
        return (paths, MessageStore(fileURL: paths.messagesFile))
    }

    /// 造一条带文件的收到消息，文件放在 Received/<消息ID>/ 下
    private func receive(_ name: String, in paths: AppPaths, store: MessageStore) throws -> Message {
        let url = paths.receivedDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
            .appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0, count: 16).write(to: url)
        let message = Message(peerID: UUID(), direction: .received, kind: .file, fileName: name, fileURL: url, mimeType: "application/pdf", fileSize: 16, createdAt: 1)
        try store.append(message)
        return message
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    @Test func removingAReceivedFileRemovesTheDirectoryAndTheRecord() throws {
        let (paths, store) = try makeStore()
        let message = try receive("截图.png", in: paths, store: store)
        let directory = try #require(message.fileURL?.deletingLastPathComponent())

        let left = try MessageRemoval.remove([message], from: store)

        #expect(left.isEmpty)
        #expect(store.messages.isEmpty)
        #expect(!exists(directory))
        #expect(MessageStore(fileURL: paths.messagesFile).messages.isEmpty)
    }

    @Test func removingASentFileLeavesTheOriginalWhereItIs() throws {
        let (_, store) = try makeStore()
        // 自己发的 fileURL 指用户的原文件，放在数据目录外面
        let original = TestScratch.make("RemoteSyncOriginal")
            .appending(path: "草稿.pdf")
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0, count: 16).write(to: original)
        let message = Message(peerID: UUID(), direction: .sent, kind: .file, fileName: "草稿.pdf", fileURL: original, mimeType: "application/pdf", fileSize: 16, createdAt: 1, state: .delivered)
        try store.append(message)

        let left = try MessageRemoval.remove([message], from: store)

        #expect(left.isEmpty)
        #expect(store.messages.isEmpty)
        #expect(exists(original))
    }

    @Test func removingATextMessageOnlyRemovesTheRecord() throws {
        let (paths, store) = try makeStore()
        let message = Message(peerID: UUID(), direction: .received, kind: .text, text: "在吗", createdAt: 1)
        try store.append(message)

        let left = try MessageRemoval.remove([message], from: store)

        #expect(left.isEmpty)
        #expect(store.messages.isEmpty)
        #expect(MessageStore(fileURL: paths.messagesFile).messages.isEmpty)
    }

    @Test func aFileThatCannotBeDeletedIsReportedAndTheRecordStillGoes() throws {
        let (paths, store) = try makeStore()
        let message = try receive("纪要.pdf", in: paths, store: store)
        let directory = try #require(message.fileURL?.deletingLastPathComponent())
        // 目录只读，里面的文件删不掉。以 root 跑的时候权限拦不住 root，这条用例不成立
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }

        let left = try MessageRemoval.remove([message], from: store)

        #expect(left == [directory])
        #expect(store.messages.isEmpty)
        #expect(exists(directory))
    }

    @Test func aRecordThatCannotBeWrittenThrowsAfterTheFileIsGone() throws {
        let (paths, store) = try makeStore()
        let message = try receive("截图.png", in: paths, store: store)
        let directory = try #require(message.fileURL?.deletingLastPathComponent())
        // 数据目录只读，记录写不进盘
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: paths.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.root.path) }

        #expect(throws: (any Error).self) {
            try MessageRemoval.remove([message], from: store)
        }
        #expect(store.messages == [message])
        #expect(!exists(directory))
    }

    @Test func anEmptyListDoesNothing() throws {
        let (paths, store) = try makeStore()

        let left = try MessageRemoval.remove([], from: store)

        #expect(left.isEmpty)
        #expect(store.messages.isEmpty)
        #expect(MessageStore(fileURL: paths.messagesFile).messages.isEmpty)
    }

    @Test func aMessageAlreadyGoneDoesNotFail() throws {
        let (paths, store) = try makeStore()
        let message = try receive("截图.png", in: paths, store: store)

        _ = try MessageRemoval.remove([message], from: store)
        let left = try MessageRemoval.remove([message], from: store)

        #expect(left.isEmpty)
        #expect(store.messages.isEmpty)
        #expect(MessageStore(fileURL: paths.messagesFile).messages.isEmpty)
    }

    @Test func aFailedWriteLeavesTheMessagesInMemory() throws {
        let (paths, store) = try makeStore()
        let kept = Message(peerID: UUID(), direction: .received, kind: .text, text: "留着", createdAt: 1)
        let doomed = Message(peerID: kept.peerID, direction: .received, kind: .text, text: "删掉", createdAt: 2)
        try store.append(kept)
        try store.append(doomed)
        // 数据目录只读，记录写不进盘
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: paths.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.root.path) }

        #expect(throws: (any Error).self) {
            try store.remove(ids: [doomed.id])
        }
        #expect(store.messages == [kept, doomed])

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.root.path)
        #expect(MessageStore(fileURL: paths.messagesFile).messages == [kept, doomed])
    }
}
