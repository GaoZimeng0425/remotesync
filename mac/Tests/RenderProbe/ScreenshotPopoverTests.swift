import AppKit
import RemoteSyncCore
import Synchronization
import SwiftUI
import Testing
@testable import RemoteSync

/// 取截图浮窗的版式：渲成位图量像素。浮窗宽 360，缩略图四列，每张下面一行时间，那句话完整。
/// 设了 REMOTESYNC_RENDER_DIR 就把量过的图存下来
@MainActor
struct ScreenshotPopoverTests {
    private struct RenderFailure: Error {}

    private let peer = Peer(name: "小米平板", host: "100.64.1.8", port: 57_290, token: Tokens.generate(), platform: "android")

    @Test func loadedListIsFourColumnsWithTimeRowsBelowEachCell() async throws {
        let items = [
            Screenshot(id: "9", fileName: "b.png", mimeType: "image/png", fileSize: 2, createdAt: 1_733_300_002_000, width: 3408, height: 2272),
            Screenshot(id: "8", fileName: "a.jpg", mimeType: "image/jpeg", fileSize: 1, createdAt: 1_733_300_001_000, width: 1200, height: 800),
        ]
        let picker = ScreenshotPicker(
            list: { _ in items },
            thumbnail: { _, id in id == "9" ? Self.solid(.systemRed) : Self.solid(.systemBlue) },
            fetch: { _, _ in UUID() },
            link: { TailscaleLink(read: { nil }) }
        )
        await picker.open(for: peer)
        for item in items {
            await picker.loadThumbnail(item, for: peer)
        }
        let bitmap = try await render(ScreenshotPopover(peer: peer, picker: picker), name: "loaded") {
            picker.phase == .loaded(items) && picker.thumbnails.count == items.count
        }

        let popover = try #require(bitmap.extent(matching: bitmap.isNotBlack), "位图里没有内容")
        #expect(abs(popover.widthPt - 360) < 2, "视图宽 \(popover.widthPt)")

        let cellBand = try #require(bitmap.extent(matching: bitmap.isRedOrBlue), "位图里没有缩略图")
        let cellHeight = cellBand.heightPt
        #expect(abs(cellHeight - 72) < 3, "格子高 \(cellHeight)")

        let middle = cellBand.yRange.lowerBound + cellBand.yRange.count / 2
        let red = try #require(bitmap.rowRun(y: middle, matching: bitmap.isRed), "第一张缩略图不见了")
        let blue = try #require(bitmap.rowRun(y: middle, matching: bitmap.isBlue), "第二张缩略图不见了")
        let cellWidth = red.widthPt
        let gap = CGFloat(blue.xRange.lowerBound - red.xRange.upperBound - 1) / bitmap.scale
        #expect(abs(CGFloat(red.xRange.lowerBound) / bitmap.scale - 12) < 3, "第一列从 \(CGFloat(red.xRange.lowerBound) / bitmap.scale) 开始")
        #expect(abs(cellWidth - 78) < 3, "格子宽 \(cellWidth)")
        #expect(abs(gap - 8) < 3, "列间隔 \(gap)")
        #expect(abs(blue.widthPt - 78) < 3)
        // 第三、四列空着才是四列布局
        let third = blue.xRange.upperBound + Int(40 * bitmap.scale)
        let fourth = third + Int(86 * bitmap.scale)
        #expect(bitmap.isWhite(third, middle), "第三列应当是空的")
        #expect(bitmap.isWhite(fourth, middle), "第四列应当是空的")

        // 两张缩略图下面各有一行时间，没有被截掉
        let lowest = bitmap.lowestRow(matching: bitmap.isText)
        #expect(lowest < bitmap.pixelHeight - 2, "文字到了位图底边，被截了")
        let below = (cellBand.yRange.upperBound + 2) ..< bitmap.pixelHeight
        let redTime = try #require(
            bitmap.extent(matching: bitmap.isText, xRange: red.xRange, yRange: below),
            "第一格下面没有时间"
        )
        let blueTime = try #require(
            bitmap.extent(matching: bitmap.isText, xRange: blue.xRange, yRange: below),
            "第二格下面没有时间"
        )
        #expect(redTime.widthPt <= cellWidth + 1, "时间行宽 \(redTime.widthPt) 比格子宽")
        #expect(blueTime.widthPt <= cellWidth + 1)
    }

    @Test func blockedSentenceFitsThePopoverComplete() async throws {
        let picker = ScreenshotPicker(
            list: { _ in throw SendFailure.rejected(status: 403, code: "screenshots_off", message: nil) },
            thumbnail: { _, _ in Data() },
            fetch: { _, _ in UUID() },
            link: { TailscaleLink(read: { nil }) }
        )
        await picker.open(for: peer)
        let bitmap = try await render(ScreenshotPopover(peer: peer, picker: picker), name: "failed") {
            if case .failed = picker.phase { true } else { false }
        }

        // 那句话是浮窗里唯一的红字：折成多行、右边不出去、底下不截断才算完整
        let sentence = try #require(bitmap.extent(matching: bitmap.isRed), "位图里没有那句话")
        #expect(sentence.heightPt > 20, "整句话只有 \(sentence.heightPt) 点高，没有折行，像是被一行省略号截断")
        #expect(sentence.xRange.upperBound <= Int((360 - 12 + 2) * bitmap.scale), "那句话超出了内边距")
        #expect(sentence.yRange.upperBound < bitmap.pixelHeight - 2, "那句话到了位图底边，被截了")
    }

    final class Hold: @unchecked Sendable {
        private let cell = Mutex(false)
        func release() { cell.withLock { $0 = true } }
        var released: Bool { cell.withLock { $0 } }
    }

    /// 正在取回的那一格盖上转圈，所有格子都禁用、跟着变淡。和没在取回时渲的同一张对比
    @Test func fetchingPutsASpinnerOnThatCellAndDimsTheCells() async throws {
        let items = [
            Screenshot(id: "9", fileName: "b.png", mimeType: "image/png", fileSize: 2, createdAt: 1_733_300_002_000, width: 3408, height: 2272),
            Screenshot(id: "8", fileName: "a.jpg", mimeType: "image/jpeg", fileSize: 1, createdAt: 1_733_300_001_000, width: 1200, height: 800),
        ]
        let hold = Hold()
        let picker = ScreenshotPicker(
            list: { _ in items },
            thumbnail: { _, id in id == "9" ? Self.solid(.systemRed) : Self.solid(.systemBlue) },
            fetch: { _, _ in
                while !hold.released { try await Task.sleep(for: .milliseconds(20)) }
                return UUID()
            },
            link: { TailscaleLink(read: { nil }) }
        )
        await picker.open(for: peer)
        for item in items {
            await picker.loadThumbnail(item, for: peer)
        }
        let idle = try await render(ScreenshotPopover(peer: peer, picker: picker), name: "idle") { picker.thumbnails.count == items.count }

        let taking = Task { await picker.fetch(items[0], for: peer) }
        let busy = try await render(ScreenshotPopover(peer: peer, picker: picker), name: "fetching") {
            picker.fetching == items[0].id && picker.thumbnails.count == items.count
        }
        hold.release()
        await taking.value

        // 取一行在转圈上方的：转圈的深色会把第一格的色块断成几段
        let cells = try #require(busy.extent(matching: busy.isTinted), "位图里没有缩略图")
        let above = cells.yRange.lowerBound + 12
        let columns = busy.runs(y: above, matching: busy.isTinted)
        try #require(columns.count == 2, "应当是两格，量到 \(columns.count) 段：\(columns)")
        let spinner = try #require(busy.extent(matching: busy.isDark, xRange: columns[0], yRange: cells.yRange), "取回的那一格没有转圈")
        #expect(spinner.widthPt > 10 && spinner.widthPt < CGFloat(columns[0].count) / busy.scale - 10, "转圈宽 \(spinner.widthPt)")

        let idleCells = try #require(idle.extent(matching: idle.isRedOrBlue))
        let idleAbove = idleCells.yRange.lowerBound + 12
        let idleColumns = idle.runs(y: idleAbove, matching: idle.isRedOrBlue)
        try #require(idleColumns.count == 2, "没在取回时应当是两格")
        let before = idle.channel(idleColumns[1].lowerBound + 20, idleAbove)
        let after = busy.channel(columns[1].lowerBound + 20, above)
        let changed = abs(before.r - after.r) + abs(before.g - after.g) + abs(before.b - after.b)
        #expect(changed > 60, "第二格没在取回时是 \(before)，取回中是 \(after)，应当变淡")
    }

    /// 布局要转一小会儿才落得下来；RunLoop 不能在 async 上下文里取，单放一个同步函数
    private nonisolated func spinLayout(_ hosting: NSHostingView<some View>, _ seconds: Double) {
        let deadline = Date.now.addingTimeInterval(seconds)
        while Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()
        }
    }

    /// 一张纯色的缩略图：几何看得清，颜色当标记
    private nonisolated static func solid(_ color: NSColor) -> Data {
        let size = NSSize(width: 40, height: 30)
        let image = NSImage(size: size)
        image.lockFocus()
        color.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else { return Data() }
        return png
    }

    private func render(_ view: some View, name: String, settle: () async -> Bool) async throws -> Bitmap {
        let width: CGFloat = 360
        let height: CGFloat = 400
        // 白底是浮窗自身的区域，黑底是它外面的空处
        let root = view.background(Color.white).background(Color.black)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.appearance = NSAppearance(named: .aqua)
        let deadline = Date.now.addingTimeInterval(10)
        while !(await settle()), Date.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard await settle() else {
            Issue.record("内容迟迟没有就绪 \(name)")
            throw RenderFailure()
        }
        spinLayout(hosting, 0.3)
        let bounds = hosting.bounds
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: bounds) else {
            Issue.record("建不出位图 \(name)")
            throw RenderFailure()
        }
        hosting.cacheDisplay(in: bounds, to: rep)
        if let raw = ProcessInfo.processInfo.environment["REMOTESYNC_RENDER_DIR"], !raw.isEmpty {
            let out = URL(filePath: raw, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: out.appending(path: "screenshots-\(name).png"))
        }
        return try Bitmap(rep: rep, pointWidth: width)
    }

    /// 位图上的量尺：坐标一律是像素，换算成点用 scale
    private struct Bitmap {
        struct Failure: Error {}

        let scale: CGFloat
        let pixels: [UInt8]
        let pixelWidth: Int
        let pixelHeight: Int

        init(rep: NSBitmapImageRep, pointWidth: CGFloat) throws {
            guard let cg = rep.cgImage else {
                Issue.record("取不出位图")
                throw Failure()
            }
            scale = CGFloat(cg.width) / pointWidth
            pixelWidth = cg.width
            pixelHeight = cg.height
            var buffer = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let context = CGContext(
                data: &buffer, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            pixels = buffer
        }

        struct Extent {
            let xRange: ClosedRange<Int>
            let yRange: Range<Int>

            var widthPt: CGFloat { CGFloat(xRange.upperBound - xRange.lowerBound + 1) / scaleRef }
            var heightPt: CGFloat { CGFloat(yRange.upperBound - yRange.lowerBound) / scaleRef }
            let scaleRef: CGFloat
        }

        func channel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let i = (y * pixelWidth + x) * 4
            return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
        }

        func isNotBlack(_ x: Int, _ y: Int) -> Bool {
            let c = channel(x, y)
            return c.r > 12 || c.g > 12 || c.b > 12
        }

        func isWhite(_ x: Int, _ y: Int) -> Bool {
            let c = channel(x, y)
            return c.r > 240 && c.g > 240 && c.b > 240
        }

        /// 比白底深一截的笔画像素：文字
        func isText(_ x: Int, _ y: Int) -> Bool {
            let c = channel(x, y)
            return c.r + c.g + c.b < 690
        }

        func isRed(_ x: Int, _ y: Int) -> Bool {
            let c = channel(x, y)
            return c.r > 150 && c.g < 120 && c.b < 120
        }

        func isBlue(_ x: Int, _ y: Int) -> Bool {
            let c = channel(x, y)
            return c.b > 150 && c.r < 80
        }

        func isRedOrBlue(_ x: Int, _ y: Int) -> Bool {
            isRed(x, y) || isBlue(x, y)
        }

        /// 禁用后变淡的色块。要求带颜色，灰字抗锯齿出来的灰边不算
        func isTinted(_ x: Int, _ y: Int) -> Bool {
            let c = channel(x, y)
            return c.r + c.g + c.b > 480 && max(c.r, c.g, c.b) - min(c.r, c.g, c.b) > 40
        }

        /// 转圈的笔画
        func isDark(_ x: Int, _ y: Int) -> Bool {
            let c = channel(x, y)
            return c.r + c.g + c.b < 420
        }

        /// 一行里满足条件的连续几段，各自的范围
        func runs(y: Int, matching matches: (Int, Int) -> Bool) -> [ClosedRange<Int>] {
            var found: [ClosedRange<Int>] = []
            var start = -1
            for x in 0 ... pixelWidth {
                let on = x < pixelWidth && matches(x, y)
                if on, start < 0 { start = x }
                if !on, start >= 0 {
                    found.append(start ... (x - 1))
                    start = -1
                }
            }
            return found
        }

        /// 满足条件的像素的整体范围
        func extent(
            matching matches: (Int, Int) -> Bool,
            xRange: ClosedRange<Int>? = nil,
            yRange: Range<Int>? = nil
        ) -> Extent? {
            let rows = yRange ?? 0 ..< pixelHeight
            var minX = pixelWidth, maxX = -1, minY = pixelHeight, maxY = -1
            for y in rows where y >= 0 && y < pixelHeight {
                for x in 0 ..< pixelWidth {
                    guard xRange?.contains(x) ?? true, matches(x, y) else { continue }
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
            guard minX <= maxX else { return nil }
            return Extent(xRange: minX ... maxX, yRange: minY ..< (maxY + 1), scaleRef: scale)
        }

        /// 一行里满足条件的左右边界
        func rowRun(y: Int, matching matches: (Int, Int) -> Bool) -> Extent? {
            var lower = -1, upper = -1
            for x in 0 ..< pixelWidth where matches(x, y) {
                if lower < 0 { lower = x }
                upper = x
            }
            guard lower >= 0 else { return nil }
            return Extent(xRange: lower ... upper, yRange: y ..< (y + 1), scaleRef: scale)
        }

        /// 从底往上找第一行有满足条件的像素的行号
        func lowestRow(matching matches: (Int, Int) -> Bool) -> Int {
            for y in (0 ..< pixelHeight).reversed() {
                for x in 0 ..< pixelWidth where matches(x, y) {
                    return y
                }
            }
            return -1
        }
    }
}
