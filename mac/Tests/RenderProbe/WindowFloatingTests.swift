import AppKit
import RemoteSyncCore
import SwiftUI
import TestScratch
import Testing
@testable import RemoteSync

/// 「窗口置顶」接到主窗口的层级上（SPEC §4.3）。窗口从不上屏，只读它的 level
@MainActor
@Suite struct WindowFloatingTests {
    /// 一个不上屏的窗口。被禁止的应用不会把窗口显示出来，也不会来抢焦点
    private func makeWindow() -> NSWindow {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private func makeModel() -> AppModel {
        let root = TestScratch.make("RemoteSyncFloating")
        return AppModel(paths: AppPaths(root: root))
    }

    @Test func defaultsToANormalWindow() {
        let model = makeModel()
        let window = makeWindow()
        defer { window.orderOut(nil) }
        model.attachMainWindow(window)

        #expect(!model.mainWindowFloating)
        #expect(window.level == .normal)
    }

    @Test func floatingPutsTheMainWindowAboveNormalWindowsAndBack() {
        let model = makeModel()
        let window = makeWindow()
        defer { window.orderOut(nil) }
        model.attachMainWindow(window)

        model.setMainWindowFloating(true)
        #expect(model.mainWindowFloating)
        #expect(window.level == .floating)

        model.setMainWindowFloating(false)
        #expect(!model.mainWindowFloating)
        #expect(window.level == .normal)
    }

    @Test func theChoiceAppliesToAWindowThatAttachesLater() {
        let model = makeModel()
        model.setMainWindowFloating(true)
        let window = makeWindow()
        defer { window.orderOut(nil) }

        model.attachMainWindow(window)

        #expect(window.level == .floating)
    }
}
