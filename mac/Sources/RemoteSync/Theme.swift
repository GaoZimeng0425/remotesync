import RemoteSyncCore
import SwiftUI

/// 设计规范（design/SPEC.md §5）里与界面有关的取值都集中在这里
enum Theme {
    static let bubbleRadius: CGFloat = 16
    static let bubbleTailRadius: CGFloat = 5
    static let bubbleSpacing: CGFloat = 4
    static let chatInsets: CGFloat = 12
    /// 气泡旁边留给悬停按钮的宽度
    static let bubbleSideSpace: CGFloat = 48
    /// 气泡与它旁边悬停按钮之间的距离
    static let bubbleActionGap: CGFloat = 6
    static let daySeparatorSpacing: CGFloat = 16
    /// 输入栏玻璃离窗口左右边与底边的距离
    static let composerInset: CGFloat = 12
    /// 玻璃里面内容与边缘的距离
    static let composerPadding: CGFloat = 7
    /// 回形针与发送键的图标区
    static let composerButtonSize: CGFloat = 28
    /// 无边框的多行输入框单行正好这么高，上下不留白。补到和按键一样高，文字才和两边按键的中心对齐
    static let composerLineHeight: CGFloat = 16
    static let composerRadius: CGFloat = 22
    /// 侧栏底部状态胶囊离侧栏边的距离
    static let sidebarStatusInset: CGFloat = 8
    static let sidebarRowHeight: CGFloat = 28
    static let fileIconSize: CGFloat = 44
    static let thumbnailRadius: CGFloat = 8

    static let bubblePadding = EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10)

    static var sentFill: Color { .accentColor }
    static var receivedFill: Color { .primary.opacity(0.08) }

    /// 强调色太亮（黄、绿等）时用深色字，否则用白字
    static var onSent: Color {
        guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return .white }
        let luminance = 0.2126 * accent.redComponent + 0.7152 * accent.greenComponent + 0.0722 * accent.blueComponent
        return luminance > 0.6 ? .black.opacity(0.85) : .white
    }

    /// 发出的气泡靠右，靠右的两角收小；收到的相反
    static func bubbleShape(sent: Bool) -> UnevenRoundedRectangle {
        let r = bubbleRadius
        let t = bubbleTailRadius
        if sent {
            return UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r, bottomTrailingRadius: t, topTrailingRadius: t)
        }
        return UnevenRoundedRectangle(topLeadingRadius: t, bottomLeadingRadius: t, bottomTrailingRadius: r, topTrailingRadius: r)
    }

    static func peerSymbol(_ platform: String?) -> String {
        switch platform?.lowercased() {
        case "android": "smartphone" // tailnet 里运行 RemoteSync 的 Android 设备以手机、平板为主
        case "ios": "iphone"
        case "macos": "laptopcomputer"
        case "linux": "terminal"
        case "windows": "pc"
        default: "arrow.triangle.2.circlepath"
        }
    }

    static func fileSymbol(_ message: Message) -> String {
        fileSymbol(message.fileName, mimeType: message.mimeType)
    }

    /// 待发送的附件只有路径没有 MIME 类型，图片靠扩展名认
    static func fileSymbol(_ fileName: String?, mimeType: String?) -> String {
        let mime = mimeType ?? ""
        let ext = (fileName as NSString?)?.pathExtension.lowercased() ?? ""
        if mime.hasPrefix("image/") || ["jpg", "jpeg", "png", "gif", "webp", "heic", "bmp"].contains(ext) { return "photo" }
        switch mime {
        case "application/pdf":
            return "doc.richtext"
        case "application/zip", "application/x-zip-compressed", "application/gzip",
             "application/x-7z-compressed", "application/x-rar-compressed":
            return "doc.zipper"
        default:
            if mime.hasPrefix("video/") { return "film" }
            if mime.hasPrefix("audio/") { return "music.note" }
            if mime.hasPrefix("text/") { return "doc.text" }
            return "doc"
        }
    }
}

extension View {
    /// macOS 26 起用系统液态玻璃，内容能从它下面滚过；旧系统没有玻璃，退回普通系统材质
    @ViewBuilder func liquidGlass(in shape: some Shape) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }

    /// 发送键是圆形的玻璃，能发时染强调色。系统的玻璃按钮样式只跟着外框做圆角方块，做不成圆的
    @ViewBuilder func sendKeyGlass(active: Bool) -> some View {
        if #available(macOS 26.0, *) {
            if active {
                glassEffect(.regular.interactive(), in: Circle())
            } else {
                glassEffect(.regular, in: Circle())
            }
        } else if active {
            background(.tint, in: Circle())
        } else {
            background(.primary.opacity(0.08), in: Circle())
        }
    }
}

enum TimeText {
    private static let time = Date.FormatStyle(date: .omitted, time: .shortened)
    private static let day = Date.FormatStyle(date: .abbreviated, time: .omitted)

    static func stamp(_ date: Date) -> String {
        date.formatted(time)
    }

    static func daySeparator(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "今天" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天"
        }
        return date.formatted(day)
    }
}
