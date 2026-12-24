import RemoteSyncCore
import SwiftUI

/// 设计规范（design/SPEC.md §5）里与界面有关的取值都集中在这里
enum Theme {
    static let bubbleRadius: CGFloat = 16
    static let bubbleSpacing: CGFloat = 16
    /// 气泡和它下面那一行的距离
    static let bubbleMetaSpacing: CGFloat = 8
    /// 那一行里工具之间、工具和时间之间的最小距离
    static let bubbleToolSpacing: CGFloat = 12
    /// 那一行里图标按钮的边长，符号本身比它小
    static let toolIconSize: CGFloat = 16
    static let toolSymbolSize: CGFloat = 12
    /// 图标按钮里符号到按钮边的距离
    static let toolBearing: CGFloat = (toolIconSize - toolSymbolSize) / 2
    /// 气泡最宽多少，窗口再宽也不把一行字拉得太长
    static let bubbleMaxWidth: CGFloat = 560
    static let chatInsets: CGFloat = 12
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

    static let bubblePadding = EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)

    static var sentFill: Color { .accentColor }
    static var receivedFill: Color { .primary.opacity(0.08) }

    /// 强调色太亮（黄、绿等）时用深色字，否则用白字
    static var onSent: Color {
        guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return .white }
        let luminance = 0.2126 * accent.redComponent + 0.7152 * accent.greenComponent + 0.0722 * accent.blueComponent
        return luminance > 0.6 ? .black.opacity(0.85) : .white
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

    /// 侧栏设备行行尾的渠道图标（SPEC §5.5）。不用两家的商标图，取形似的系统符号
    static func channelSymbol(_ channel: PeerChannel) -> String {
        switch channel {
        case .tailscale: "point.3.connected.trianglepath.dotted"
        case .privateNetwork: "network.badge.shield.half.filled"
        }
    }
    static let channelSymbolSize: CGFloat = 11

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

    /// 发送键的底：能发时是一圈强调色；不能发时 macOS 26 起是圆形玻璃，旧系统是淡色圆底。
    /// 能发时不罩玻璃：染色的玻璃离屏渲染时会把整张图涂黑，普通玻璃又会把强调色冲淡。
    /// 系统的玻璃按钮样式只跟着外框做圆角方块，也做不成圆的
    @ViewBuilder func sendKeyBackground(active: Bool) -> some View {
        if active {
            background(.tint, in: Circle())
        } else if #available(macOS 26.0, *) {
            glassEffect(.regular, in: Circle())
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
