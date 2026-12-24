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

    /// 旧版本存过 connectionMode，值写成什么都忽略，令牌不能跟着换掉
    @Test(arguments: [#""feilian""#, #""banana""#, "5", "null"])
    func aLeftoverConnectionModeIsIgnoredAndTheTokenKept(value: String) throws {
        let url = makeTempDirectory().appending(path: "config.json")
        let json = #"{"deviceName":"麦Book","port":57290,"token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","connectionMode":\#(value)}"#
        try Data(json.utf8).write(to: url)
        let store = ConfigStore(fileURL: url, fallbackDeviceName: "别的名字")
        #expect(store.config.deviceName == "麦Book")
        #expect(store.config.token == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    }
}
