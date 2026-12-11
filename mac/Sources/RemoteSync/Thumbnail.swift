import AppKit
import RemoteSyncCore
import SwiftUI
import UniformTypeIdentifiers

struct Thumbnail: View {
    let url: URL
    @State private var data: Data?

    var body: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            if let cached = ThumbnailCache.data(for: url) {
                data = cached
                return
            }
            if let loaded = await ThumbnailLoader.jpeg(url, maxPixel: 240) {
                ThumbnailCache.store(loaded, for: url)
                data = loaded
            }
            }
        }
    }
}

/// 待发送附件条里替掉文件图标的小缩略图。只认扩展名是图片的；不是图片或者解不出来，照旧是文件图标（SPEC §5.5）
struct AttachmentThumb: View {
    /// 和它替掉的文件图标同高，附件这一格的高矮才不变
    static let side: CGFloat = 15

    let attachment: AppModel.Attachment
    @State private var data: Data?

    init(attachment: AppModel.Attachment) {
        self.attachment = attachment
        // 渲过一次的同步就有，刚出现时不再先闪一下图标
        _data = State(initialValue: Self.isImage(attachment.url) ? ThumbnailCache.data(for: attachment.url) : nil)
    }

    /// ImageIO 也给 PDF 之类出第一页的缩略图，所以先看类型，不能靠解不解得出来判断
    private static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    var body: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: Self.side, height: Self.side)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: Theme.fileSymbol(attachment.url.lastPathComponent, mimeType: nil))
            }
        }
        .task(id: attachment.url) {
            guard data == nil, Self.isImage(attachment.url) else { return }
            if let loaded = await ThumbnailLoader.jpeg(attachment.url, maxPixel: 64) {
                ThumbnailCache.store(loaded, for: attachment.url)
                data = loaded
            }
        }
    }
}

@MainActor
enum ThumbnailCache {
    private static var storage: [URL: Data] = [:]

    static func data(for url: URL) -> Data? {
        storage[url]
    }

    static func store(_ data: Data, for url: URL) {
        if storage.count > 300 {
            storage.removeAll(keepingCapacity: true)
        }
        storage[url] = data
    }
}

enum ThumbnailLoader {
    // CGImage 与 NSImage 不是 Sendable，后台线程只能交回数据
    static func jpeg(_ url: URL, maxPixel: Int) async -> Data? {
        await Task.detached(priority: .utility) {
            let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
            let thumbnailOptions = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
        }.value
    }
}
