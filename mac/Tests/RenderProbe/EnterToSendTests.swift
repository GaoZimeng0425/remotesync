import AppKit
import RemoteSyncCore
import SwiftUI
import TestScratch
import Testing
@testable import RemoteSync

/// 「回车发送」开着时输入框里的回车就是发送（SPEC §5.5、§6 第 34 条），草稿按会话各留各的。
/// 窗口从不上屏，事件交给 NSApp.sendEvent，本地按键监听在它里面被调
@MainActor
@Suite struct EnterToSendTests {
    private func makeModel() throws -> (model: AppModel, peer: Peer) {
        let root = TestScratch.make("RemoteSyncEnter")
        let model = AppModel(paths: AppPaths(root: root))
        let peer = try model.peers.upsert(Peer(name: "平板", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        model.selectedPeerID = peer.id
        return (model, peer)
    }

    /// 一个不上屏的窗口，里面是真实的会话输入栏。`focused` 为真时输入框背后的文本视图是第一响应者，同用户点了进去
    private func makeWindow(model: AppModel, peerID: UUID, focused: Bool = true, isMain: Bool = true) throws -> NSWindow {
        // 被禁止的应用不会把窗口显示出来，也不会来抢焦点
        NSApplication.shared.setActivationPolicy(.prohibited)
        let hosting = NSHostingView(rootView: ComposerView(peerID: peerID).environment(model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        if isMain {
            model.attachMainWindow(window)
        }
        if focused {
            // SwiftUI 要过一轮布局才把输入框背后的系统文本框建出来，建出来之前设不了第一响应者
            var field: NSTextField?
            func find(_ view: NSView) {
                if let text = view as? NSTextField, field == nil { field = text }
                for sub in view.subviews { find(sub) }
            }
            var waited = 0.0
            while waited < 2 {
                RunLoop.main.run(until: Date() + 0.05)
                waited += 0.05
                field = nil
                find(hosting)
                if let field { window.makeFirstResponder(field) }
                if window.firstResponder is NSTextView { break }
            }
            try #require(window.firstResponder is NSTextView)
        }
        return window
    }

    private func returnEvent(in window: NSWindow, _ flags: NSEvent.ModifierFlags = [], keyCode: UInt16 = 36) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: keyCode
        )!
    }

    private func sentTexts(of model: AppModel, peerID: UUID) -> [String] {
        model.messages.messages(for: peerID).filter { $0.direction == .sent && $0.kind == .text }.map { $0.text ?? "" }
    }

    private func sentFileCount(of model: AppModel, peerID: UUID) -> Int {
        model.messages.messages(for: peerID).filter { $0.direction == .sent && $0.kind == .file }.count
    }

    @Test func enterSendsAndClearsTheDraftWhenTheToggleIsOn() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(true) == nil)
        let window = try makeWindow(model: model, peerID: peer.id)
        defer { window.orderOut(nil) }
        #expect(!window.isVisible)
        model.observePasteShortcut()
        model.setDraft("你好", for: peer.id)

        NSApp.sendEvent(returnEvent(in: window))

        #expect(sentTexts(of: model, peerID: peer.id) == ["你好"])
        #expect(model.draft(for: peer.id) == "")
    }

    /// 新装的配置不动设置，回车就是发送
    @Test func enterSendsRightAfterAFreshInstall() throws {
        let (model, peer) = try makeModel()
        #expect(model.enterToSend)
        let window = try makeWindow(model: model, peerID: peer.id)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        model.setDraft("你好", for: peer.id)

        NSApp.sendEvent(returnEvent(in: window))

        #expect(sentTexts(of: model, peerID: peer.id) == ["你好"])
        #expect(model.draft(for: peer.id) == "")
    }

