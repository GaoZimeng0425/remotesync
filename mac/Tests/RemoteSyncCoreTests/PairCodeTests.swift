import CoreImage
import Foundation
import Testing
@testable import RemoteSyncCore

@Suite struct PairCodeTests {
    /// golden 串：Mac 出码与 Android 解码测同一个字面量，改格式两端同一个 commit 一起红
    static let golden = #"{"app":"remotesync","kind":"pair","protocol":1,"host":"100.119.43.15","port":57290,"deviceName":"高子蒙的MacBook Pro"}"#

    @Test func encodesGoldenJsonWithFixedFieldOrder() {
        let code = PairCode(host: "100.119.43.15", port: 57_290, deviceName: "高子蒙的MacBook Pro")
        #expect(code.json == Self.golden)
    }

    /// 有几个地址时多写一个 hosts，旧版本不认识它，只用 host
    static let goldenWithHosts = #"{"app":"remotesync","kind":"pair","protocol":1,"host":"100.119.43.15","port":57290,"hosts":["100.119.43.15","192.168.1.5"],"deviceName":"Mac"}"#

    @Test func severalAddressesGoIntoHosts() {
        let code = PairCode(host: "100.119.43.15", port: 57_290, deviceName: "Mac", hosts: ["100.119.43.15", "192.168.1.5"])
        #expect(code.json == Self.goldenWithHosts)
        #expect(PairCode(host: "100.119.43.15", port: 57_290, deviceName: "高子蒙的MacBook Pro", hosts: ["100.119.43.15"]).json == Self.golden)
    }

    @Test func keepsRawChineseAndRoundTripsThroughJSONSerialization() throws {
        let name = "说\"你好\"\\路径"
        let code = PairCode(host: "100.119.43.15", port: 57_290, deviceName: name)
        let json = try #require(code.json)
        let root = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(root["host"] as? String == "100.119.43.15")
        #expect(root["port"] as? Int == 57_290)
        #expect(root["deviceName"] as? String == name)
        #expect(json.contains("你好"))
        #expect(json.contains("路径"))
        #expect(!json.contains("\\u"))
    }

    @Test func truncatesLongDeviceNameOnCharacterBoundary() throws {
        let name = String(repeating: "蒙", count: 200)
        let code = PairCode(host: "100.119.43.15", port: 57_290, deviceName: name)
        let json = try #require(code.json)
        #expect(json.utf8.count <= 512)
        let root = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let parsed = try #require(root["deviceName"] as? String)
        #expect(!parsed.isEmpty)
        #expect(name.hasPrefix(parsed))
        #expect(parsed == String(name.prefix(parsed.count)))
    }

    @Test(arguments: [("a b", 0), ("a b", 65_536), ("", 0), ("", 65_536)])
    func rejectsInvalidHostAndPort(host: String, port: Int) {
        #expect(PairCode(host: host, port: port, deviceName: "Mac").json == nil)
    }

    /// 生成→系统解码器读回：不依赖摄像头，客观证明出码内容没坏
    @Test func qrImageDecodesBackToSameText() throws {
        let image = try #require(QrCode.image(for: Self.golden))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let detector = try #require(
            CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        )
        let decoded = detector
            .features(in: scaled)
            .compactMap { $0 as? CIQRCodeFeature }
            .first?.messageString
        #expect(decoded == Self.golden)
    }
}
