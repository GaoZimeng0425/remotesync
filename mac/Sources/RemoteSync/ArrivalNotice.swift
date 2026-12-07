import AppKit
import RemoteSyncCore
import SwiftUI

/// 收到消息时弹在屏幕右上角的提示条。面板不激活应用，用户正在别的应用里打字时焦点不动。
@MainActor
final class ArrivalNotice {
    struct Item {
        let message: Message
        let sender: String
    }

    /// 点「在 RemoteSync 中查看」时调用，参数是这条消息所属的会话
    var onShowInApp: ((UUID) -> Void)?

    private let panel: ArrivalPanel
    private var hideTask: Task<Void, Never>?

    private static let screenMargin: CGFloat = 12
    private static let visibleDuration = Duration.seconds(10)

    init() {
        panel = ArrivalPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
    }

    func show(_ item: Item) {
        let card = ArrivalCard(
            item: item,
            onDone: { [weak self] in self?.dismiss() },
            onShowInApp: { [weak self] in self?.showInApp(item.message.peerID) }
        )
        // 每次新建：给已有的承载视图换内容后立刻读 fittingSize，量到的还是上一条的尺寸
        let view = NSHostingView(rootView: card)
        // 只报内容的理想尺寸，不去约束窗口：窗口大小由 place 决定
        view.sizingOptions = [.intrinsicContentSize]
        panel.contentView = view
        place(height: view.fittingSize.height)
        // 不做淡入：锁屏时动画不走，面板会一直停在透明
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        scheduleHide()
    }

    func dismiss() {
        hideTask?.cancel()
        hideTask = nil
        panel.orderOut(nil)
    }

    private func showInApp(_ peerID: UUID) {
        dismiss()
        onShowInApp?(peerID)
    }

    /// 鼠标停在提示条上就重新计时，移开满 visibleDuration 才收起
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            // 按墙上时钟算：定时器哪次醒来得晚，也不会把这十秒拖长
            var awaySince = ContinuousClock.now
            while ContinuousClock.now < awaySince + Self.visibleDuration, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if self?.isMouseInside == true {
                    awaySince = ContinuousClock.now
                }
            }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private var isMouseInside: Bool {
        panel.isVisible && NSPointInRect(NSEvent.mouseLocation, panel.frame)
    }

    private func place(height: CGFloat) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        panel.setFrame(
            NSRect(
                x: visible.maxX - ArrivalCard.width - Self.screenMargin,
                y: visible.maxY - height - Self.screenMargin,
                width: ArrivalCard.width,
                height: height
            ),
            display: false
        )
    }
}

/// 永不当 key window，点它上面的按钮不会把键盘焦点从别的应用手里拿走
private final class ArrivalPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

private struct ArrivalCard: View {
    static let width: CGFloat = 320

    let item: ArrivalNotice.Item
    /// 复制、打开、关闭之后都要收起提示条
    let onDone: () -> Void
    let onShowInApp: () -> Void

    private var message: Message { item.message }
    private var isText: Bool { message.kind == .text }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(item.sender) 发来一条\(isText ? "消息" : "文件")")
                    .font(.headline)
                Spacer()
                Button(action: onDone) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("关闭")
            }
            content
            HStack {
                Button(isText ? "复制" : "打开", action: handle)
                    .buttonStyle(.borderedProminent)
                Spacer()
                Button("在 RemoteSync 中查看", action: onShowInApp)
                    .buttonStyle(.link)
            }
        }
        .padding(14)
        .frame(width: Self.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var content: some View {
        if isText {
            Text(TextPreview.excerpt(message.text ?? ""))
                .lineLimit(6)
        } else {
            HStack(spacing: 10) {
                FileIcon(message: message)
                VStack(alignment: .leading, spacing: 3) {
                    Text(message.fileName ?? "文件")
                        .lineLimit(2)
                    Text(message.fileSizeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// 先收起再打开文件：被打开的应用会被拉到前台，提示条不该留在它上面
    private func handle() {
        onDone()
        if isText {
            Pasteboard.copy(message.text ?? "")
        } else if let url = message.fileURL {
            NSWorkspace.shared.open(url)
        }
    }
}
