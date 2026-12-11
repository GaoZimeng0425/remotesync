import QuickLook
import RemoteSyncCore
import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var model
    let peer: Peer
    @State private var isDropTargeted = false

    /// 快速预览关掉时 SwiftUI 往回写 nil
    private var quickLook: Binding<URL?> {
        Binding(get: { model.previewURL }, set: { model.previewURL = $0 })
    }

    var body: some View {
        let messages = model.messages.messages(for: peer.id)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: Theme.bubbleSpacing) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        if index == 0 || !Calendar.current.isDate(message.createdDate, inSameDayAs: messages[index - 1].createdDate) {
                            DaySeparator(date: message.createdDate)
                        }
                        MessageRow(message: message, progress: model.sender.progress.entry(for: message.id))
                    }
                }
                .padding(Theme.chatInsets)
            }
            .defaultScrollAnchor(.bottom)
            // 删掉消息以后条数会变少，那不是来了新消息，不跟着滚
            .onChange(of: messages.count, initial: true) { was, now in
                if now >= was, let last = messages.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
            .dropDestination(for: URL.self) { items, _ in
                model.attach(urls: items, to: peer.id)
                return true
            } isTargeted: { targeted in
                isDropTargeted = targeted
            }
            .quickLookPreview(quickLook)
            .overlay {
                if isDropTargeted {
                    DropHint(peerName: peer.displayName)
                }
            }
            // 输入栏浮在会话上面，气泡从它下面滚过
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ComposerView(peerID: peer.id)
            }
        }
        // 切换设备时滚动位置从头开始
        .id(peer.id)
        .navigationTitle(peer.displayName)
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
    let progress: TransferProgress.Entry?

    private var isSent: Bool { message.direction == .sent }
    // 文件的工具要等发完、文件还在
    private var fileIsReady: Bool {
        message.state == .delivered && message.fileURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
    }

    var body: some View {
        HStack(spacing: 0) {
            if isSent {
                Spacer(minLength: 0)
            }
            // 先按内容收窄；封顶的宽度放不下时换成封顶，长文字才会折行。
            // 外框会撑到封顶宽度，不写对齐就把气泡推到行中间
            ViewThatFits(in: .horizontal) {
                column.fixedSize(horizontal: true, vertical: false)
                column
            }
            .frame(maxWidth: Theme.bubbleMaxWidth, alignment: isSent ? .trailing : .leading)
            if !isSent {
                Spacer(minLength: 0)
            }
        }
    }

    private var column: some View {
        VStack(alignment: isSent ? .trailing : .leading, spacing: Theme.bubbleMetaSpacing) {
            bubble
            // 这一行和气泡一样宽，工具靠左、时间和状态靠右；气泡比它窄时由它撑开
            HStack(spacing: Theme.bubbleToolSpacing) {
                tools
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    statusSymbol
                    Text(TimeText.stamp(message.createdDate))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            // 图标两边自带点击余量，左边少补这些，符号才和时间一样离气泡的边 4
            .padding(.leading, Theme.toolBearing)
            .padding(.trailing, 4)
        }
    }

    @ViewBuilder private var tools: some View {
        switch message.kind {
        case .text:
            ToolButton("square.on.square", title: "复制") { Pasteboard.copy(message.text ?? "") }
        case .file where fileIsReady:
            if let url = message.fileURL {
                ToolButton("arrow.up.forward.app", title: "打开") { NSWorkspace.shared.open(url) }
                ToolButton("folder", title: "在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        default:
            EmptyView()
        }
        if case .failed(let reason) = message.state, isSent {
            Text(reason)
                .lineLimit(2)
                .padding(.leading, Theme.toolBearing)
            ToolButton("arrow.clockwise", title: "重试") { model.sender.retry(id: message.id) }
        }
    }

    /// 右键菜单挂在气泡上；操作清单是空的（还在路上的文字）不挂
    @ViewBuilder private var bubble: some View {
        if message.actions(fileExists: fileIsReady).isEmpty {
            bubbleContent
        } else {
            bubbleContent.contextMenu { messageMenu }
        }
    }

    @ViewBuilder private var bubbleContent: some View {
        switch message.kind {
        case .text:
            Text(messageText)
                .textSelection(.enabled)
                .bubbleStyle(sent: isSent)
        case .file:
            if message.isImage, message.fileURL != nil, fileIsReady {
                FileBubble(message: message, progress: progress)
                    .contentShape(Rectangle())
                    .onTapGesture { model.preview(message) }
                    .pointerStyle(.link)
                    .help("看大图")
            } else {
                FileBubble(message: message, progress: progress)
            }
        }
    }

    @ViewBuilder private var messageMenu: some View {
        ForEach(message.actions(fileExists: fileIsReady), id: \.self) { action in
            menuButton(action)
        }
    }

    @ViewBuilder private func menuButton(_ action: MessageAction) -> some View {
        switch action {
        case .copy:
            Button("复制") { Pasteboard.copy(message.text ?? "") }
        case .open:
            Button("打开") { if let url = message.fileURL { NSWorkspace.shared.open(url) } }
        case .showInFinder:
            Button("在访达中显示") { if let url = message.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
        case .delete:
            Button("删除", role: .destructive, action: deleteThis)
        case .cancelSend:
            Button("取消发送", action: cancelThis)
        }
    }

    private func deleteThis() {
        if let text = model.deleteMessage(message) {
            model.actionNotice = ActionNotice(title: "删除消息", text: text)
        }
    }

    private func cancelThis() {
        if let text = model.cancelSend(message) {
            model.actionNotice = ActionNotice(title: "取消发送", text: text)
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
                    Text(Formatters.fraction(progress?.fraction ?? 0))
                }
            case .delivered:
                Image(systemName: "checkmark")
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        }
    }
}

/// 气泡下面那一行里的工具。平时是次要信息的灰色，鼠标移上去才变深
private struct ToolButton: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @State private var isHovering = false

    init(_ symbol: String, title: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Theme.toolSymbolSize))
                .foregroundStyle(isHovering ? Color.primary : Color.secondary)
                .frame(width: Theme.toolIconSize, height: Theme.toolIconSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .onHover { isHovering = $0 }
    }
}

