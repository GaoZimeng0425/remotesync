import AppKit
import RemoteSyncCore
import SwiftUI
import Testing
@testable import RemoteSync

/// 传输状态行的版式：渲成位图量像素。文字格和整行是定宽的，速度一跳气泡宽度不能跟着抖
@MainActor
struct TransferLineTests {
    private func sendingMessage() -> Message {
        Message(peerID: UUID(), direction: .sent, kind: .file, fileName: "产品需求文档.pdf", mimeType: "application/pdf", fileSize: 2_483_712, createdAt: 0, state: .sending)
    }

    private func entry(_ fraction: Double, _ bytesPerSecond: Double?, _ remainingSeconds: TimeInterval?) -> TransferProgress.Entry {
        TransferProgress.Entry(fraction: fraction, bytesPerSecond: bytesPerSecond, remainingSeconds: remainingSeconds)
    }

    @Test func stateLineWithSpeedIsWiderThanPercentOnly() throws {
        let message = sendingMessage()
        let withSpeed = try contentWidth(FileBubble(message: message, progress: entry(0.42, 2_400_000, 80)).stateLine, name: "state-with-speed")
        let percentOnly = try contentWidth(FileBubble(message: message, progress: entry(0.42, nil, nil)).stateLine, name: "state-percent-only")
        #expect(withSpeed > percentOnly)
        let bubble = try contentWidth(FileBubble(message: message, progress: entry(0.42, 2_400_000, 80)), name: "bubble-with-speed")
        #expect(bubble <= 380, "气泡宽 \(bubble)，超过了 380 的封顶")
    }

    @Test func bubbleWidthStaysPutWhileTheTextChanges() throws {
        let message = sendingMessage()
        var first: CGFloat = -1
        for (name, sample) in [
            ("speed", entry(0.42, 2_400_000, 80)),
            ("percent", entry(0.42, nil, nil)),
            ("longest", entry(1.0, 999_000, 3599)),
        ] {
            let width = try contentWidth(FileBubble(message: message, progress: sample), name: "bubble-\(name)")
            if first < 0 {
                first = width
            } else {
                #expect(abs(width - first) < 0.5, "\(name) 时气泡宽 \(width)，第一次量到 \(first)")
            }
        }
    }

    /// 渲成位图，返回里面亮出来的内容的宽度。设了 REMOTESYNC_RENDER_DIR 就把量过的图存下来
    private func contentWidth<V: View>(_ view: V, name: String) throws -> CGFloat {
        let width: CGFloat = 660, height: CGFloat = 160
        let root = view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor))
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
            Issue.record("建不出位图 \(name)")
            return 0
        }
        hosting.cacheDisplay(in: bounds, to: rep)
        guard let image = rep.cgImage else {
            Issue.record("取不出位图 \(name)")
            return 0
        }
        if let raw = ProcessInfo.processInfo.environment["REMOTESYNC_RENDER_DIR"], !raw.isEmpty {
            let out = URL(filePath: raw, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: out.appending(path: "transfer-\(name).png"))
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
            Issue.record("位图里没扫到内容 \(name)")
            return 0
        }
        return CGFloat(maxX - minX + 1) / scale
    }
}
