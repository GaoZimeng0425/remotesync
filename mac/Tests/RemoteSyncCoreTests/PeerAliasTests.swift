import Foundation
import Testing
@testable import RemoteSyncCore

/// 别名的显示规则（SPEC §5.5「设备改名」）：有别名显示别名，没有显示对方报的名字
@Suite struct PeerAliasTests {
    private func peer(alias: String?) -> Peer {
        Peer(name: "麦Book", host: "100.64.1.8", port: 57_290, token: "peer-token-0123456789-abcdefghij", alias: alias)
    }

    @Test func withoutAliasShowsTheReportedName() {
        let peer = peer(alias: nil)
        #expect(peer.displayName == "麦Book")
    }

    @Test func aliasShowsInsteadOfTheReportedName() {
        #expect(PeerAlias.normalize("平板") == "平板")
        let peer = peer(alias: PeerAlias.normalize("平板"))
        #expect(peer.displayName == "平板")
    }

    @Test func aliasIsTrimmedOfSurroundingWhitespace() {
        #expect(PeerAlias.normalize("  平板  ") == "平板")
        let peer = peer(alias: PeerAlias.normalize("  平板  "))
        #expect(peer.displayName == "平板")
    }

    @Test func whitespaceOnlyInputIsNoAlias() {
        #expect(PeerAlias.normalize("   ") == nil)
        let peer = peer(alias: PeerAlias.normalize("   "))
        #expect(peer.displayName == "麦Book")
    }

    @Test func emptyInputIsNoAlias() {
        #expect(PeerAlias.normalize("") == nil)
        let peer = peer(alias: PeerAlias.normalize(""))
        #expect(peer.displayName == "麦Book")
    }

    @Test func trailingNewlineIsTrimmedLikeOnAndroid() {
        #expect(PeerAlias.normalize("平板\n") == "平板")
        let peer = peer(alias: PeerAlias.normalize("平板\n"))
        #expect(peer.displayName == "平板")
    }
}

/// 别名落在 peers.json 里的规则：旧文件解得出来，重新配对和落盘都不动它
@MainActor
@Suite struct PeerStoreAliasTests {
    private func makeStore() throws -> (store: PeerStore, file: URL) {
        let file = makeTempDirectory().appending(path: "peers.json")
        let store = PeerStore(fileURL: file)
        return (store, file)
    }

    private func savedPeers(from file: URL) throws -> [[String: Any]] {
        let data = try Data(contentsOf: file)
        let array = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return array
    }

    @Test func oldFileWithoutAliasKeyDecodesWithNilAlias() throws {
        let file = makeTempDirectory().appending(path: "peers.json")
        let json = """
        [{"createdAt": 1700000000000, "host": "100.64.1.8", "id": "\(UUID().uuidString)", "name": "麦Book", "port": 57290, "token": "peer-token-0123456789-abcdefghij"}]
        """
        try Data(json.utf8).write(to: file)

        let store = PeerStore(fileURL: file)
        let peer = try #require(store.peers.first)
        #expect(peer.alias == nil)
        #expect(peer.displayName == peer.name)
    }

    @Test func rePairingOnTheSameAddressKeepsTheAlias() throws {
        let (store, _) = try makeStore()
        let paired = try store.upsert(Peer(name: "麦Book", host: "100.64.1.8", port: 57_290, token: "token-old"))
        try store.rename(id: paired.id, alias: "平板")

        let rePaired = try store.upsert(Peer(name: "麦Book Pro", host: "100.64.1.8", port: 57_290, token: "token-new"))
        #expect(rePaired.id == paired.id)
        #expect(rePaired.name == "麦Book Pro")
        #expect(rePaired.alias == "平板")
        #expect(rePaired.displayName == "平板")
    }

    @Test func renameSurvivesReopeningAndNilClearsIt() throws {
        let (store, file) = try makeStore()
        let paired = try store.upsert(Peer(name: "麦Book", host: "100.64.1.8", port: 57_290, token: "peer-token-0123456789-abcdefghij"))

        try store.rename(id: paired.id, alias: "平板")
        let reopened = PeerStore(fileURL: file)
        #expect(reopened.peer(id: paired.id)?.alias == "平板")
        #expect(reopened.peer(id: paired.id)?.displayName == "平板")

        try reopened.rename(id: paired.id, alias: nil)
        #expect(reopened.peer(id: paired.id)?.alias == nil)
        #expect(reopened.peer(id: paired.id)?.displayName == "麦Book")
        #expect(PeerStore(fileURL: file).peer(id: paired.id)?.alias == nil)
    }

    @Test func renamingAnUnknownIDChangesNothing() throws {
        let (store, file) = try makeStore()
        let paired = try store.upsert(Peer(name: "麦Book", host: "100.64.1.8", port: 57_290, token: "peer-token-0123456789-abcdefghij"))

        try store.rename(id: UUID(), alias: "平板")
        #expect(store.peers == [paired])
        #expect(PeerStore(fileURL: file).peers == [paired])
    }

    @Test func unwritableFileLeavesTheStoredNameAlone() throws {
        let (store, file) = try makeStore()
        let paired = try store.upsert(Peer(name: "麦Book", host: "100.64.1.8", port: 57_290, token: "peer-token-0123456789-abcdefghij"))
        try store.rename(id: paired.id, alias: "平板")

        // 把 peers.json 换成一个目录，写盘必失败
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)

        #expect(throws: (any Error).self) {
            try store.rename(id: paired.id, alias: "手机")
        }
        #expect(store.peer(id: paired.id)?.alias == "平板")
        #expect(store.peer(id: paired.id)?.displayName == "平板")
    }
}