extension View {
    func bubbleStyle(sent: Bool) -> some View {
        padding(Theme.bubblePadding)
            .foregroundStyle(sent ? Theme.onSent : Color.primary)
            .background(sent ? Theme.sentFill : Theme.receivedFill, in: RoundedRectangle(cornerRadius: Theme.bubbleRadius))
    }
}

struct FileBubble: View {
    let message: Message
    let progress: TransferProgress.Entry?

    /// 文字格固定成最长一行的宽度、整行宽度和进度条宽度都定死，传输中文字一跳气泡不跟着抖。
    /// 380 是气泡的封顶，去掉内边距、图标和间距后文字加进度条还放得下
    static let stateTextWidth: CGFloat = 198
    static let stateBarWidth: CGFloat = 88
    static let stateLineWidth: CGFloat = stateBarWidth + 8 + stateTextWidth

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

    /// 发送中那行：进度条在文字左边。internal 是为了 RenderProbe 直接渲它量宽度
    @ViewBuilder var stateLine: some View {
        switch message.state {
        case .queued:
            Text("等待发送").font(.caption)
        case .sending:
            HStack(spacing: 8) {
                ProgressView(value: min(max(progress?.fraction ?? 0, 0), 1))
                    .frame(width: Self.stateBarWidth)
                    .tint(isSent ? Theme.onSent : Color.accentColor)
                Text(Formatters.transferLine(
                    fraction: progress?.fraction ?? 0,
                    bytesPerSecond: progress?.bytesPerSecond,
                    remainingSeconds: progress?.remainingSeconds
                ))
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: Self.stateTextWidth, alignment: .leading)
            }
            .font(.caption)
            .frame(width: Self.stateLineWidth)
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

struct ComposerView: View {
    @Environment(AppModel.self) private var model
    let peerID: UUID
    @State private var showsScreenshots = false

    private var peer: Peer? {
        model.peers.peer(id: peerID)
    }

    private var attachments: [AppModel.Attachment] {
        model.attachments(for: peerID)
    }

    /// 草稿留在界面模型里，按会话各留各的，不随视图销毁
    private var draft: Binding<String> {
        Binding(
            get: { model.draft(for: peerID) },
            set: { model.setDraft($0, for: peerID) }
        )
    }

    private var canSend: Bool {
        !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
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
                if let peer, peer.offersScreenshots {
                    Button {
                        showsScreenshots = true
                        Task { await model.screenshots.open(for: peer) }
                    } label: {
                        Image(systemName: "camera.viewfinder")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("取截图")
                    .frame(width: Theme.composerButtonSize, height: Theme.composerButtonSize)
                    .popover(isPresented: $showsScreenshots, arrowEdge: .bottom) {
                        ScreenshotPopover(peer: peer, picker: model.screenshots)
                    }
                    .onChange(of: model.screenshots.fetched) { _, fetched in
                        guard fetched != nil else { return }
                        _ = model.screenshots.takeFetched()
                        showsScreenshots = false
                    }
                }
                TextField(model.enterToSend ? "输入消息，回车 发送" : "输入消息，⌘↵ 发送", text: draft, axis: .vertical)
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
                .sendKeyBackground(active: canSend)
            }
        }
        .padding(Theme.composerPadding)
        .liquidGlass(in: RoundedRectangle(cornerRadius: Theme.composerRadius))
        .padding(.horizontal, Theme.composerInset)
        .padding(.bottom, Theme.composerInset)
    }

    private func send() {
        guard canSend else { return }
        if model.sendDraft(draft.wrappedValue, to: peerID) {
            draft.wrappedValue = ""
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
            AttachmentThumb(attachment: attachment)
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
