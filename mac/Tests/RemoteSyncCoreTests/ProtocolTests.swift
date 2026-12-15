import Foundation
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

@Suite struct NetPolicyTests {
    @Test(arguments: [
        "100.109.120.118", "100.64.0.1", "100.127.255.255", "fd7a:115c:a1e0::be2d:7877",
        "127.0.0.1", "::1", "::ffff:100.109.120.118", "::ffff:646d:7876", "[fd7a:115c:a1e0::1]",
        "fd7a:115c:a1e0::1%en0", " 100.64.0.1 ", "0:0:0:0:0:ffff:100.109.120.118",
    ])
    func allowsTailscaleAndLoopback(host: String) {
        #expect(ConnectionMode.tailscale.network.admits(host))
    }

    @Test(arguments: [
        "", "192.168.1.5", "10.0.0.2", "100.63.255.255", "100.128.0.1", "::ffff:192.168.1.5",
        "fd7a:115c:a1e1::1", "fd00::1", "fe80::1", "example.ts.net", "localhost", "0.0.0.0",
        "[fd7a:115c:a1e0::1]:57290", "100.64.0.1:57290",
    ])
    func rejectsEverythingElse(host: String) {
        #expect(!ConnectionMode.tailscale.network.admits(host))
    }

    /// 飞连放行的是 IPv4 私网加回环（SPEC §3.1），含 IPv4-mapped IPv6 按 IPv4 判
    @Test(arguments: [
        "10.0.0.1", "10.255.255.254", "172.16.0.1", "172.31.255.255", "192.168.0.1", "192.168.255.255",
        "::ffff:192.168.1.5", "172.28.96.60", "192.168.58.204", "192.168.58.151", "127.0.0.1", "::1",
    ])
    func feilianModeAllowsPrivateNetworksAndLoopback(host: String) {
        #expect(ConnectionMode.feilian.network.admits(host))
    }

    /// 两档互斥：Tailscale 网段、链路本地、公网、域名在飞连档一律不放行
    @Test(arguments: [
        "9.255.255.255", "11.0.0.0", "172.15.255.255", "172.32.0.0", "192.167.1.1", "192.169.1.1",
        "::ffff:100.64.0.1", "100.64.0.1", "100.127.255.255", "fd7a:115c:a1e0::1", "169.254.1.1",
        "8.8.8.8", "example.com", "",
    ])
    func feilianModeRejectsEverythingOutsideThePrivateRanges(host: String) {
        #expect(!ConnectionMode.feilian.network.admits(host))
    }

    @Test(arguments: [
        ("::ffff:127.0.0.1", "127.0.0.1"),
        ("::ffff:646d:7876", "100.109.120.118"),
        ("127.0.0.1", "127.0.0.1"),
        ("[FD7A:115C:A1E0:0000:0000:0000:0000:0001]", "fd7a:115c:a1e0::1"),
        (" Pad.Tail.ts.net ", "pad.tail.ts.net"),
        ("fd7a:115c:a1e0:0:0:0:0:1", "fd7a:115c:a1e0::1"),
        ("::ffff:7f00:1", "127.0.0.1"),
        ("::1", "::1"),
        ("0:0:0:0:0:0:0:1", "::1"),
        ("0:0:0:0:0:0:0:0", "::"),
        ("fd7a:115c:a1e0:be2d:7877:0:0:0", "fd7a:115c:a1e0:be2d:7877::"),
        ("1:0:0:2:0:0:3:4", "1::2:0:0:3:4"),
        ("0:0:0:0:0:ffff:127.0.0.1", "127.0.0.1"),
        ("1:2:3:4:5:6:1.2.3.4", "1:2:3:4:5:6:102:304"),
        ("127.0.0.0001", "127.0.0.1"),
        ("1:0:2:3:4:5:6:7", "1:0:2:3:4:5:6:7"),
    ])
    func canonicalAddress(input: String, expected: String) {
        #expect(NetPolicy.canonicalAddress(input) == expected)
    }

