import AppKit
import Foundation
import TestScratch
import Testing
@testable import RemoteSyncCore

/// 粘贴进来的图片和文件怎么变成待发送引用的文件，会话输入框里的 ⌘V 什么时候被接住。剪贴板一律用私有的，不碰一般剪贴板
@MainActor
struct PastedFilesTests {
    private static func bitmap(_ format: NSBitmapImageRep.FileType) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return rep.representation(using: format, properties: [:])!
    }

    private static func item(_ types: [NSPasteboard.PasteboardType: Data]) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        for (type, data) in types {
            item.setData(data, forType: type)
        }
        return item
    }

    private static func event(_ characters: String, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 9
        )!
    }

    private static func scratch() throws -> URL {
        let url = TestScratch.make("remotesync-pasted")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func picksTheImageOutOfAnItem() {
        let png = Self.bitmap(.png)
        #expect(PastedFiles.contents(of: [Self.item([.png: png])]) == [.image(png, format: .png)])
        let tiff = Self.bitmap(.tiff)
        #expect(PastedFiles.contents(of: [Self.item([.tiff: tiff])]) == [.image(tiff, format: .tiff)])
    }

    @Test func keepsTheOriginalFileWhenTheItemIsOneWrittenByTheFinder() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("dev.local.remotesync.tests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let file = try Self.scratch().appending(path: "会议纪要.docx")
        try Data(repeating: 0, count: 48).write(to: file)
        #expect(board.writeObjects([file as NSURL]))
        #expect(PastedFiles.contents(of: board.pasteboardItems ?? []) == [.file(file)])
        // 访达拷贝一张图片文件时，同一项里既有文件地址也有图片数据，按文件走才留得住原名
        let item = Self.item([.fileURL: file.dataRepresentation, .png: Self.bitmap(.png)])
        #expect(PastedFiles.contents(of: [item]) == [.file(file)])
    }

    @Test func dropsTextAndAddressesThatAreNotFiles() {
        #expect(PastedFiles.contents(of: [Self.item([.string: Data("一段字".utf8)])]).isEmpty)
        let web = URL(string: "https://example.com/a.png")!
        #expect(PastedFiles.contents(of: [Self.item([.fileURL: web.dataRepresentation])]).isEmpty)
        #expect(PastedFiles.contents(of: []).isEmpty)
    }

    @Test func keepsItemsInOrderAndTakesThePNGWhenBothAreThere() {
        let png = Self.bitmap(.png)
        let tiff = Self.bitmap(.tiff)
        let text = Self.item([.string: Data("一段字".utf8)])
        #expect(
            PastedFiles.contents(of: [text, Self.item([.tiff: tiff, .png: png]), Self.item([.tiff: tiff])])
                == [.image(png, format: .png), .image(tiff, format: .tiff)]
        )
    }

    @Test func writesBitmapsAsPNGFilesThatDoNotCollide() throws {
        let directory = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = Self.bitmap(.png)
        let tiff = Self.bitmap(.tiff)

        let first = try PastedFiles.file(for: .image(png, format: .png), in: directory)
        #expect(first == directory.appending(path: "粘贴的图片.png"))
        #expect(try Data(contentsOf: first) == png)

        let second = try PastedFiles.file(for: .image(tiff, format: .tiff), in: directory)
        #expect(second == directory.appending(path: "粘贴的图片 2.png"))
        let rep = try #require(NSBitmapImageRep(data: try Data(contentsOf: second)))
        #expect(rep.pixelsWide == 2 && rep.pixelsHigh == 2)

        let third = try PastedFiles.file(for: .image(png, format: .png), in: directory)
        #expect(third == directory.appending(path: "粘贴的图片 3.png"))
    }

    @Test func leavesAnExistingFileWhereItIs() throws {
        let directory = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "会议纪要.docx")
        try Data(repeating: 0, count: 48).write(to: file)
        #expect(try PastedFiles.file(for: .file(file), in: directory.appending(path: "Pasted")) == file)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == ["会议纪要.docx"])
    }

    @Test func refusesABitmapItCannotDecode() throws {
        let directory = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(throws: PastedFiles.Failure.unreadableImage) {
            try PastedFiles.file(for: .image(Data("不是图片".utf8), format: .tiff), in: directory)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func prepareEmptiesWhatWasPastedLastTime() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        try paths.prepare()
        try Self.bitmap(.png).write(to: paths.pastedDirectory.appending(path: "粘贴的图片.png"))
        try paths.prepare()
        #expect(FileManager.default.fileExists(atPath: paths.pastedDirectory.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.pastedDirectory.path).isEmpty)
    }

    @Test func takesOnlyPlainCommandV() {
        #expect(PasteShortcut.isPlainPaste(Self.event("v", [.command])))
        // 大写锁定着按 ⌘V，报上来的字母是大写
        #expect(PasteShortcut.isPlainPaste(Self.event("V", [.command, .capsLock])))
        #expect(!PasteShortcut.isPlainPaste(Self.event("v", [.command, .shift])))
        #expect(!PasteShortcut.isPlainPaste(Self.event("v", [.command, .option])))
        #expect(!PasteShortcut.isPlainPaste(Self.event("v", [.command, .control])))
        #expect(!PasteShortcut.isPlainPaste(Self.event("v", [])))
        #expect(!PasteShortcut.isPlainPaste(Self.event("c", [.command])))
    }

    @Test func stepsAsideWhenTheClipboardHasText() {
        let image = [PastedContent.image(Self.bitmap(.png), format: .png)]
        let file = [PastedContent.file(URL(filePath: "/tmp/会议纪要.docx"))]
        #expect(!PasteShortcut.attaches(hasText: true, attachable: image))
        #expect(PasteShortcut.attaches(hasText: false, attachable: image))
        #expect(PasteShortcut.attaches(hasText: false, attachable: file))
        #expect(!PasteShortcut.attaches(hasText: false, attachable: []))
    }
}
