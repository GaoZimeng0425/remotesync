import Foundation
import Testing
@testable import RemoteSyncCore

/// 两台设备互相报的地址（SPEC §3.1、§3.3）。和 Android 的 PeerAddressesTest 是同一组用例
@MainActor
@Suite struct PeerAddressesTests {
    private static let token = "peer-token-0123456789-abcdefghij"

    private func store(host: String, addresses: [String]? = nil) throws -> (PeerStore, Peer, URL) {
        let url = makeTempDirectory().appending(path: "peers.json")
        let store = PeerStore(fileURL: url)
        let peer = try store.upsert(Peer(name: "平板", host: host, port: 1, token: Self.token, addresses: addresses))
        return (store, peer, url)
    }

    private func remote(_ address: String, reporting: [String]?) -> RemoteHost {
        RemoteHost(address: address, senderToken: Self.token, reportedAddresses: reporting)
    }

    @Test func onlyAddressesOfTheThreeNetworksAreAccepted() {
        let raw = ["100.64.1.8", " 192.168.1.8 ", "::ffff:192.168.1.8", "8.8.8.8", "127.0.0.1", "::1", "example.com", "", "fd7a:115c:a1e0::8"]
        #expect(PeerAddresses.accepted(raw) == ["100.64.1.8", "192.168.1.8", "fd7a:115c:a1e0::8"])
        #expect(PeerAddresses.accepted((1 ... 20).map { "10.0.0.\($0)" }).count == 8)
    }

    @Test func candidatesPutOneTailscaleAddressFirst() {
        let addresses = ["192.168.1.8", "100.64.1.8", "10.8.0.8", "fd7a:115c:a1e0::8"]
        #expect(PeerAddresses.candidates(host: "192.168.1.8", addresses: addresses) == ["100.64.1.8", "192.168.1.8", "10.8.0.8"])
        #expect(PeerAddresses.candidates(host: "pad.tail1.ts.net", addresses: ["100.64.1.8"]) == ["pad.tail1.ts.net"])
        #expect(PeerAddresses.candidates(host: "100.64.1.8", addresses: nil) == ["100.64.1.8"])
    }

    /// 对方带着全部地址来，这边的记录换成新的，重启后还在
    @Test func aReportReplacesTheRecordedAddresses() throws {
        let (store, peer, url) = try store(host: "192.168.1.8", addresses: ["192.168.1.8"])
        let known = try store.peer(from: remote("::ffff:10.8.0.9", reporting: ["100.64.1.8", "10.8.0.9"]))
        #expect(known.id == peer.id)
        #expect(known.addresses == ["100.64.1.8", "10.8.0.9"])
        #expect(known.host == "10.8.0.9")
        #expect(PeerStore(fileURL: url).peers == [known])
    }

    @Test func aNameIsKeptAndAMissingSourceIsAdded() throws {
        let (store, _, _) = try store(host: "pad.tail1.ts.net", addresses: ["100.64.1.8"])
        let known = try store.peer(from: remote("10.8.0.9", reporting: ["100.64.1.8", "8.8.8.8"]))
        #expect(known.host == "pad.tail1.ts.net")
        #expect(known.addresses == ["100.64.1.8", "10.8.0.9"])
    }

    /// 旧版本不报地址，照旧跟着来源走
    @Test func anOldVersionIsFollowedByItsSource() throws {
        let (store, _, _) = try store(host: "192.168.1.8", addresses: ["192.168.1.8"])
        let known = try store.peer(from: remote("192.168.1.9", reporting: nil))
        #expect(known.host == "192.168.1.9")
        #expect(known.addresses == ["192.168.1.9"])
    }

    /// 两个局域网里会有同一个私网地址，不能把两台设备并成一台；Tailscale 的地址是唯一的，照旧合并
    @Test func aSharedPrivateAddressDoesNotMergeTwoDevices() throws {
        let (store, _, _) = try store(host: "100.64.1.8", addresses: ["100.64.1.8", "192.168.1.8"])
        try store.upsert(Peer(name: "手机", host: "100.64.1.9", port: 1, token: "phone-token-0123456789-abcdefgh", addresses: ["100.64.1.9", "192.168.1.8"]))
        #expect(store.peers.count == 2)
        try store.upsert(Peer(name: "平板", host: "192.168.1.8", port: 1, token: "new-token-0123456789-abcdefghij", addresses: ["192.168.1.8", "100.64.1.8"]))
        #expect(store.peers.count == 2)
    }

    /// 整条路走一遍：请求头进来，记录换掉，应答里带着这边的地址
    @Test func infoLearnsFromTheHeaderAndAnswersWithOwnAddresses() async throws {
        let h = try Harness()
        try h.registerPeer(host: "192.168.1.8", token: Self.token)
        h.service.ownAddresses = { ["100.64.0.1", "192.168.1.5"] }
        let request = HTTPRequest(method: "GET", path: "/v1/info", headers: [
            "authorization": "Bearer \(h.config.config.token)", "x-remotesync-from": Self.token,
            "x-remotesync-addresses": "100.64.1.8, 192.168.1.8",
        ], remoteHost: "192.168.1.8")
        let response = await h.service.routes.handle(request)
        #expect(response.status == 200)
        #expect(try Wire.decode(InfoResponse.self, from: response.body).addresses == ["100.64.0.1", "192.168.1.5"])
        #expect(h.peers.peers.first?.addresses == ["100.64.1.8", "192.168.1.8"])
    }

    /// 旧版本的消息里没有 addresses，照常解得出来；没有地址时也不写这个键
    @Test func messagesWithoutAddressesStillDecode() throws {
        let info = try Wire.decode(InfoResponse.self, from: Data(#"{"app":"remotesync","protocol":1,"deviceName":"平板","port":57290}"#.utf8))
        #expect(info.addresses == nil)
        let request = try Wire.decode(PairRequest.self, from: Data(#"{"deviceName":"平板","port":57290,"token":"t"}"#.utf8))
        #expect(request.addresses == nil)
        #expect(!String(decoding: try Wire.encode(request), as: UTF8.self).contains("addresses"))
    }
}
