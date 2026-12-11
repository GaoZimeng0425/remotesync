import AppKit
import RemoteSyncCore
import SwiftUI
import TestScratch
import Testing
@testable import RemoteSync

/// 会话输入框里的 ⌘V 把剪贴板里的图片和文件送进待发送，从按键到待发送走的是界面模型里真实的那条路。
/// 窗口从不上屏，剪贴板用私有的，不碰一般剪贴板
@MainActor
@Suite struct PasteShortcutTests {
    private struct Composer: View {
        @State private var text = ""

        var body: some View {
            TextField("输入消息", text: $text, axis: .vertical).textFieldStyle(.plain)
        }
    }

    private static let png: Data = {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
    }()

    private func makeModel() throws -> (model: AppModel, peer: Peer) {
        let root = TestScratch.make("RemoteSyncPaste")
        let model = AppModel(paths: AppPaths(root: root))
        let peer = try model.peers.upsert(Peer(name: "平板", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        model.selectedPeerID = peer.id
        return (model, peer)
    }

    private func makeBoard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("dev.local.remotesync.tests.\(UUID().uuidString)"))
    }

    /// 一个不上屏的窗口，里面是输入框。`focused` 为真时输入框背后的文本视图是第一响应者，同用户点了进去
    private func makeWindow(model: AppModel, focused: Bool = true, isMain: Bool = true) -> NSWindow {
        // 被禁止的应用不会把窗口显示出来，也不会来抢焦点
        NSApplication.shared.setActivationPolicy(.prohibited)
        let hosting = NSHostingView(rootView: Composer())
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
        }
        return window
    }

    private func pasteEvent(in window: NSWindow, key: String = "v", _ flags: NSEvent.ModifierFlags = [.command]) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 9
        )!
    }

    @Test func aBitmapPastedIntoTheComposerBecomesAnAttachment() throws {
        let (model, peer) = try makeModel()
        let window = makeWindow(model: model)
        let board = makeBoard()
        defer {
            window.orderOut(nil)
            board.releaseGlobally()
        }
        try #require(window.firstResponder is NSTextView)
        let item = NSPasteboardItem()
        item.setData(Self.png, forType: .png)
        #expect(board.writeObjects([item]))

        let files = model.pastedFiles(for: pasteEvent(in: window), to: peer.id, from: board)
        #expect(files.count == 1)
        #expect(try Data(contentsOf: files[0]) == Self.png)
        #expect(!window.isVisible)

        model.attach(urls: files, to: peer.id)
        let pending = model.attachments(for: peer.id)
        #expect(pending.count == 1)
        #expect(pending.first?.name == "粘贴的图片.png")
        #expect(pending.first?.size == Int64(Self.png.count))
        #expect(model.composerError(for: peer.id) == nil)
    }

    @Test func aFileCopiedInTheFinderIsAttachedWhereItIs() throws {
        let (model, peer) = try makeModel()
        let window = makeWindow(model: model)
        let board = makeBoard()
        defer {
            window.orderOut(nil)
            board.releaseGlobally()
        }
        try #require(window.firstResponder is NSTextView)
        let file = model.paths.root.appending(path: "会议纪要.docx")
        try Data(repeating: 0, count: 48).write(to: file)
        #expect(board.writeObjects([file as NSURL]))

        #expect(model.pastedFiles(for: pasteEvent(in: window), to: peer.id, from: board) == [file])
        #expect(try FileManager.default.contentsOfDirectory(atPath: model.paths.pastedDirectory.path).isEmpty)
    }

    @Test func textIsLeftToTheField() throws {
        let (model, peer) = try makeModel()
        let window = makeWindow(model: model)
        let board = makeBoard()
        defer {
            window.orderOut(nil)
            board.releaseGlobally()
        }
        try #require(window.firstResponder is NSTextView)
        #expect(board.setString("一段字", forType: .string))

        #expect(model.pastedFiles(for: pasteEvent(in: window), to: peer.id, from: board).isEmpty)
        #expect(model.attachments(for: peer.id).isEmpty)
    }

    @Test func textAndImageTogetherAreLeftToTheField() throws {
        let (model, peer) = try makeModel()
        let window = makeWindow(model: model)
        let board = makeBoard()
        defer {
            window.orderOut(nil)
            board.releaseGlobally()
        }
        try #require(window.firstResponder is NSTextView)
        let item = NSPasteboardItem()
        item.setString("一段字", forType: .string)
        item.setData(Self.png, forType: .png)
        #expect(board.writeObjects([item]))

        #expect(model.pastedFiles(for: pasteEvent(in: window), to: peer.id, from: board).isEmpty)
        #expect(model.attachments(for: peer.id).isEmpty)
    }

    @Test func thePasteIsLeftAloneWhenTheFieldIsNotFocused() throws {
        let (model, peer) = try makeModel()
        let window = makeWindow(model: model, focused: false)
        let board = makeBoard()
        defer {
            window.orderOut(nil)
            board.releaseGlobally()
        }
        try #require(!(window.firstResponder is NSTextView))
        #expect(board.setData(Self.png, forType: .png))

        #expect(model.pastedFiles(for: pasteEvent(in: window), to: peer.id, from: board).isEmpty)
    }

    @Test func anotherWindowIsIgnored() throws {
        let (model, peer) = try makeModel()
        let window = makeWindow(model: model, isMain: false)
        let board = makeBoard()
        defer {
            window.orderOut(nil)
            board.releaseGlobally()
        }
        try #require(window.firstResponder is NSTextView)
        #expect(board.setData(Self.png, forType: .png))

        #expect(model.pastedFiles(for: pasteEvent(in: window), to: peer.id, from: board).isEmpty)
    }

    @Test func onlyCommandVIsTaken() throws {
        let (model, peer) = try makeModel()
        let window = makeWindow(model: model)
        let board = makeBoard()
        defer {
            window.orderOut(nil)
            board.releaseGlobally()
        }
        try #require(window.firstResponder is NSTextView)
        #expect(board.setData(Self.png, forType: .png))

        #expect(model.pastedFiles(for: pasteEvent(in: window, key: "c"), to: peer.id, from: board).isEmpty)
        #expect(model.pastedFiles(for: pasteEvent(in: window, key: "v", [.command, .shift]), to: peer.id, from: board).isEmpty)
    }

    @Test func anUndecodableBitmapSaysSoInsteadOfDisappearing() throws {
        let (model, peer) = try makeModel()
        let window = makeWindow(model: model)
        let board = makeBoard()
        defer {
            window.orderOut(nil)
            board.releaseGlobally()
        }
        try #require(window.firstResponder is NSTextView)
        #expect(board.setData(Data("不是图片".utf8), forType: .tiff))

        #expect(model.pastedFiles(for: pasteEvent(in: window), to: peer.id, from: board).isEmpty)
        #expect(model.composerError(for: peer.id) == "剪贴板里的图片存不下来，可以换一张再试。")
        #expect(try FileManager.default.contentsOfDirectory(atPath: model.paths.pastedDirectory.path).isEmpty)
    }
}