    @Test func sameAddressIgnoresNotation() {
        #expect(NetPolicy.sameAddress("::ffff:7f00:1", "127.0.0.1"))
        #expect(NetPolicy.sameAddress("fd7a:115c:a1e0:0:0:0:0:1", "[fd7a:115c:a1e0::1]"))
        #expect(!NetPolicy.sameAddress("127.0.0.1", "127.0.0.2"))
        #expect(NetPolicy.sameAddress("Pad.ts.net", "pad.ts.net"))
    }
}

@Suite struct TokensTests {
    @Test func generatedTokenIsBase64URLWithoutPadding() {
        let token = Tokens.generate()
        #expect(token.count == 43)
        #expect(Tokens.looksValid(token))
        #expect(token.unicodeScalars.allSatisfy { $0.isASCII && $0 != "+" && $0 != "/" && $0 != "=" })
    }

    @Test func tokensAreUnique() {
        let tokens = Set((0 ..< 200).map { _ in Tokens.generate() })
        #expect(tokens.count == 200)
    }

    @Test func normalizeStripsPastedWhitespace() {
        #expect(Tokens.normalize("  abc\r\n") == "abc")
    }

    @Test(arguments: ["", "short", "has space in it", "含中文的令牌含中文的令牌含中文", String(repeating: "a", count: 201)])
    func looksValidRejectsMalformed(token: String) {
        #expect(!Tokens.looksValid(token))
    }

    @Test(arguments: [("abc", "abc", true), ("abc", "abd", false), ("abc", "ab", false), ("", "", true), ("", "a", false)])
    func constantTimeEquals(a: String, b: String, expected: Bool) {
        #expect(Tokens.constantTimeEquals(a, b) == expected)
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

@Suite struct TailscaleStatusTests {
    static let fixture = Data(
        """
        {
          "Version": "1.104.7",
          "MagicDNSSuffix": "tail31b91.ts.net",
          "Self": {"ID": "1", "StableID": "nABC", "HostName": "高子蒙的MacBook Pro", "DNSName": "elevatesphere-macbook.tail31b91.ts.net.",
                   "OS": "macOS", "TailscaleIPs": ["100.119.43.15", "fd7a:115c:a1e0::ae2d:2b10:1"], "Online": true},
          "Peer": {
            "nDEF": {"ID": "2", "StableID": "nDEF", "HostName": "Xiaomi Pad 9 Pro Max", "DNSName": "xiaomi-pad-9-pro-max.tail31b91.ts.net.",
                     "OS": "android", "TailscaleIPs": ["100.109.120.118", "fd7a:115c:a1e0::be2d:7877:1"], "Online": true},
            "nGHI": {"ID": "3", "StableID": "nGHI", "HostName": "锤子 R2", "DNSName": "mobile-r2.tail31b91.ts.net.",
                     "OS": "android", "TailscaleIPs": ["100.64.23.11"], "Online": false}
          }
        }
        """.utf8
    )

    @Test func parsesSelfAndPeers() throws {
        let status = try TailscaleStatus.parse(Self.fixture)
        #expect(status.magicDNSSuffix == "tail31b91.ts.net")
        #expect(status.selfDevice.isSelf)
        #expect(status.selfDevice.dnsLabel == "elevatesphere-macbook")
        #expect(status.peers.map(\.hostName) == ["Xiaomi Pad 9 Pro Max", "锤子 R2"])
        let pad = try #require(status.peers.first { $0.dnsLabel == "xiaomi-pad-9-pro-max" })
        #expect(pad.dnsName == "xiaomi-pad-9-pro-max.tail31b91.ts.net")
        #expect(pad.online)
        #expect(pad.os == "android")
    }

    @Test func prefersMagicDNSNameThenIP() throws {
        let status = try TailscaleStatus.parse(Self.fixture)
        #expect(status.peers[0].preferredHost == "xiaomi-pad-9-pro-max.tail31b91.ts.net")

        var root = try JSONSerialization.jsonObject(with: Self.fixture) as! [String: Any]
        var peerDicts = root["Peer"] as! [String: [String: Any]]
        var phone = peerDicts["nGHI"]!
        phone["DNSName"] = ""
        peerDicts["nGHI"] = phone
        root["Peer"] = peerDicts
        let parsed = try TailscaleStatus.parse(JSONSerialization.data(withJSONObject: root))
        #expect(parsed.peers.first { $0.addresses == ["100.64.23.11"] }?.preferredHost == "100.64.23.11")
    }

    @Test func resolvesAddressToDevice() throws {
        let status = try TailscaleStatus.parse(Self.fixture)
        let resolved = try #require(status.resolvedPeer(for: "fd7a:115c:a1e0::be2d:7877:1"))
        #expect(resolved.host == "xiaomi-pad-9-pro-max.tail31b91.ts.net")
        #expect(resolved.platform == "android")
        #expect(status.device(address: "100.1.2.3") == nil)
    }

    @Test func rejectsGarbage() {
        #expect(throws: TailscaleStatus.Failure.self) { try TailscaleStatus.parse(Data("nope".utf8)) }
        #expect(throws: TailscaleStatus.Failure.self) { try TailscaleStatus.parse(Data("[]".utf8)) }
    }

    /** 2026-12-09 从 `tailscale status --json` 里抄来的样子：状态是带小数秒的，小数只有一位 */
    @Test func readsBackendStateAndLastSeen() throws {
        var root = try JSONSerialization.jsonObject(with: Self.fixture) as! [String: Any]
        root["BackendState"] = "Stopped"
        let peerDicts = root["Peer"] as! [String: [String: Any]]
        var phone = peerDicts["nGHI"]!
        phone["LastSeen"] = "2026-12-08T09:48:33.1Z"
        var peers = peerDicts
        peers["nGHI"] = phone
        root["Peer"] = peers
        let status = try TailscaleStatus.parse(JSONSerialization.data(withJSONObject: root))
        #expect(status.backendState == "Stopped")
        let seen = try #require(status.peers.first { $0.hostName == "锤子 R2" }?.lastSeen)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        #expect(
            calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: seen)
                == DateComponents(year: 2026, month: 12, day: 8, hour: 9, minute: 48, second: 33)
        )
        // 没有这个键的设备不猜一个时刻
        #expect(status.peers[0].lastSeen == nil)
    }

