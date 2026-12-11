import AppKit
import RemoteSyncCore
import SwiftUI
import Testing
@testable import RemoteSync

/// 消息行离屏摆一遍，量气泡离会话区两边多远。渲成位图再量像素，不靠人看图：
/// 2026-12-07 外框忘了写对齐，窗口一宽短消息全浮到行中间，当时出图的测试是绿的
@MainActor
struct MessageRowLayoutTests {
    @Test func bubbleHugsItsSide() throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "remotesync-layout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = AppModel(paths: AppPaths(root: scratch))
        let long = String(repeating: "这是一段比较长的文字，用来看折行之后还贴不贴边。", count: 6)
        for sent in [false, true] {
            for text in ["在，稍等", long] {
                let message = Message(peerID: UUID(), direction: sent ? .sent : .received, kind: .text, text: text, createdAt: 0, state: .delivered)
                // 列表在外面加的那一层内边距要带上，量的才是气泡离会话区边的距离
                let row = MessageRow(message: message, progress: nil).padding(Theme.chatInsets)
                let (leading, trailing) = try contentInsets(row, name: "\(sent ? "sent" : "received")-\(text.count)", model: model)
                let own = sent ? trailing : leading
                #expect(abs(own - Theme.chatInsets) < 0.5, "\(sent ? "发出" : "收到")的气泡离自己这一侧 \(own) 点，应为 \(Theme.chatInsets)")
            }
        }
    }

    /// 渲成位图，返回内容离左边和右边各多少点。设了 REMOTESYNC_RENDER_DIR 就把量过的图存下来，数字不对时打开看
    private func contentInsets<V: View>(_ view: V, name: String, model: AppModel) throws -> (leading: CGFloat, trailing: CGFloat) {
        let width: CGFloat = 1036, height: CGFloat = 200
        // 根视图不撑满的话内容只有自己那么高、上下居中，位图上下是透明带
        let root = view.environment(model).frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let deadline = Date.now.addingTimeInterval(0.3)
        while Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()
        }
        let bounds = hosting.bounds
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: bounds) else {
            Issue.record("建不出位图")
            return (0, 0)
        }
        // 先画再取，反了取到的是空的
        hosting.cacheDisplay(in: bounds, to: rep)
        guard let image = rep.cgImage else {
            Issue.record("取不出位图")
            return (0, 0)
        }
        if let raw = ProcessInfo.processInfo.environment["REMOTESYNC_RENDER_DIR"], !raw.isEmpty {
            let out = URL(filePath: raw, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: out.appending(path: "row-layout-\(name).png"))
        }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        drawn?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let scale = CGFloat(image.width) / CGFloat(width)
        func color(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
            let i = (y * image.width + x) * 4
            return (pixels[i], pixels[i + 1], pixels[i + 2])
        }
        // 上边距里肯定是空的
        let background = color(image.width / 2, Int(8 * scale))
        var minX = image.width, maxX = -1
        for y in stride(from: 0, to: image.height, by: max(1, Int(scale))) {
            for x in 0 ..< image.width {
                // 四角是透明的圆角，不算内容
                let alpha = pixels[(y * image.width + x) * 4 + 3]
                if alpha == 255, color(x, y) != background {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                }
            }
        }
        guard minX <= maxX else {
            Issue.record("位图里没扫到内容")
            return (0, 0)
        }
        return (CGFloat(minX) / scale, CGFloat(image.width - maxX - 1) / scale)
    }
}
