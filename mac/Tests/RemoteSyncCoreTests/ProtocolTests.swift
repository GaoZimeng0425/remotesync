import Foundation
import enum RemoteLinkCore.AccessToken
import Testing
@testable import RemoteSyncCore

@Suite struct WireProtocolTests {
    @Test func textPayloadUsesProtocolFieldNames() throws {
        let payload = TextPayload(text: "你好", createdAt: 1_000)
        let json = String(decoding: try Wire.encode(payload), as: UTF8.self)
        #expect(json == #"{"createdAt":1000,"id":"\#(payload.id.uuidString)","kind":"text","text":"你好"}"#)
    }

    @Test func infoSerializesProtocolAsLowercaseKey() throws {
        let data = try Wire.encode(InfoResponse(deviceName: "Mac", port: 57_290))
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains(#""protocol":1"#))
        #expect(json.contains(#""app":"remotesync""#))
    }

    @Test func payloadsRoundTrip() throws {
        let meta = FileMeta(fileName: "截图 2026.png", mimeType: "image/png", fileSize: 1234, createdAt: 7)
        let decoded = try Wire.decode(FileMeta.self, from: Wire.encode(meta))
        #expect(decoded == meta)

        let receipt = Receipt(id: meta.id, receivedAt: 99)
        #expect(try Wire.decode(Receipt.self, from: Wire.encode(receipt)) == receipt)

        let request = PairRequest(deviceName: "Pad", port: 1, token: "abc")
        #expect(try Wire.decode(PairRequest.self, from: Wire.encode(request)) == request)
    }

    @Test func uuidDecodesFromLowercaseString() throws {
        let lower = "0f3a9c2e-5b41-4f8d-9a27-6c1d2e3f4a5b"
        let receipt = try Wire.decode(Receipt.self, from: Data(#"{"id":"\#(lower)","receivedAt":5}"#.utf8))
        #expect(receipt.id.uuidString.lowercased() == lower)
    }

    @Test func unknownKeysAreIgnored() throws {
        let data = Data(#"{"deviceName":"Pad","port":1,"token":"abc","future":true}"#.utf8)
        #expect(try Wire.decode(PairResponse.self, from: data).deviceName == "Pad")
    }

    @Test func fileMetaHeaderSurvivesNonASCIIName() throws {
        let meta = FileMeta(fileName: "年度总结 终版 v2.pdf", mimeType: "application/pdf", fileSize: 9)
        let header = meta.headerValue
        #expect(header.allSatisfy { $0.isASCII })
        #expect(try FileMeta(headerValue: header) == meta)
    }

    @Test(arguments: [
        "",
        "not base64!",
        Data("{}".utf8).base64EncodedString(),
        Data(#"{"id":"0F3A9C2E-5B41-4F8D-9A27-6C1D2E3F4A5B","kind":"text","fileName":"","mimeType":"","fileSize":1,"createdAt":1}"#.utf8).base64EncodedString(),
    ])
    func fileMetaRejectsBrokenHeaders(header: String) {
        #expect(throws: (any Error).self) { try FileMeta(headerValue: header) }
    }
}

@Suite struct TokensTests {
    /// 令牌由 remote-link 生成，要过得了线上格式这一关
    @Test func generatedTokenIsBase64URLWithoutPadding() {
        let token = AccessToken.generate()
        #expect(token.count == 43)
        #expect(Tokens.looksValid(token))
        #expect(token.unicodeScalars.allSatisfy { $0.isASCII && $0 != "+" && $0 != "/" && $0 != "=" })
    }

    @Test func normalizeStripsPastedWhitespace() {
        #expect(Tokens.normalize("  abc\r\n") == "abc")
    }

    @Test(arguments: ["", "short", "has space in it", "含中文的令牌含中文的令牌含中文", String(repeating: "a", count: 201)])
    func looksValidRejectsMalformed(token: String) {
        #expect(!Tokens.looksValid(token))
    }
}

@Suite struct FileNameTests {
    @Test(arguments: [
        ("report.pdf", "report.pdf"),
        ("../../etc/passwd", "passwd"),
        ("C:\\Windows\\win.ini", "C__Windows_win.ini"),
        ("a/b/c.txt", "c.txt"),
        ("..", "file"),
        (".", "file"),
        ("", "file"),
        ("bad\nname", "bad_name"),
    ])
    func sanitizesForDisk(input: String, expected: String) {
        #expect(FileName.sanitized(input) == expected)
    }

    @Test func longNamesAreCutByUTF16Units() {
        // APFS 文件名上限是 255 个 UTF-16 码元，emoji 一个占两个
        #expect(FileName.sanitized(String(repeating: "😀", count: 150) + ".pdf").utf16.count == 200)
        #expect(FileName.sanitized(String(repeating: "文", count: 300)) == String(repeating: "文", count: 200))
    }
}

@Suite struct AddressInputTests {
    @Test(arguments: [
        ("xiaomi-pad-9-pro-max.tail31b91.ts.net", 57_290, nil),
        ("100.109.120.118", 57_290, nil),
        ("fd7a:115c:a1e0::1", 1, nil),
        ("[fd7a::1]", 65_535, nil),
        ("my mac", 57_290, "地址里只能有字母、数字、点、冒号和短横线"),
        ("pad|tail", 57_290, "地址里只能有字母、数字、点、冒号和短横线"),
        ("", 57_290, "请输入对方设备的地址"),
        ("pad.ts.net", 0, "端口需在 1 到 65535 之间"),
        ("pad.ts.net", 70_000, "端口需在 1 到 65535 之间"),
    ])
    func validates(host: String, port: Int, expected: String?) {
        #expect(AddressInput.problem(host: host, port: port) == expected)
    }

    @Test func invalidAddressIsAnErrorNotACrash() async throws {
        let broken = Peer(name: "x", host: "my mac", port: -5, token: "t")
        #expect(HTTPClient.baseURL(host: "my mac", port: -5) == nil)
        await #expect(throws: SendFailure.self) { try await PeerClient(peer: broken, ownToken: { "" }).fetchInfo() }
        await #expect(throws: SendFailure.self) { try await PeerClient.pair(host: "my mac", port: 57_290, announcing: LocalConfig(deviceName: "甲")) }
    }
}
