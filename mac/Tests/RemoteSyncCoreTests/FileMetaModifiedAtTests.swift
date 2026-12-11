import Foundation
import Testing
@testable import RemoteSyncCore

/// `FileMeta.modifiedAt` 的编解码（SPEC §3.3）。和 Android 的 `FileMetaModifiedAtTest` 是同一组字面量
@Suite struct FileMetaModifiedAtTests {
    private static let id = "2b7c9f36-1d4e-4a5b-8c6f-0e1f2a3b4c5d"
    private static let head =
        #"{"createdAt":1733300000000,"fileName":"季度报表.pdf","fileSize":123,"id":"\#(id)","kind":"file","mimeType":"application/pdf""#

    private func meta(_ tail: String) throws -> FileMeta {
        try FileMeta(headerValue: Data((Self.head + tail + "}").utf8).base64EncodedString())
    }

    @Test(arguments: [
        (#","modifiedAt":1733200000000"#, Int64(1_733_200_000_000)),
        ("", Int64(0)),
        (#","modifiedAt":0"#, Int64(0)),
        (#","modifiedAt":-5"#, Int64(0)),
        (#","modifiedAt":1733200000000,"future":true"#, Int64(1_733_200_000_000)),
    ])
    func decodesModifiedAt(tail: String, expected: Int64) throws {
        #expect(try meta(tail).modifiedAt == expected)
    }

    @Test(arguments: [
        #","modifiedAt":null"#,
        #","modifiedAt":"昨天"#,
        #","modifiedAt":1.5"#,
    ])
    func rejectsAModifiedAtThatIsNotAnInteger(tail: String) {
        // 话和 Android 的一字不差
        #expect(throws: ProtocolError.badRequest("文件信息无法解析")) { try meta(tail) }
    }

    @Test func alwaysWritesTheField() throws {
        let known = FileMeta(fileName: "a", mimeType: "b", fileSize: 1, createdAt: 5, modifiedAt: 1_733_200_000_000)
        let unknown = FileMeta(fileName: "a", mimeType: "b", fileSize: 1, createdAt: 5)

        #expect(String(decoding: try Wire.encode(known), as: UTF8.self).hasSuffix(#""modifiedAt":1733200000000}"#))
        #expect(String(decoding: try Wire.encode(unknown), as: UTF8.self).hasSuffix(#""modifiedAt":0}"#))
    }

    @Test func modificationTimeComesFromTheFile() throws {
        let file = makeTempDirectory().appending(path: "旧文档.pdf")
        try Data(repeating: 7, count: 16).write(to: file)
        let stamp = Date(timeIntervalSince1970: 1_577_934_245)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)

        #expect(FileMeta.modificationTime(of: file) == 1_577_934_245_000)
        // 读不到就是 0，不抛错：发文件不该因为这一点失败
        #expect(FileMeta.modificationTime(of: file.deletingPathExtension().appending(path: "没有这个文件")) == 0)
    }
}
