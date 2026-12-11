import Foundation
import Testing
@testable import RemoteSyncCore

/// 一条消息的菜单里有哪些操作。和 Android 的同一组用例对得上：在路上的文件只有取消发送，在路上的文字什么都不能做
struct MessageActionTests {
    private static func message(
        _ kind: MessageKind, _ direction: MessageDirection, _ state: DeliveryState = .delivered, file: String? = nil
    ) -> Message {
        Message(
            peerID: UUID(), direction: direction, kind: kind,
            text: kind == .text ? "一段字" : nil,
            fileName: file, fileURL: file.map { URL(filePath: "/tmp/\($0)") },
            mimeType: file, fileSize: file.map { _ in 16 }, createdAt: 1, state: state
        )
    }

    @Test func aReceivedTextMessageCanBeCopiedAndDeleted() {
        #expect(Self.message(.text, .received).actions(fileExists: false) == [.copy, .delete])
    }

    @Test func aSentTextMessageCanBeCopiedAndDeletedWhetherItArrivedOrNot() {
        #expect(Self.message(.text, .sent, .delivered).actions(fileExists: false) == [.copy, .delete])
        #expect(Self.message(.text, .sent, .failed(message: "对方没有回应")).actions(fileExists: false) == [.copy, .delete])
    }

    @Test func aFileThatIsStillThereCanBeOpenedShownAndDeleted() {
        #expect(Self.message(.file, .received, file: "截图.png").actions(fileExists: true) == [.open, .showInFinder, .delete])
        #expect(Self.message(.file, .sent, file: "截图.png").actions(fileExists: true) == [.open, .showInFinder, .delete])
    }

    @Test func aFileThatIsGoneCanOnlyBeDeleted() {
        #expect(Self.message(.file, .received, file: "截图.png").actions(fileExists: false) == [.delete])
        #expect(Self.message(.file, .sent, .failed(message: "对方没有回应"), file: "截图.png").actions(fileExists: false) == [.delete])
    }

    @Test func aFileOnTheWayCanOnlyBeCancelled() {
        for state in [DeliveryState.queued, .sending] {
            #expect(Self.message(.file, .sent, state, file: "截图.png").actions(fileExists: true) == [.cancelSend])
        }
    }

    @Test func aTextMessageOnTheWayHasNothing() {
        for state in [DeliveryState.queued, .sending] {
            #expect(Self.message(.text, .sent, state).actions(fileExists: false).isEmpty)
        }
    }
}
