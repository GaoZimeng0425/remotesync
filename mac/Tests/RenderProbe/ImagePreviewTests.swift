import Foundation
import RemoteSyncCore
import TestScratch
import Testing
@testable import RemoteSync

/// 点图片气泡以后交给系统快速预览的是哪个文件（SPEC §5.5「图片气泡点开先看大图」）。预览面板本身不上屏，没看过
@MainActor
@Suite struct ImagePreviewTests {
    private func makeModel() throws -> AppModel {
        let root = TestScratch.make("RemoteSyncPreview")
        return AppModel(paths: AppPaths(root: root))
    }

    /// 收到的一个文件消息，[written] 为假时文件不在盘上
    private func receivedImage(_ model: AppModel, name: String, mimeType: String, written: Bool = true) throws -> Message {
        let url = model.paths.receivedDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory).appending(path: name)
        if written {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: 16).write(to: url)
        }
        return Message(
            peerID: UUID(), direction: .received, kind: .file, fileName: name, fileURL: url, mimeType: mimeType,
            fileSize: 16, createdAt: 1, receivedAt: 1
        )
    }

    @Test func previewingAnImageNamesItsFile() throws {
        let model = try makeModel()
        let image = try receivedImage(model, name: "截图.png", mimeType: "image/png")

        model.preview(image)

        #expect(model.previewURL == image.fileURL)
    }

    @Test func aFileThatIsNotAnImageOrNotOnDiskIsNotPreviewed() throws {
        let model = try makeModel()
        let missing = try receivedImage(model, name: "旧截图.png", mimeType: "image/png", written: false)
        let document = try receivedImage(model, name: "季度报表.pdf", mimeType: "application/pdf")
        let text = Message(peerID: UUID(), direction: .received, kind: .text, text: "你好")

        model.preview(missing)
        #expect(model.previewURL == nil)
        model.preview(document)
        #expect(model.previewURL == nil)
        model.preview(text)
        #expect(model.previewURL == nil)
    }
}
