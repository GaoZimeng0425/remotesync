import AppKit
import Foundation

/// 粘贴进来的东西：磁盘上已有的文件，或者一块要落盘的位图
public enum PastedContent: Sendable, Equatable {
    case file(URL)
    case image(Data, format: ImageFormat)

    public enum ImageFormat: Sendable, Equatable {
        case png
        case tiff

        var contentType: NSPasteboard.PasteboardType {
            switch self {
            case .png: .png
            case .tiff: .tiff
            }
        }
    }
}

/// 剪贴板里的文件和图片怎么变成待发送引用的文件
public enum PastedFiles {
    public static let imageBaseName = "粘贴的图片"

    public enum Failure: Error, Equatable {
        case unreadableImage
    }

    /// 每一项先看是不是文件，是就原样引用，名字和位置都留着；不是再看有没有图片。两样都没有的项不出现
    @MainActor
    public static func contents(of items: [NSPasteboardItem]) -> [PastedContent] {
        items.compactMap { item in
            if let url = fileURL(in: item) { return .file(url) }
            // 同一张图两种都有时取 PNG，原样落盘，不重新编码
            for format in [PastedContent.ImageFormat.png, .tiff] {
                if let data = item.data(forType: format.contentType) { return .image(data, format: format) }
            }
            return nil
        }
    }

    /// 位图写进 directory，成为待发送引用的文件；原文件原样返回
    public static func file(for content: PastedContent, in directory: URL) throws -> URL {
        switch content {
        case .file(let url):
            return url
        case .image(let data, let format):
            let png = try format == .tiff ? Self.png(fromTIFF: data) : data
            let url = directory.appending(path: unusedImageName(in: directory))
            try png.write(to: url, options: .atomic)
            return url
        }
    }

    @MainActor
    private static func fileURL(in item: NSPasteboardItem) -> URL? {
        let type = NSPasteboard.PasteboardType.fileURL
        let raw = item.data(forType: type).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
            ?? item.string(forType: type).flatMap(URL.init(string:))
        guard let raw, let url = (raw as NSURL).filePathURL, url.isFileURL else { return nil }
        return url
    }

    private static func png(fromTIFF tiff: Data) throws -> Data {
        guard let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else {
            throw Failure.unreadableImage
        }
        return png
    }

    private static func unusedImageName(in directory: URL) -> String {
        var index = 1
        while true {
            let name = index == 1 ? "\(imageBaseName).png" : "\(imageBaseName) \(index).png"
            if !FileManager.default.fileExists(atPath: directory.appending(path: name).path) { return name }
            index += 1
        }
    }
}

/// 会话输入框里的 ⌘V 要不要离开输入框、进待发送。菜单里的「粘贴」不经过这里
public enum PasteShortcut {
    /// ⌘V，不带别的修饰键。⌘⇧V 是「粘贴并匹配样式」，不归这里
    @MainActor
    public static func isPlainPaste(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        return event.type == .keyDown
            && event.charactersIgnoringModifiers?.lowercased() == "v"
            && flags.contains(.command)
            && flags.intersection([.option, .control, .shift]).isEmpty
    }

    /// 剪贴板里有文字就让输入框照旧粘贴。图文并存时系统只粘文字，图片收不到
    public static func attaches(hasText: Bool, attachable: [PastedContent]) -> Bool {
        !hasText && !attachable.isEmpty
    }
}
