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