    @Test func enterIsLeftToTheFieldWhenTheToggleIsOff() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(false) == nil)
        let window = try makeWindow(model: model, peerID: peer.id)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        model.setDraft("你好", for: peer.id)

        NSApp.sendEvent(returnEvent(in: window))

        #expect(sentTexts(of: model, peerID: peer.id).isEmpty)
        #expect(model.draft(for: peer.id) == "你好")
    }

    @Test func shiftReturnIsStillANewLineWhenTheToggleIsOn() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(true) == nil)
        let window = try makeWindow(model: model, peerID: peer.id)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        model.setDraft("你好", for: peer.id)

        NSApp.sendEvent(returnEvent(in: window, [.shift]))

        #expect(sentTexts(of: model, peerID: peer.id).isEmpty)
        #expect(model.draft(for: peer.id) == "你好")
    }

    @Test func commandReturnIsLeftToTheSendKeyShortcut() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(true) == nil)
        let window = try makeWindow(model: model, peerID: peer.id)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        model.setDraft("你好", for: peer.id)

        NSApp.sendEvent(returnEvent(in: window, [.command]))

        #expect(sentTexts(of: model, peerID: peer.id).isEmpty)
        #expect(model.draft(for: peer.id) == "你好")
    }

    @Test func whitespaceOnlyDraftSendsNothing() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(true) == nil)
        let window = try makeWindow(model: model, peerID: peer.id)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        model.setDraft("   ", for: peer.id)

        NSApp.sendEvent(returnEvent(in: window))

        #expect(sentTexts(of: model, peerID: peer.id).isEmpty)
    }

    @Test func enterInAnotherWindowIsIgnored() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(true) == nil)
        let window = try makeWindow(model: model, peerID: peer.id, isMain: false)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        model.setDraft("你好", for: peer.id)

        NSApp.sendEvent(returnEvent(in: window))

        #expect(sentTexts(of: model, peerID: peer.id).isEmpty)
    }

    @Test func keypadEnterSendsToo() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(true) == nil)
        let window = try makeWindow(model: model, peerID: peer.id)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        model.setDraft("你好", for: peer.id)

        NSApp.sendEvent(returnEvent(in: window, keyCode: 76))

        #expect(sentTexts(of: model, peerID: peer.id) == ["你好"])
    }

    @Test func returnIsLeftToTheInputMethodWhileComposing() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(true) == nil)
        let window = try makeWindow(model: model, peerID: peer.id)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        model.setDraft("你好", for: peer.id)
        let view = try #require(window.firstResponder as? NSTextView)
        // 拼音还没上屏：输入法在文本视图里留着一段标记文字
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(view.hasMarkedText())

        NSApp.sendEvent(returnEvent(in: window))

        #expect(sentTexts(of: model, peerID: peer.id).isEmpty)
    }

    @Test func enterSendsPendingAttachmentsWithABlankDraft() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(true) == nil)
        let window = try makeWindow(model: model, peerID: peer.id)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        let file = FileManager.default.temporaryDirectory.appending(path: "RemoteSyncEnterFile-\(UUID().uuidString).txt")
        try Data("附件".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        model.attach(urls: [file], to: peer.id)

        NSApp.sendEvent(returnEvent(in: window))

        #expect(sentFileCount(of: model, peerID: peer.id) == 1)
        #expect(model.attachments(for: peer.id).isEmpty)
    }

    @Test func returnIsIgnoredWhenTheComposerIsNotFocused() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(true) == nil)
        let window = try makeWindow(model: model, peerID: peer.id, focused: false)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        model.setDraft("你好", for: peer.id)

        NSApp.sendEvent(returnEvent(in: window))

        #expect(sentTexts(of: model, peerID: peer.id).isEmpty)
    }

    @Test func returnIsIgnoredWithNoSelectedPeer() throws {
        let (model, peer) = try makeModel()
        #expect(model.setEnterToSend(true) == nil)
        let window = try makeWindow(model: model, peerID: peer.id)
        defer { window.orderOut(nil) }
        model.observePasteShortcut()
        model.setDraft("你好", for: peer.id)
        model.selectedPeerID = nil

        NSApp.sendEvent(returnEvent(in: window))

        #expect(sentTexts(of: model, peerID: peer.id).isEmpty)
    }

    @Test func draftsAreKeptPerPeerAndDroppedWithThePeer() throws {
        let (model, peerA) = try makeModel()
        let peerB = try model.peers.upsert(Peer(name: "乙", host: "100.64.1.9", port: 57_290, token: Tokens.generate()))

        model.setDraft("给甲的", for: peerA.id)
        model.setDraft("给乙的", for: peerB.id)
        #expect(model.draft(for: peerA.id) == "给甲的")
        #expect(model.draft(for: peerB.id) == "给乙的")

        #expect(model.removePeer(peerA) == nil)
        #expect(model.draft(for: peerA.id) == "")
        #expect(model.draft(for: peerB.id) == "给乙的")
    }

    @Test func setEnterToSendPersistsToConfigFile() throws {
        let (model, _) = try makeModel()
        #expect(model.setEnterToSend(false) == nil)
        #expect(!model.enterToSend)
        let text = String(decoding: try Data(contentsOf: model.paths.configFile), as: UTF8.self)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(saved["enterToSend"] as? Bool == false)

        #expect(model.setEnterToSend(true) == nil)
        #expect(model.enterToSend)
    }
}
