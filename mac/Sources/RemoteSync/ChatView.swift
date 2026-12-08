import RemoteSyncCore
import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var model
    let peer: Peer
    @State private var draft = ""
    @State private var isDropTargeted = false

    var body: some View {
        let messages = model.messages.messages(for: peer.id)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: Theme.bubbleSpacing) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        if index == 0 || !Calendar.current.isDate(message.createdDate, inSameDayAs: messages[index - 1].createdDate) {
                            DaySeparator(date: message.createdDate)
                        }
                        MessageRow(message: message, progress: model.sender.progress.fraction(for: message.id))
                    }
                }
                .padding(Theme.chatInsets)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: messages.count, initial: true) {
                if let last = messages.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
            .dropDestination(for: URL.self) { items, _ in
                model.attach(urls: items, to: peer.id)
                return true
            } isTargeted: { targeted in
                isDropTargeted = targeted
            }
            .overlay {
                if isDropTargeted {
                    DropHint(peerName: peer.name)
                }
            }
            // 输入栏浮在会话上面，气泡从它下面滚过
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ComposerView(draft: $draft, peerID: peer.id)
            }
        }
        // 切换设备时草稿、滚动位置从头开始
        .id(peer.id)
        .navigationTitle(peer.name)
    }
}

private struct DropHint: View {
    let peerName: String

    var body: some View {
        RoundedRectangle(cornerRadius: 16)
            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8]))
            .foregroundStyle(.tint)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                Text("松开后发送给「\(peerName)」")
                    .font(.title3)
                    .padding()
            }
            .padding(16)
            .allowsHitTesting(false)
    }
}

struct DaySeparator: View {
    let date: Date

    var body: some View {
        Text(TimeText.daySeparator(date))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, Theme.daySeparatorSpacing)
    }
}

struct MessageRow: View {
    @Environment(AppModel.self) private var model
    let message: Message
    let progress: Double?
    @State private var isHovering = false

