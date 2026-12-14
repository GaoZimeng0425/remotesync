import AppKit
import RemoteSyncCore
import SwiftUI
import TestScratch
import Testing
@testable import RemoteSync
// PeerClient 的内部构造器要 @testable 才用得上，换进请求替身
@testable import RemoteSyncCore

/// 连接方式（SPEC §5.5）：设置里选飞连要落盘，二维码、添加设备弹窗和状态点跟着方式走。
/// Tailscale 的读取、本机网卡和打招呼的客户端都换成定死的，不碰真机
@MainActor
@Suite struct ConnectionModeTests {
    /// 飞连方式下这台 Mac 的地址形状（2026-12-12 实测）
    private static let feilianAddresses = [
        InterfaceAddress(name: "utun5", address: "192.168.58.204"),
        InterfaceAddress(name: "en0", address: "172.28.96.235"),
    ]

    private nonisolated static func status() throws -> TailscaleStatus {
        try TailscaleStatus.parse(Data("""
        {"BackendState": "Running", "MagicDNSSuffix": "tail-net.ts.net", "Self": {"ID": "s", "HostName": "mac", "DNSName": "mac.tail-net.ts.net.", "OS": "macOS", "TailscaleIPs": ["100.119.43.15"]}, "Peer": {"pad": {"ID": "1", "HostName": "pad", "DNSName": "pad.tail-net.ts.net.", "OS": "android", "TailscaleIPs": ["100.64.1.8"], "Online": true, "CurAddr": "100.64.1.8:41641"}}}
        """.utf8))
    }

    private func makeModel() throws -> AppModel {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = TestScratch.make("RemoteSyncMode")
        let model = AppModel(paths: AppPaths(root: root))
        model.readTailscale = { try Self.status() }
        model.readLocalAddresses = { Self.feilianAddresses }
        return model
    }

    @Test func pickingFeilianPersistsToTheConfigFile() throws {
        let model = try makeModel()
        #expect(model.connectionMode == .tailscale)

        #expect(model.setConnectionMode(.feilian) == nil)
        #expect(model.config.config.connectionMode == .feilian)
        #expect(model.config.mode.current == .feilian)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: model.paths.configFile)) as? [String: Any])
        #expect(saved["connectionMode"] as? String == "feilian")

        #expect(model.setConnectionMode(.tailscale) == nil)
        #expect(model.connectionMode == .tailscale)
    }

    @Test func pairCodeInFeilianModeUsesTheAdvertisedAddress() throws {
        let model = try makeModel()
        #expect(model.setConnectionMode(.feilian) == nil)
        let code = try #require(model.pairCode)
        #expect(code.host == "192.168.58.204")
        #expect(code.port == model.config.config.port)

        // 一张私网地址都没有时没有二维码
        model.readLocalAddresses = { [] }
        #expect(model.pairCode == nil)
    }

    @Test func pairCodeInTailscaleModeIsWhatItWas() async throws {
        let model = try makeModel()
        await model.refreshTailscale()
        let code = try #require(model.pairCode)
        #expect(code.host == "100.119.43.15")
    }

    /// 每被调一次记一次数
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func hit() {
            lock.lock()
            count += 1
            lock.unlock()
        }

        var reads: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    /// 打招呼的请求替身：`192.168.` 开头的地址回得来，别的一律 503
    private final class LinkStub: URLProtocol, @unchecked Sendable {
        private static let ok = (200, [String: String](), Data(#"{"app":"remotesync","protocol":1,"deviceName":"对方","port":1}"#.utf8))
        private static let down = (503, [String: String](), Data())

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let reply = url.host?.hasPrefix("192.168.") == true ? Self.ok : Self.down
            let response = HTTPURLResponse(url: url, statusCode: reply.0, httpVersion: "HTTP/1.1", headerFields: reply.1)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.2)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func useLinkStub(_ model: AppModel) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LinkStub.self]
        let session = URLSession(configuration: configuration)
        model.announcer.client = { PeerClient(peer: $0, ownToken: { "own-token-0123456789-abcdefghij" }, session: session) }
    }

    /// 飞连方式下不跑 tailscale status（30 秒轮询和回到前台那一次都不跑），状态点看打招呼的上一轮（SPEC §5.5）
    @Test func presenceSkipsTailscaleReadsInFeilianModeAndFollowsTheGreetings() async throws {
        let model = try makeModel()
        let pad = try model.peers.upsert(Peer(name: "平板", host: "100.64.1.8", port: 57_290, token: Tokens.generate(), platform: "android"))
        let phone = try model.peers.upsert(Peer(name: "手机", host: "192.168.56.187", port: 57_290, token: Tokens.generate()))
        let asked = Counter()
        model.readTailscale = {
            asked.hit()
            return try Self.status()
        }
        useLinkStub(model)
        await model.refreshTailscale()
        #expect(model.presence(for: pad) == .online(direct: true))

        #expect(model.setConnectionMode(.feilian) == nil)
        await model.refreshTailscale()
        let afterSwitch = asked.reads
        await model.refreshLinks()
        #expect(asked.reads == afterSwitch)
        // 上一轮：私网地址的那台回得来，还记着 Tailscale 地址的那台回不来
        #expect(model.presence(for: phone) == .reachable)
        #expect(model.presence(for: pad) == .unreachable(lastSeen: nil))

        // 切回 Tailscale 方式以后照旧问 Tailscale
        #expect(model.setConnectionMode(.tailscale) == nil)
        await model.refreshTailscale()
        #expect(asked.reads > afterSwitch)
        #expect(model.presence(for: pad) == .online(direct: true))
        // Tailscale 的列表里没有这台设备：不显示点
        #expect(model.presence(for: phone) == .unknown)
    }

