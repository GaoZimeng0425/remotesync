import AppKit
import RemoteSyncCore
import SwiftUI
import TestScratch
import Testing
@testable import RemoteSync

/// 待发送附件条里的缩略图：图片显示和文件图标同高的小图，别的照旧是文件图标，这一格的高矮不变（SPEC §5.5）。渲成位图量像素
@MainActor
struct PendingThumbnailTests {
    private func solidRedPNG() throws -> Data {
        let image = NSImage(size: NSSize(width: 64, height: 64))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 64, height: 64).fill()
        image.unlockFocus()
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private func temporaryFile(name: String, bytes: Data) throws -> URL {
        let url = TestScratch.make("RemoteSyncThumb")
            .appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        return url
    }

    private func chip(_ url: URL) -> AttachmentChip {
        AttachmentChip(attachment: AppModel.Attachment(url: url, name: url.lastPathComponent, size: 64), onRemove: {})
    }

    /// 渲出来的一张图。坐标按点算，原点在左上
    private struct Picture {
        let scale: CGFloat
        let columns: Int
        let pixels: [UInt8]

        func isRed(_ x: Int, _ y: Int) -> Bool {
            let i = (y * columns + x) * 4
            return pixels[i] > 200 && pixels[i + 1] < 80 && pixels[i + 2] < 80
        }
    }

    private func render<V: View>(_ view: V) throws -> Picture {
        let width: CGFloat = 280, height: CGFloat = 60
        let hosting = NSHostingView(rootView: view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor)))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let deadline = Date.now.addingTimeInterval(0.3)
        while Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()
        }
        let bounds = hosting.bounds
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: bounds))
        hosting.cacheDisplay(in: bounds, to: rep)
        let image = try #require(rep.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        drawn?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Picture(scale: CGFloat(image.width) / width, columns: image.width, pixels: pixels)
    }

    /// 红色像素的外接矩形，单位是点
    private func redBox(_ picture: Picture) -> (x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat)? {
        var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
        for y in 0 ..< picture.pixels.count / 4 / picture.columns {
            for x in 0 ..< picture.columns where picture.isRed(x, y) {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard minX <= maxX else { return nil }
        return (CGFloat(minX) / picture.scale, CGFloat(minY) / picture.scale, CGFloat(maxX - minX + 1) / picture.scale, CGFloat(maxY - minY + 1) / picture.scale)
    }

    /// 这一格的高：胶囊的底色和窗口底色不一样，数有哪些行不一样
    private func chipHeight(_ picture: Picture) -> CGFloat {
        let background = (picture.pixels[1], picture.pixels[2], picture.pixels[3])
        let middle = picture.columns / 2
        var rows = 0
        for y in 0 ..< picture.pixels.count / 4 / picture.columns {
            let i = (y * picture.columns + middle) * 4 + 1
            if abs(Int(picture.pixels[i]) - Int(background.0)) + abs(Int(picture.pixels[i + 1]) - Int(background.1)) + abs(Int(picture.pixels[i + 2]) - Int(background.2)) > 12 {
                rows += 1
            }
        }
        return CGFloat(rows) / picture.scale
    }

    @Test func anImageAttachmentShowsAThumbnailTheSizeOfTheIcon() throws {
        let png = try solidRedPNG()
        let image = try temporaryFile(name: "截图.png", bytes: png)
        ThumbnailCache.store(png, for: image)

        let picture = try render(chip(image))
        let box = try #require(redBox(picture), "位图里没有红色")

        #expect(abs(box.width - AttachmentThumb.side) < 0.6, "缩略图宽 \(box.width)")
        #expect(abs(box.height - AttachmentThumb.side) < 0.6, "缩略图高 \(box.height)")
    }

    @Test func theChipStaysAsHighAsOneWithAFileIcon() throws {
        let png = try solidRedPNG()
        let image = try temporaryFile(name: "截图.png", bytes: png)
        let document = try temporaryFile(name: "季度报表.pdf", bytes: Data(repeating: 1, count: 16))
        ThumbnailCache.store(png, for: image)
        // PDF 的第一页 ImageIO 也解得出缩略图，这里连缓存都替它备好了，它也不该显示
        ThumbnailCache.store(png, for: document)

        let withImage = try render(chip(image))
        let withDocument = try render(chip(document))

        #expect(abs(chipHeight(withImage) - chipHeight(withDocument)) < 0.6, "带图 \(chipHeight(withImage))，带文件 \(chipHeight(withDocument))")
        #expect(redBox(withDocument) == nil)
    }

    @Test func anImageThatCannotBeDecodedKeepsTheFileIcon() throws {
        let broken = try temporaryFile(name: "坏了.png", bytes: Data("不是图片".utf8))

        let picture = try render(chip(broken))

        #expect(redBox(picture) == nil)
    }
}