    private var isSent: Bool { message.direction == .sent }
    // 文字什么时候都能复制；文件的按钮要等发完、文件还在
    private var showsActions: Bool {
        isHovering && (message.kind == .text || (message.state == .delivered && fileExists))
    }
    private var fileExists: Bool {
        message.fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    var body: some View {
        VStack(alignment: isSent ? .trailing : .leading, spacing: 2) {
            HStack(alignment: .center, spacing: Theme.bubbleActionGap) {
                if isSent {
                    Spacer(minLength: Theme.bubbleSideSpace)
                    if showsActions, message.kind == .file { FileActions(url: message.fileURL) }
                }
                bubble
                    // 长文字的气泡已经占满一行，复制按钮进布局流会让它重新折行、行高跳动，所以画在旁边的留白里，离气泡和文件按钮一样远
                    .overlay(alignment: isSent ? .leading : .trailing) {
                        if showsActions, message.kind == .text {
                            let sent = isSent
                            copyButton
                                .alignmentGuide(sent ? .leading : .trailing) { dimensions in
                                    sent ? dimensions[.trailing] + Theme.bubbleActionGap : dimensions[.leading] - Theme.bubbleActionGap
                                }
                        }
                    }
                if !isSent {
                    if showsActions, message.kind == .file { FileActions(url: message.fileURL) }
                    Spacer(minLength: Theme.bubbleSideSpace)
                }
            }
            .frame(maxWidth: .infinity)
            if case .failed(let reason) = message.state, isSent {
                HStack(spacing: 6) {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Button("重试") {
                        model.sender.retry(id: message.id)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 4)
            }
            HStack(spacing: 4) {
                statusSymbol
                Text(TimeText.stamp(message.createdDate))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, Theme.chatInsets)
        // 让整行都算悬停区域，免得按钮和气泡之间那条缝把悬停打断
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }

    private var copyButton: some View {
        Button {
            Pasteboard.copy(message.text ?? "")
        } label: {
            Image(systemName: "doc.on.doc")
        }
        .help("复制")
        .buttonStyle(.borderless)
        .controlSize(.small)
    }

    @ViewBuilder private var bubble: some View {
        switch message.kind {
        case .text:
            Text(messageText)
                .textSelection(.enabled)
                .bubbleStyle(sent: isSent)
        case .file:
            FileBubble(message: message, progress: progress)
        }
    }

    /// 文字里的网址标成可点的。系统把链接画成强调色，发出的气泡底也是强调色，
    /// 所以发出的那条里链接改用正文的字色，靠下划线和正文区分
    private var messageText: AttributedString {
        let source = message.text ?? ""
        var result = AttributedString()
        var rest = source[...]
        for match in Links.find(in: source) {
            result.append(AttributedString(rest[..<match.range.lowerBound]))
            var link = AttributedString(rest[match.range])
            link.link = match.url
            if isSent {
                link.foregroundColor = Theme.onSent
                link.underlineStyle = .single
            }
            result.append(link)
            rest = rest[match.range.upperBound...]
        }
        result.append(AttributedString(rest))
        return result
    }

    @ViewBuilder private var statusSymbol: some View {
        if isSent {
            switch message.state {
            case .queued:
                Image(systemName: "clock")
            case .sending:
                // 文件气泡里已经有进度条和百分比，这里不重复
                if message.kind == .text {
                    Text(Formatters.fraction(progress ?? 0))
                }
            case .delivered:
                Image(systemName: "checkmark")
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        }
    }
}

extension View {
    func bubbleStyle(sent: Bool) -> some View {
        padding(Theme.bubblePadding)
            .foregroundStyle(sent ? Theme.onSent : Color.primary)
            .background(sent ? Theme.sentFill : Theme.receivedFill, in: Theme.bubbleShape(sent: sent))
    }
}

struct FileBubble: View {
    let message: Message
    let progress: Double?

    private var isSent: Bool { message.direction == .sent }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            FileIcon(message: message)
            VStack(alignment: .leading, spacing: 3) {
                Text(message.fileName ?? "文件")
                    .lineLimit(2)
                Text(message.fileSizeText)
                    .font(.caption)
                    .opacity(0.85)
                if isSent {
                    stateLine
                }
            }
        }
        .bubbleStyle(sent: isSent)
        // fixedSize 让气泡贴合内容，名称太长时才撑到 380 封顶
        .frame(maxWidth: 380, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private var stateLine: some View {
        switch message.state {
        case .queued:
            Text("等待发送").font(.caption)
        case .sending:
            HStack(spacing: 8) {
                ProgressView(value: min(max(progress ?? 0, 0), 1))
                    .tint(isSent ? Theme.onSent : Color.accentColor)
                Text(Formatters.fraction(progress ?? 0)).monospacedDigit()
            }
            .font(.caption)
            .frame(width: 180)
        case .delivered, .failed:
            EmptyView()
        }
    }
}

/// 会话气泡和到达提示条共用：图片且文件还在就显示缩略图，否则按类型给符号
struct FileIcon: View {
    let message: Message

    var body: some View {
        if message.isImage, let url = message.fileURL, FileManager.default.fileExists(atPath: url.path) {
            Thumbnail(url: url)
                .frame(width: Theme.fileIconSize, height: Theme.fileIconSize)
                .clipShape(RoundedRectangle(cornerRadius: Theme.thumbnailRadius))
        } else {
            Image(systemName: Theme.fileSymbol(message))
                .font(.title2)
                .frame(width: Theme.fileIconSize, height: Theme.fileIconSize)
        }
    }
}

struct FileActions: View {
    let url: URL?

    var body: some View {
        HStack(spacing: 2) {
            Button {
                if let url { NSWorkspace.shared.open(url) }
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .help("打开")
            Button {
                if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } label: {
                Image(systemName: "folder")
            }
            .help("在访达中显示")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
    }
}

struct ComposerView: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: String
    let peerID: UUID

    private var attachments: [AppModel.Attachment] {
        model.attachments(for: peerID)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { attachment in
                            AttachmentChip(attachment: attachment) {
                                model.removeAttachment(attachment.id, from: peerID)
                            }
                        }
                    }
                }
            }
            if let error = model.composerError(for: peerID) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    model.attach(urls: Self.pickFiles(), to: peerID)
                } label: {
                    Image(systemName: "paperclip")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("添加文件")
                .frame(width: Theme.composerButtonSize, height: Theme.composerButtonSize)
                TextField("输入消息，⌘↵ 发送", text: $draft, axis: .vertical)
                    .lineLimit(1 ... 6)
                    .textFieldStyle(.plain)
                    .padding(.vertical, (Theme.composerButtonSize - Theme.composerLineHeight) / 2)
                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up")
                        .foregroundStyle(canSend ? Theme.onSent : Color.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
                .help("发送（⌘↵）")
                .frame(width: Theme.composerButtonSize, height: Theme.composerButtonSize)
                .sendKeyGlass(active: canSend)
            }
        }
        .padding(Theme.composerPadding)
        .liquidGlass(in: RoundedRectangle(cornerRadius: Theme.composerRadius))
        .padding(.horizontal, Theme.composerInset)
        .padding(.bottom, Theme.composerInset)
    }

    private func send() {
        guard canSend else { return }
        if model.sendDraft(draft, to: peerID) {
            draft = ""
        }
    }

    private static func pickFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "选择要发送的文件"
        return panel.runModal() == .OK ? panel.urls : []
    }
}

struct AttachmentChip: View {
    let attachment: AppModel.Attachment
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: Theme.fileSymbol(attachment.url.lastPathComponent, mimeType: nil))
            Text(attachment.name)
                .lineLimit(1)
                .frame(maxWidth: 180, alignment: .leading)
            Text(Formatters.fileSize(attachment.size))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("移除")
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.quaternary, in: Capsule())
    }
}