    @Test func theFeilianTextsOfTheAddPeerSheetSayWhatTheSpecSays() {
        #expect(AddPeerSheet.feilianUnavailable == "这台 Mac 现在没有可用于飞连的地址。请先连上飞连，或者连上一个局域网。")
        #expect(AddPeerSheet.feilianQrCaption == "在对方的 RemoteSync 里点「添加设备」，再点「扫码配对」。两台设备要先连上飞连。")
        #expect(AddPeerSheet.feilianPlaceholder == "或输入对方的 IP")
    }

    /// 空设备列表那句跟连接方式走（SPEC §5.5）
    @Test func theEmptyPeerListSentenceFollowsTheMode() {
        #expect(NoPeerView.emptySentence(.tailscale) == "添加一台 Tailscale 网络里的设备，就可以互发文字和文件。")
        #expect(NoPeerView.emptySentence(.feilian) == "添加一台连着飞连、或者在同一个局域网里的设备，就可以互发文字和文件。")
    }

    // MARK: - 离屏渲染

    private struct Picture {
        let pixels: [UInt8]
        let width: Int
        let height: Int

        func count(_ isKind: (Int, Int, Int) -> Bool) -> Int {
            var total = 0
            for i in stride(from: 0, to: pixels.count, by: 4) where isKind(Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2])) {
                total += 1
            }
            return total
        }

        /// 和另一张图在横向上 [from, to] 这一带里有多少个像素不一样
        func differingPixels(_ other: Picture, xFrom from: Double, to: Double) -> Int {
            let low = Int(Double(width) * from), high = Int(Double(width) * to)
            var total = 0
            for y in 0..<height {
                for x in low..<high where (0..<3).contains(where: { channel in
                    abs(Int(pixels[(y * width + x) * 4 + channel]) - Int(other.pixels[(y * width + x) * 4 + channel])) > 8
                }) {
                    total += 1
                }
            }
            return total
        }
    }

    private func render(_ view: some View, model: AppModel, name: String, until settled: () -> Bool = { true }) async throws -> Picture {
        let width: CGFloat = 520, height: CGFloat = 460
        let hosting = NSHostingView(rootView: view.environment(model).background(Color(nsColor: .windowBackgroundColor)))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let start = ContinuousClock.now
        while true {
            try await Task.sleep(for: .milliseconds(50))
            hosting.layoutSubtreeIfNeeded()
            let now = ContinuousClock.now
            if now >= start + .seconds(10) || (now >= start + .milliseconds(200) && settled()) { break }
        }
        let bounds = hosting.bounds
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: bounds))
        hosting.cacheDisplay(in: bounds, to: rep)
        if let dir = ProcessInfo.processInfo.environment["REMOTESYNC_RENDER_DIR"], !dir.isEmpty {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try #require(rep.representation(using: .png, properties: [:])).write(to: URL(filePath: dir).appending(path: name))
        }
        let image = try #require(rep.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        drawn?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Picture(pixels: pixels, width: image.width, height: image.height)
    }

    /// 深色外观下整张图都是深色，数不出「黑」；二维码的白底卡片是图里唯一的大块白色
    private static let isNearWhite: @Sendable (Int, Int, Int) -> Bool = { r, g, b in r > 240 && g > 240 && b > 240 }

    /// 飞连方式下二维码直接展开，画的是飞连分给这台 Mac 的地址
    @Test func theAddPeerSheetInFeilianModeExpandsTheQrDirectly() async throws {
        let model = try makeModel()
        #expect(model.setConnectionMode(.feilian) == nil)
        let picture = try await render(
            AddPeerSheet(defaultPort: model.config.config.port), model: model, name: "addpeer-feilian.png",
            until: { model.pairCode != nil }
        )
        #expect(picture.count(Self.isNearWhite) > 20_000)
    }

    @Test func withoutAnAddressThereIsNoQrToDraw() async throws {
        let model = try makeModel()
        #expect(model.setConnectionMode(.feilian) == nil)
        model.readLocalAddresses = { [] }
        let picture = try await render(
            AddPeerSheet(defaultPort: model.config.config.port), model: model, name: "addpeer-feilian-no-address.png"
        )
        #expect(model.pairCode == nil)
        // 只剩文字说明，没有二维码的白底卡片
        #expect(picture.count(Self.isNearWhite) < 4_000)
    }

    /// 侧栏设备行行尾画得出渠道图标（SPEC §5.5）。地址文字都在行的左边，
    /// 和不带渠道的那一行比，行尾那一带里多出来的像素就是它
    @Test func theSidebarRowDrawsTheChannelIconAtItsEnd() async throws {
        let model = try makeModel()
        #expect(model.setConnectionMode(.feilian) == nil)
        let onFeilian = Peer(name: "手机", host: "192.168.56.187", port: 57_290, token: Tokens.generate())
        let elsewhere = Peer(name: "手机", host: "203.0.113.9", port: 57_290, token: Tokens.generate())
        func row(_ peer: Peer) -> some View {
            SidebarRow(peer: peer, preview: nil, presence: .unknown, mode: .feilian)
                .frame(width: 300)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        let withIcon = try await render(row(onFeilian), model: model, name: "sidebar-row-feilian.png")
        let without = try await render(row(elsewhere), model: model, name: "sidebar-row-no-channel.png")
        #expect(withIcon.differingPixels(without, xFrom: 0.5, to: 0.62) > 20)
    }
}
