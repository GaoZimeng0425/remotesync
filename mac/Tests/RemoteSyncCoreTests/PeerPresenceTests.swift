import Foundation
import Testing
@testable import RemoteSyncCore

/// 状态点背后的判断（SPEC §5.5「设备的在线状态」）：CurAddr 有值才算直连，本机的 Tailscale 说不上来的就不下结论
struct PeerPresenceTests {
    private static let selfJSON =
        "{\"ID\": \"s\", \"HostName\": \"mac\", \"DNSName\": \"mac.tail-net.ts.net.\", \"OS\": \"macOS\", \"TailscaleIPs\": [\"100.64.0.1\"], \"Online\": true}"

    /// 拼一份 `tailscale status --json` 的输出。peer 是空串时列表里没有对端
    private static func parse(_ backendState: String?, _ peer: String) throws -> TailscaleStatus {
        let state = backendState.map { "\"BackendState\": \"\($0)\"," } ?? ""
        let peers = peer.isEmpty ? "{}" : "{\"pad\": \(peer)}"
        let text = """
        {
          \(state)
          "MagicDNSSuffix": "tail-net.ts.net",
          "Self": \(selfJSON),
          "Peer": \(peers)
        }
        """
        return try TailscaleStatus.parse(Data(text.utf8))
    }

    private static func peerJSON(online: Bool, curAddr: String?, lastSeen: String? = nil) -> String {
        var json =
            "{\"ID\": \"1\", \"HostName\": \"pad\", \"DNSName\": \"pad.tail-net.ts.net.\", \"OS\": \"android\", "
            + "\"TailscaleIPs\": [\"100.64.1.8\"], \"Online\": \(online)"
        if let lastSeen { json += ", \"LastSeen\": \"\(lastSeen)\"" }
        if let curAddr { json += ", \"CurAddr\": \"\(curAddr)\"" }
        return json + "}"
    }

    @Test func parseCarriesCurAddr() throws {
        let direct = """
        {
          "BackendState": "Running",
          "MagicDNSSuffix": "tail-net.ts.net",
          "Self": {"ID": "s", "HostName": "mac", "DNSName": "mac.tail-net.ts.net.", "OS": "macOS", "TailscaleIPs": ["100.64.0.1"], "Online": true},
          "Peer": {"pad": {"ID": "1", "HostName": "pad", "DNSName": "pad.tail-net.ts.net.", "OS": "android", "TailscaleIPs": ["100.64.1.8"], "Online": true, "CurAddr": "100.64.1.8:41641"}}
        }
        """
        let relay = """
        {
          "BackendState": "Running",
          "MagicDNSSuffix": "tail-net.ts.net",
          "Self": {"ID": "s", "HostName": "mac", "DNSName": "mac.tail-net.ts.net.", "OS": "macOS", "TailscaleIPs": ["100.64.0.1"], "Online": true},
          "Peer": {"pad": {"ID": "1", "HostName": "pad", "DNSName": "pad.tail-net.ts.net.", "OS": "android", "TailscaleIPs": ["100.64.1.8"], "Online": true, "CurAddr": ""}}
        }
        """
        let withoutKey = """
        {
          "BackendState": "Running",
          "MagicDNSSuffix": "tail-net.ts.net",
          "Self": {"ID": "s", "HostName": "mac", "DNSName": "mac.tail-net.ts.net.", "OS": "macOS", "TailscaleIPs": ["100.64.0.1"], "Online": true},
          "Peer": {"pad": {"ID": "1", "HostName": "pad", "DNSName": "pad.tail-net.ts.net.", "OS": "android", "TailscaleIPs": ["100.64.1.8"], "Online": true}}
        }
        """
        #expect(try TailscaleStatus.parse(Data(direct.utf8)).peers.first?.curAddr == "100.64.1.8:41641")
        #expect(try TailscaleStatus.parse(Data(relay.utf8)).peers.first?.curAddr == "")
        #expect(try TailscaleStatus.parse(Data(withoutKey.utf8)).peers.first?.curAddr == "")
    }

    @Test func presenceFollowsBackendStateThePeerListAndCurAddr() throws {
        let lastSeenRaw = "2026-12-10T08:30:00Z"
        let lastSeen = try #require(ISO8601DateFormatter().date(from: lastSeenRaw))
        let onlineDirect = Self.peerJSON(online: true, curAddr: "100.64.1.8:41641")
        let onlineRelay = Self.peerJSON(online: true, curAddr: "")
        let offlineSeen = Self.peerJSON(online: false, curAddr: "", lastSeen: lastSeenRaw)
        let offlineZero = Self.peerJSON(online: false, curAddr: "", lastSeen: "0001-01-01T00:00:00Z")
        let host = "pad.tail-net.ts.net."

        #expect(try Self.parse("Running", onlineDirect).presence(forHost: host, addresses: nil) == .online(direct: true))
        #expect(try Self.parse("Running", onlineRelay).presence(forHost: host, addresses: nil) == .online(direct: false))
        #expect(try Self.parse("Running", offlineSeen).presence(forHost: host, addresses: nil) == .offline(lastSeen: lastSeen))
        #expect(try Self.parse("Running", offlineZero).presence(forHost: host, addresses: nil) == .offline(lastSeen: nil))
        #expect(try Self.parse("Running", onlineDirect).presence(forHost: "mini.tail-net.ts.net", addresses: nil) == .unknown)
        #expect(try Self.parse("Running", onlineDirect).presence(forHost: "mini.tail-net.ts.net", addresses: ["100.64.1.8"]) == .online(direct: true))
        #expect(try Self.parse("NeedsLogin", onlineDirect).presence(forHost: host, addresses: nil) == .unknown)
        #expect(try Self.parse("Stopped", onlineDirect).presence(forHost: host, addresses: nil) == .unknown)
        #expect(try Self.parse(nil, onlineDirect).presence(forHost: host, addresses: nil) == .online(direct: true))
    }

    @Test func descriptions() {
        #expect(PeerPresence.online(direct: true).description == "在线，直连")
        #expect(PeerPresence.online(direct: false).description == "在线，走中继")
        #expect(PeerPresence.offline(lastSeen: nil).description == "不在线")
        let seen = PeerPresence.offline(lastSeen: Date.now.addingTimeInterval(-5 * 60))
        #expect(seen.description.hasPrefix("不在线，最近一次在线是"))
        #expect(PeerPresence.unknown.description == "")
        #expect(PeerPresence.reachable.description == "在线")
        #expect(PeerPresence.unreachable(lastSeen: nil).description == "连不上")
        let reachedOnce = PeerPresence.unreachable(lastSeen: Date.now.addingTimeInterval(-5 * 60))
        #expect(reachedOnce.description.hasPrefix("连不上，最近一次在线是"))
    }

    @Test func isOnlineSeparatesOnlineOfflineAndUnknown() {
        #expect(PeerPresence.online(direct: true).isOnline == true)
        #expect(PeerPresence.online(direct: false).isOnline == true)
        #expect(PeerPresence.offline(lastSeen: nil).isOnline == false)
        #expect(PeerPresence.offline(lastSeen: .now).isOnline == false)
        #expect(PeerPresence.unknown.isOnline == nil)
        #expect(PeerPresence.reachable.isOnline == true)
        #expect(PeerPresence.unreachable(lastSeen: nil).isOnline == false)
    }
}
