import AppKit
import RemoteSyncCore
import SwiftUI
import TestScratch
import Testing
@testable import RemoteSync

/// 连接方式（SPEC §5.5）：设置里选飞连要落盘，二维码、添加设备弹窗和状态点跟着方式走。
/// Tailscale 的读取和本机网卡都换成定死的，不碰真机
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

    /// 飞连方式下不跑 tailscale status（连 30 秒轮询和回到前台那一次也不跑），侧栏的点一律不显示
    @Test func presenceSkipsTailscaleReadsInFeilianMode() async throws {
        let model = try makeModel()
        let peer = try model.peers.upsert(Peer(name: "平板", host: "100.64.1.8", port: 57_290, token: Tokens.generate(), platform: "android"))
        let asked = Counter()
        model.readTailscale = {
            asked.hit()
            return try Self.status()
        }
        await model.refreshTailscale()
        #expect(model.presence(for: peer) == .online(direct: true))

        #expect(model.setConnectionMode(.feilian) == nil)
        await model.refreshTailscale()
        let afterSwitch = asked.reads
        await model.refreshTailscale()
        #expect(asked.reads == afterSwitch)
        #expect(model.presence(for: peer) == .unknown)

        // 切回 Tailscale 方式以后照旧
        #expect(model.setConnectionMode(.tailscale) == nil)
        await model.refreshTailscale()
        #expect(asked.reads > afterSwitch)
        #expect(model.presence(for: peer) == .online(direct: true))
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

        func count(_ isKind: (Int, Int, Int) -> Bool) -> Int {
            var total = 0
            for i in stride(from: 0, to: pixels.count, by: 4) where isKind(Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2])) {
                total += 1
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
        return Picture(pixels: pixels)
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
}
