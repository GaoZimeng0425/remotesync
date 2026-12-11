import Foundation
import Testing
@testable import RemoteSyncCore

/// 线上的三个取截图类型（SPEC §3.3）。这组字面量与 Android 的用例是同一组，一个字符都不能改
@Suite struct ScreenshotCodingTests {
    @Test func screenshotRoundTripsAndRejectsMissingFields() throws {
        let json = #"{"id":"7","fileName":"Screenshot_2026-12-10-03-58-12.png","mimeType":"image/png","fileSize":123456,"createdAt":1733300000000,"width":3408,"height":2272}"#
        let decoded = try Wire.decode(Screenshot.self, from: Data(json.utf8))
        #expect(decoded.id == "7")
        #expect(decoded.fileName == "Screenshot_2026-12-10-03-58-12.png")
        #expect(decoded.mimeType == "image/png")
        #expect(decoded.fileSize == 123_456)
        #expect(decoded.createdAt == 1_733_300_000_000)
        #expect(decoded.width == 3408)
        #expect(decoded.height == 2272)
        let roundTripped = try Wire.decode(Screenshot.self, from: Wire.encode(decoded))
        #expect(roundTripped == decoded)
        let withoutWidth = #"{"id":"7","fileName":"a.png","mimeType":"image/png","fileSize":1,"createdAt":1,"height":2}"#
        #expect(throws: (any Error).self) {
            try Wire.decode(Screenshot.self, from: Data(withoutWidth.utf8))
        }
    }

    @Test func screenshotPageKeepsOrderAndAllowsEmpty() throws {
        let json = #"{"items":[{"id":"9","fileName":"b.png","mimeType":"image/png","fileSize":2,"createdAt":1733300001000,"width":10,"height":20},{"id":"8","fileName":"a.jpg","mimeType":"image/jpeg","fileSize":1,"createdAt":1733300000000,"width":1,"height":2}]}"#
        let page = try Wire.decode(ScreenshotPage.self, from: Data(json.utf8))
        #expect(page.items.map(\.id) == ["9", "8"])
        #expect(page.items[0] == Screenshot(id: "9", fileName: "b.png", mimeType: "image/png", fileSize: 2, createdAt: 1_733_300_001_000, width: 10, height: 20))
        #expect(page.items[1] == Screenshot(id: "8", fileName: "a.jpg", mimeType: "image/jpeg", fileSize: 1, createdAt: 1_733_300_000_000, width: 1, height: 2))
        let empty = try Wire.decode(ScreenshotPage.self, from: Data(#"{"items":[]}"#.utf8))
        #expect(empty.items.isEmpty)
    }

    @Test func fetchResponseDecodesUUIDAndRejectsOthers() throws {
        let json = #"{"id":"6f9619ff-8b86-d011-b42d-00c04fc964ff"}"#
        let decoded = try Wire.decode(FetchResponse.self, from: Data(json.utf8))
        #expect(decoded.id == UUID(uuidString: "6f9619ff-8b86-d011-b42d-00c04fc964ff"))
        #expect(throws: (any Error).self) {
            try Wire.decode(FetchResponse.self, from: Data(#"{"id":"不是 UUID"}"#.utf8))
        }
    }
}
