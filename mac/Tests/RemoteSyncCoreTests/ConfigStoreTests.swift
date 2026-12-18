import Foundation
import Testing
@testable import RemoteSyncCore

@MainActor
@Suite struct ConfigStoreTests {
    @Test func firstLaunchPersistsTokenSoItSurvivesRestart() throws {
        let url = makeTempDirectory().appending(path: "config.json")
        let first = ConfigStore(fileURL: url, fallbackDeviceName: "我的 Mac")
        let second = ConfigStore(fileURL: url, fallbackDeviceName: "另一个名字")
        #expect(second.config == first.config)
        #expect(second.config.deviceName == "我的 Mac")
    }

    @Test func dataDirectoryOverrideTakesPrecedence() throws {
        let support = URL(filePath: "/Users/example/Library/Application Support", directoryHint: .isDirectory)
        #expect(AppPaths.resolve(applicationSupport: support, override: "/tmp/verify").root.path == "/tmp/verify")
        #expect(AppPaths.resolve(applicationSupport: support, override: "").root.path == "/Users/example/Library/Application Support/RemoteSync")
        #expect(AppPaths.resolve(applicationSupport: support, override: nil).messagesFile.path == "/Users/example/Library/Application Support/RemoteSync/messages.json")
    }

    @Test func bearerSnapshotFollowsTokenChanges() throws {
        let store = ConfigStore(fileURL: makeTempDirectory().appending(path: "config.json"), fallbackDeviceName: "我的 Mac")
        let before = store.config.token
        #expect(store.bearer.accepts(before))
        try store.regenerateToken()
        #expect(!store.bearer.accepts(before))
        #expect(store.bearer.accepts(store.config.token))
        #expect(!store.bearer.accepts(nil))
    }

    @Test func corruptPeersFileIsSetAside() throws {
        let url = makeTempDirectory().appending(path: "peers.json")
        try Data("[{oops".utf8).write(to: url)
        #expect(PeerStore(fileURL: url).peers.isEmpty)
        let backups = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("peers.json.corrupt-") }
        #expect(backups.count == 1)
    }

    @Test func corruptConfigIsReplacedWithAFreshOne() throws {
        let url = makeTempDirectory().appending(path: "config.json")
        try Data("{ 坏文件".utf8).write(to: url)
        let store = ConfigStore(fileURL: url, fallbackDeviceName: "我的 Mac")
        #expect(Tokens.looksValid(store.config.token))
        #expect(ConfigStore(fileURL: url, fallbackDeviceName: "x").config == store.config)
    }

    /// 守「老配置不会被当成损坏」：没有 enterToSend 键的旧 config.json 必须原样解出来，令牌不动
    @Test func legacyThreeKeyConfigKeepsItsToken() throws {
        let url = makeTempDirectory().appending(path: "config.json")
        let json = #"{"deviceName":"麦Book","port":57290,"token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"#
        try Data(json.utf8).write(to: url)
        let store = ConfigStore(fileURL: url, fallbackDeviceName: "别的名字")
        #expect(store.config.enterToSend)
        #expect(store.config.token == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        #expect(store.bearer.accepts("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        let readBack = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(readBack == json)
    }

    /// 老配置没有 connectionMode 键：解出来是 tailscale，令牌不动，快照也跟着是 tailscale
    @Test func legacyConfigWithoutConnectionModeDecodesAsTailscaleAndKeepsItsToken() throws {
        let url = makeTempDirectory().appending(path: "config.json")
        let json = #"{"deviceName":"麦Book","port":57290,"token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"#
        try Data(json.utf8).write(to: url)
        let store = ConfigStore(fileURL: url, fallbackDeviceName: "别的名字")
        #expect(store.config.connectionMode == .tailscale)
        #expect(store.mode.current == .tailscale)
        #expect(store.config.token == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    }

    /// 准入在事件循环线程上读快照：换设置要立刻跟过去，不用重启接收服务
    @Test func modeSnapshotFollowsConfigChanges() throws {
        let store = ConfigStore(fileURL: makeTempDirectory().appending(path: "config.json"), fallbackDeviceName: "我的 Mac")
        #expect(store.mode.current == .tailscale)
        try store.update { $0.connectionMode = .feilian }
        #expect(store.mode.current == .feilian)
        try store.update { $0.connectionMode = .tailscale }
        #expect(store.mode.current == .tailscale)
    }
}

@MainActor
@Suite struct LocalConfigCodingTests {
    private static let legacyJSON = Data(
        #"{"deviceName":"麦Book","port":57290,"token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"#.utf8
    )

    @Test func connectionModeDefaultsToTailscaleAndSurvivesACodingRoundTrip() throws {
        let config = try JSONDecoder().decode(LocalConfig.self, from: Self.legacyJSON)
        #expect(config.connectionMode == .tailscale)
        var mine = LocalConfig(deviceName: "麦Book")
        mine.connectionMode = .feilian
        let data = try JSONEncoder().encode(mine)
        let decoded = try JSONDecoder().decode(LocalConfig.self, from: data)
        #expect(decoded.connectionMode == .feilian)
        let object = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
        #expect(object?["connectionMode"] as? String == "feilian")
    }

    /// 不认识的原始值按 tailscale，不能让整份配置解不出来、把令牌换掉
    @Test func anUnknownConnectionModeRawValueFallsBackToTailscale() throws {
        let json = Data(#"{"deviceName":"麦Book","port":57290,"token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","connectionMode":"banana"}"#.utf8)
        let config = try JSONDecoder().decode(LocalConfig.self, from: json)
        #expect(config.connectionMode == .tailscale)
        #expect(config.token == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    }

    /// 键在但值不是字符串（写成了数字）也一样：按 tailscale，令牌不动
    @Test func aNonStringConnectionModeValueFallsBackToTailscale() throws {
        let json = Data(#"{"deviceName":"麦Book","port":57290,"token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","connectionMode":5}"#.utf8)
        let config = try JSONDecoder().decode(LocalConfig.self, from: json)
        #expect(config.connectionMode == .tailscale)
        #expect(config.token == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        #expect(config.port == 57_290)
    }
}
