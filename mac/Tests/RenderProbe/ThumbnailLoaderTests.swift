import ImageIO
import TestScratch
import Testing
import UniformTypeIdentifiers
@testable import RemoteSync

/// 出缩略图的那一个函数：按照片自带的方向转正（SPEC §5.5）。气泡里的缩略图和待发送附件条里的小缩略图都用它。
/// 造的照片是 160×80：蓝底，左上角一块红，右下角一块绿，看四个角就知道转没转、转得对不对
struct ThumbnailLoaderTests {
    /// 方向标记是 EXIF 的 Orientation。5 到 8 是转 90 度或者 270 度，宽高互换
    struct Upright: Sendable {
        let tag: UInt32
        let width: Int
        let height: Int
        /// 左上、右上、左下、右下
        let corners: [Character]
    }

    static let upright: [Upright] = [
        Upright(tag: 1, width: 64, height: 32, corners: ["红", "蓝", "蓝", "绿"]),
        Upright(tag: 2, width: 64, height: 32, corners: ["蓝", "红", "绿", "蓝"]),
        Upright(tag: 3, width: 64, height: 32, corners: ["绿", "蓝", "蓝", "红"]),
        Upright(tag: 4, width: 64, height: 32, corners: ["蓝", "绿", "红", "蓝"]),
        Upright(tag: 5, width: 32, height: 64, corners: ["红", "蓝", "蓝", "绿"]),
        Upright(tag: 6, width: 32, height: 64, corners: ["蓝", "红", "绿", "蓝"]),
        Upright(tag: 7, width: 32, height: 64, corners: ["绿", "蓝", "蓝", "红"]),
        Upright(tag: 8, width: 32, height: 64, corners: ["蓝", "绿", "红", "蓝"]),
    ]

    /// 解回来的一张图。原点在左上，每个像素 4 个字节
    private struct Decoded {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        /// 离四个角往里 3 个像素的地方各是什么颜色，顺序是左上、右上、左下、右下
        func corners() -> [Character] {
            [hue(3, 3), hue(width - 4, 3), hue(3, height - 4), hue(width - 4, height - 4)]
        }

        private func hue(_ x: Int, _ y: Int) -> Character {
            let i = (y * width + x) * 4
            let red = Int(pixels[i]), green = Int(pixels[i + 1]), blue = Int(pixels[i + 2])
            if red > 200 && green < 80 && blue < 80 { return "红" }
            if green > 200 && red < 80 && blue < 80 { return "绿" }
            if blue > 200 && red < 80 && green < 80 { return "蓝" }
            return "?"
        }
    }

    @Test(arguments: ThumbnailLoaderTests.upright)
    func aPhotoTurnsUprightByTheOrientationItCarries(want: Upright) async throws {
        let data = try #require(await ThumbnailLoader.jpeg(photo(tag: want.tag), maxPixel: 64))
        let decoded = try decode(data)

        #expect(decoded.width == want.width, "方向 \(want.tag) 的宽是 \(decoded.width)")
        #expect(decoded.height == want.height, "方向 \(want.tag) 的高是 \(decoded.height)")
        #expect(decoded.corners() == want.corners, "方向 \(want.tag) 的四个角是 \(String(decoded.corners()))")
    }

    @Test func aPhotoWithoutAnOrientationStaysAsItIs() async throws {
        let data = try #require(await ThumbnailLoader.jpeg(photo(tag: 0), maxPixel: 64))
        let decoded = try decode(data)

        #expect(decoded.width == 64)
        #expect(decoded.height == 32)
        #expect(decoded.corners() == ["红", "蓝", "蓝", "绿"])
    }

    /// 解不出来的两种：文件已经不在了，内容根本不是图
    enum Broken: CaseIterable {
        case missing
        case notAnImage
    }

    @Test(arguments: Broken.allCases)
    func anImageThatCannotBeDecodedGivesNothing(broken: Broken) async throws {
        let url = TestScratch.make("RemoteSyncThumb").appending(path: "坏了.png")
        if broken == .notAnImage {
            try Data("不是图片".utf8).write(to: url)
        }

        let data = await ThumbnailLoader.jpeg(url, maxPixel: 64)

        #expect(data == nil)
    }

    /// 写一张 JPEG，带上「要转多少才正」的方向标记，像素本身不转。[tag] 是 0 时不带
    private func photo(tag: UInt32) throws -> URL {
        let width = 160, height = 80
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: height - 24, width: 40, height: 24))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: width - 40, y: 0, width: 40, height: 24))
        let image = try #require(context.makeImage())

        let url = TestScratch.make("RemoteSyncThumb").appending(path: "照片\(tag).jpg")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
        if tag > 0 {
            properties[kCGImagePropertyOrientation] = tag
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    /// 缩略图交给界面以前又是一张 JPEG，解回来才能量
    private func decode(_ data: Data) throws -> Decoded {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = try #require(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        drawn.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Decoded(width: width, height: height, pixels: pixels)
    }
}
