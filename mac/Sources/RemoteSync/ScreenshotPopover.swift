import AppKit
import RemoteSyncCore
import SwiftUI

/// 取截图浮窗的内容视图（SPEC §5.5）。状态都在 ScreenshotPicker 里，这里只摆出来
struct ScreenshotPopover: View {
    let peer: Peer
    var picker: ScreenshotPicker

    private static let thumbnailHeight: CGFloat = 72

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Theme.bubbleMetaSpacing), count: 4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.bubbleMetaSpacing) {
            Text("\(peer.displayName) 上的截图")
                .font(.title2)
                .bold()
            if let failure = picker.fetchFailure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .padding(Theme.chatInsets)
        .frame(width: 360)
        .frame(maxHeight: 400, alignment: .top)
    }

    @ViewBuilder private var content: some View {
        switch picker.phase {
        case .idle, .loading:
            Text("正在读取…")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .failed(let reason):
            Text(reason)
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        case .loaded(let items) where items.isEmpty:
            Text("对方设备上没有截图")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .loaded(let items):
            ScrollView {
                LazyVGrid(columns: columns, spacing: Theme.bubbleMetaSpacing) {
                    ForEach(items) { item in
                        cell(item)
                    }
                }
            }
        }
    }

    private func cell(_ item: Screenshot) -> some View {
        Button {
            Task { await picker.fetch(item, for: peer) }
        } label: {
            VStack(spacing: Theme.bubbleMetaSpacing) {
                thumbnail(item)
                Text(TimeText.stamp(item.createdDate))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .task {
            await picker.loadThumbnail(item, for: peer)
        }
        // 一次只取一张，取回的时候别的格子暂时点不动
        .disabled(picker.fetching != nil)
        .overlay {
            if picker.fetching == item.id {
                ProgressView()
            }
        }
    }

    /// 缩略图到了先显示一张，取不到的格子留灰色占位。
    /// 垫一块透明的再 overlay：scaledToFill 的图会溢出格子，靠外层的 clipShape 裁掉
    @ViewBuilder private func thumbnail(_ item: Screenshot) -> some View {
        if let data = picker.thumbnails[item.id], let image = NSImage(data: data) {
            Color.clear
                .frame(height: Self.thumbnailHeight)
                .frame(maxWidth: .infinity)
                .overlay { Image(nsImage: image).resizable().scaledToFill() }
                .clipShape(RoundedRectangle(cornerRadius: Theme.thumbnailRadius))
        } else {
            Image(systemName: "photo")
                .foregroundStyle(.secondary)
                .frame(height: Self.thumbnailHeight)
                .frame(maxWidth: .infinity)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.thumbnailRadius))
        }
    }
}