    @Test func onlinePeerHasNoLastSeen() throws {
        var root = try JSONSerialization.jsonObject(with: Self.fixture) as! [String: Any]
        let peerDicts = root["Peer"] as! [String: [String: Any]]
        var pad = peerDicts["nDEF"]!
        pad["LastSeen"] = "0001-01-01T00:00:00Z"
        var peers = peerDicts
        peers["nDEF"] = pad
        root["Peer"] = peers
        let status = try TailscaleStatus.parse(JSONSerialization.data(withJSONObject: root))
        #expect(status.peers[0].lastSeen == nil)
        // 旧版本的输出里没有本机的状态
        #expect(try TailscaleStatus.parse(Self.fixture).backendState == nil)
    }

    @Test func findsDeviceByTheHostAPeerWasSavedWith() throws {
        let status = try TailscaleStatus.parse(Self.fixture)
        #expect(status.device(forHost: "xiaomi-pad-9-pro-max.tail31b91.ts.net")?.hostName == "Xiaomi Pad 9 Pro Max")
        #expect(status.device(forHost: "XIAOMI-PAD-9-PRO-MAX.tail31b91.ts.net.")?.hostName == "Xiaomi Pad 9 Pro Max")
        #expect(status.device(forHost: "fd7a:115c:a1e0::be2d:7877:1")?.hostName == "Xiaomi Pad 9 Pro Max")
        #expect(status.device(forHost: "[100.64.23.11]")?.hostName == "锤子 R2")
        #expect(status.device(forHost: "10.0.0.9") == nil)
    }
}
