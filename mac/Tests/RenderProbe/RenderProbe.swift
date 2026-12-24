import AppKit
import enum RemoteLinkCore.AccessToken
import RemoteSyncCore
import SwiftUI
import Testing
@testable import RemoteSync

/// 把界面视图离屏渲成 PNG，不开窗口、不截用户的屏幕，锁屏时也能用。
/// 系统列表和工具栏离屏画不出来，侧栏行、窗口工具栏、菜单栏和提示条要上真机看。
/// 只有设了 REMOTESYNC_RENDER_DIR 才渲染，平时随 swift test 直接通过。
@MainActor
struct RenderProbe {
    @Test func render() throws {
        guard let raw = ProcessInfo.processInfo.environment["REMOTESYNC_RENDER_DIR"], !raw.isEmpty else { return }
        let out = URL(filePath: raw, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appending(path: "remotesync-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let model = AppModel(paths: AppPaths(root: scratch.appending(path: "data")))
        let pad = try model.peers.upsert(Peer(name: "小米平板", host: "100.64.1.8", port: 57_290, token: AccessToken.generate(), platform: "android"))
        let office = try model.peers.upsert(Peer(name: "公司的 Mac", host: "mac-mini.ts.net", port: 57_290, token: AccessToken.generate(), platform: "macos"))

        let minute: Int64 = 60_000
        let now = Time.nowMilliseconds()
        let sending = Message(peerID: pad.id, direction: .sent, kind: .file, fileName: "产品需求文档.pdf", mimeType: "application/pdf", fileSize: 2_483_712, createdAt: now - 20 * minute, state: .sending)
        model.sender.progress.update(TransferProgress.Entry(fraction: 0.42, bytesPerSecond: 2_400_000, remainingSeconds: 80), for: sending.id)
        let long = "这是一段比较长的文字，用来看气泡最多能撑到多宽、折行之后行高和内边距是什么样子。第二行继续写一些内容，让它至少折到三行。第三行。"
        // 文件要真的在，发完的文件气泡下面才有「打开」和「在访达中显示」
        let pdf = scratch.appending(path: "产品需求文档.pdf")
        try Data(repeating: 0, count: 16).write(to: pdf)
        for message in [
            Message(peerID: pad.id, direction: .received, kind: .text, text: "在吗？帮我把刚才那个 PDF 发我一下", createdAt: now - 55 * minute),
            Message(peerID: pad.id, direction: .sent, kind: .text, text: "在，稍等", createdAt: now - 54 * minute, state: .delivered),
            Message(peerID: pad.id, direction: .received, kind: .text, text: "回放在这：https://example.com/replay/42?t=90，看完告诉我。", createdAt: now - 53 * minute),
            Message(peerID: pad.id, direction: .sent, kind: .text, text: "好，场地在 www.example-court.com/pitch-7，别迟到。", createdAt: now - 52 * minute, state: .delivered),
            // 没有断开点的长网址，看它在气泡里怎么折行
            Message(peerID: pad.id, direction: .sent, kind: .text, text: "https://github.com/apple/swift-nio/blob/main/Sources/NIOHTTP1/HTTPTypes.swift#L123-L456", createdAt: now - 51 * minute, state: .delivered),
            // 网址后面贴着零宽连接符时，留下来的末尾断在一个字的中间，看气泡拼不拼得出这一段
            Message(peerID: pad.id, direction: .received, kind: .text, text: "https://example.com/mi\u{200C}xo", createdAt: now - 50 * minute),
            Message(peerID: pad.id, direction: .sent, kind: .text, text: long, createdAt: now - 30 * minute, state: .delivered),
            Message(peerID: pad.id, direction: .sent, kind: .text, text: "这条发不出去", createdAt: now - 25 * minute, state: .failed(message: "对方没有回应")),
            Message(peerID: pad.id, direction: .received, kind: .file, fileName: "截图 2026-12-05 09.41.07.png", mimeType: "image/png", fileSize: 348_212, createdAt: now - 5 * minute),
            Message(peerID: pad.id, direction: .sent, kind: .file, fileName: "产品需求文档.pdf", fileURL: pdf, mimeType: "application/pdf", fileSize: 2_483_712, createdAt: now - 3 * minute, state: .delivered),
            sending,
            Message(peerID: pad.id, direction: .received, kind: .text, text: "收到了，谢谢", createdAt: now - minute),
        ] {
            try model.messages.append(message)
        }
        let attachment = scratch.appending(path: "会议纪要.docx")
        try Data(repeating: 0, count: 48_128).write(to: attachment)
        model.attach(urls: [attachment], to: pad.id)
        model.selectedPeerID = pad.id

        try snapshot(ContentView(), "window", 880, 600, model, out)
        try snapshot(ChatView(peer: pad), "chat", 660, 600, model, out)
        // 视口拉高到装得下全部消息，离屏时列表滚不到底
        try snapshot(ChatView(peer: pad), "chat-full", 660, 1150, model, out)
        try snapshot(ChatView(peer: office), "chat-empty", 660, 600, model, out)
        try snapshot(NoPeerView(), "nopeer", 660, 600, model, out)
        try snapshot(AddPeerSheet(defaultPort: 57_290), "addpeer", 520, 460, model, out)
        try snapshot(SettingsView(), "settings", 520, 500, model, out)
    }

    @MainActor
    private func snapshot<V: View>(_ view: V, _ name: String, _ width: CGFloat, _ height: CGFloat, _ model: AppModel, _ out: URL) throws {
        for (scheme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let hosting = NSHostingView(rootView: view.environment(model).background(Color(nsColor: .windowBackgroundColor)))
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            hosting.appearance = NSAppearance(named: appearance)
            let deadline = Date.now.addingTimeInterval(0.8)
            while Date.now < deadline {
                RunLoop.current.run(until: Date.now.addingTimeInterval(0.05))
                hosting.layoutSubtreeIfNeeded()
            }
            let bounds = hosting.bounds
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: bounds) else {
                Issue.record("建不出位图 \(name) \(scheme)")
                continue
            }
            hosting.cacheDisplay(in: bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                Issue.record("存不成 PNG \(name) \(scheme)")
                continue
            }
            try png.write(to: out.appending(path: "\(name)-\(scheme).png"))
        }
    }
}
