import Foundation
import Testing
@testable import RemoteSyncCore

@Suite struct TextPreviewTests {
    @Test func lineFoldsWhitespaceRunsIntoSingleSpaces() {
        #expect(TextPreview.line("甲\n乙\t丙  丁\n\n戊") == "甲 乙 丙 丁 戊")
    }

    @Test func lineTrimsLeadingAndTrailingWhitespace() {
        #expect(TextPreview.line(" \t 第一行 \n 第二行 \n ") == "第一行 第二行")
        #expect(TextPreview.line("") == "")
        #expect(TextPreview.line("  \n\t  ") == "")
    }

    @Test func lineAtExactLimitHasNoEllipsis() {
        #expect(TextPreview.line("一二三四五", limit: 5) == "一二三四五")
        #expect(TextPreview.line("一二三四五六", limit: 5) == "一二三四五…")
    }

    @Test func lineDropsTheSpaceBeforeAnEllipsis() {
        #expect(TextPreview.line("ab cdefgh", limit: 3) == "ab…")
    }

    @Test func lineNeverSplitsGraphemeClusters() {
        #expect(TextPreview.line("👍🏽👍🏽👍🏽", limit: 2) == "👍🏽👍🏽…")
        #expect(TextPreview.line("中文文本", limit: 3) == "中文文…")
        #expect(TextPreview.line("e\u{301}e\u{301}e\u{301}", limit: 2) == "e\u{301}e\u{301}…")
    }

    @Test func excerptKeepsInteriorWhitespaceVerbatim() {
        #expect(TextPreview.excerpt("  甲\n乙\t丙  ", limit: 400) == "甲\n乙\t丙")
        #expect(TextPreview.excerpt("甲\n\n乙", limit: 400) == "甲\n\n乙")
    }

    @Test func excerptTruncatesBeyondLimitWithoutSplittingClusters() {
        #expect(TextPreview.excerpt("一二三四五", limit: 4) == "一二三四…")
        #expect(TextPreview.excerpt("👍🏽👍🏽👍🏽", limit: 2) == "👍🏽👍🏽…")
    }

    @Test func nonPositiveLimitYieldsEmptyString() {
        #expect(TextPreview.line("内容", limit: 0) == "")
        #expect(TextPreview.line("内容", limit: -3) == "")
        #expect(TextPreview.excerpt("内容", limit: 0) == "")
        #expect(TextPreview.excerpt("内容", limit: -3) == "")
    }

    @Test func millionCharacterInputTruncatesToLimitPlusEllipsis() {
        let big = String(repeating: "字", count: 1_000_000)
        #expect(TextPreview.line(big) == String(repeating: "字", count: 80) + "…")
        #expect(TextPreview.excerpt(big) == String(repeating: "字", count: 400) + "…")
    }

    @Test func messageSummaryFoldsTextAndKeepsFileName() {
        let peer = UUID()
        #expect(Message(peerID: peer, direction: .received, kind: .text, text: "第一行\n第二行", createdAt: 0).summary == "第一行 第二行")
        #expect(Message(peerID: peer, direction: .received, kind: .file, fileName: "照片.jpg", createdAt: 0).summary == "照片.jpg")
        #expect(Message(peerID: peer, direction: .received, kind: .file, createdAt: 0).summary == "文件")
    }
}
