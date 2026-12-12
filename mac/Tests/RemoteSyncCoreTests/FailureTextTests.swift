import Foundation
import Testing
@testable import RemoteSyncCore

/// 连接没走通时说什么。能确切分清的才说，分不清的不猜
@MainActor
struct FailureTextTests {
    private static let generic = "无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线"
    private static let mac = TailscaleDevice(
        key: "nABC", hostName: "这台 Mac", dnsName: "mac.tail31b91.ts.net.", os: "macOS",
        addresses: ["100.119.43.15"], online: true, isSelf: true
    )
    private static let pad = TailscaleDevice(
        key: "nDEF", hostName: "Xiaomi Pad", dnsName: "xiaomi-pad-9-pro-max.tail31b91.ts.net.", os: "android",
        addresses: ["100.109.120.118"], online: false, isSelf: false,
        lastSeen: Date.now.addingTimeInterval(-3 * 86_400 - 600)
    )

    private static func status(_ backend: String?, peers: [TailscaleDevice] = [pad]) -> TailscaleStatus {
        TailscaleStatus(selfDevice: mac, peers: peers, magicDNSSuffix: "tail31b91.ts.net", backendState: backend)
    }

    private static func device(address: String, online: Bool, lastSeen: Date? = nil) -> TailscaleDevice {
        TailscaleDevice(
            key: "nXYZ", hostName: "对方", dnsName: nil, os: "android",
            addresses: [address], online: online, isSelf: false, lastSeen: lastSeen
        )
    }

    private let refused = URLError(.cannotConnectToHost)

    @Test func namesThisDeviceWhenItsTailscaleIsNotConnected() {
        #expect(
            FailureText.describe(refused, host: "100.109.120.118", status: Self.status("Stopped"))
                == "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试"
        )
        #expect(
            FailureText.describe(refused, host: "100.109.120.118", status: Self.status("NeedsLogin"))
                == "这台设备的 Tailscale 需要重新登录。在菜单栏的 Tailscale 里登录后重试"
        )
    }

    @Test func saysThePeerIsOfflineOnlyWhenTailscaleSaysSo() {
        let said = "对方设备在 Tailscale 上不在线，最近一次在线是 3 天前。请在对方设备打开 Tailscale 后重试"
        #expect(FailureText.describe(refused, host: "xiaomi-pad-9-pro-max.tail31b91.ts.net.", status: Self.status("Running")) == said)
        #expect(FailureText.describe(refused, host: "100.109.120.118", status: Self.status("Running")) == said)

        // 对端在线、本机不认识这台设备、旧版本的输出里没有状态：都不下结论
        let online = Self.status("Running", peers: [Self.device(address: "100.109.120.118", online: true)])
        #expect(FailureText.describe(refused, host: "100.109.120.118", status: online) == Self.generic)
        #expect(FailureText.describe(refused, host: "10.0.0.9", status: Self.status("Running")) == Self.generic)
        #expect(FailureText.describe(refused, host: "10.0.0.9", status: Self.status(nil)) == Self.generic)

        // 读不出最近一次在线的时刻就不说
        let unseen = Self.status("Running", peers: [Self.device(address: "10.0.0.9", online: false)])
        #expect(
            FailureText.describe(refused, host: "10.0.0.9", status: unseen)
                == "对方设备在 Tailscale 上不在线。请在对方设备打开 Tailscale 后重试"
        )
    }

    @Test func roundsHowLongAgoThePeerWasLastSeen() {
        func said(_ secondsAgo: TimeInterval) -> String {
            let status = Self.status("Running", peers: [Self.device(address: "10.0.0.9", online: false, lastSeen: Date.now.addingTimeInterval(-secondsAgo))])
            return FailureText.describe(refused, host: "10.0.0.9", status: status)
        }
        #expect(said(30) == "对方设备在 Tailscale 上不在线，最近一次在线是刚刚。请在对方设备打开 Tailscale 后重试")
        #expect(said(5 * 60 + 20) == "对方设备在 Tailscale 上不在线，最近一次在线是 5 分钟前。请在对方设备打开 Tailscale 后重试")
        #expect(said(2 * 3_600 + 1_500) == "对方设备在 Tailscale 上不在线，最近一次在线是 2 小时前。请在对方设备打开 Tailscale 后重试")
        #expect(said(50 * 3_600) == "对方设备在 Tailscale 上不在线，最近一次在线是 2 天前。请在对方设备打开 Tailscale 后重试")
    }

    @Test func saysWhenTheNameCannotBeResolved() {
        let lookup = URLError(.cannotFindHost)
        #expect(
            FailureText.describe(lookup, host: "pad.tail31b91.ts.net.", status: nil)
                == "解析不了对方的名字「pad.tail31b91.ts.net.」。请确认这台设备的 Tailscale 已连接，再检查地址有没有填对"
        )
        #expect(
            FailureText.describe(lookup, host: nil, status: nil)
                == "解析不了对方的名字。请确认这台设备的 Tailscale 已连接，再检查地址有没有填对"
        )
        #expect(FailureText.describe(URLError(.timedOut), host: "100.1.2.3", status: nil) == Self.generic)
    }

    @Test func asksTailscaleOnlyForConnectionTrouble() {
        #expect(FailureText.isConnectionTrouble(URLError(.timedOut)))
        #expect(FailureText.isConnectionTrouble(URLError(.cannotFindHost)))
        #expect(!FailureText.isConnectionTrouble(SendFailure.rejected(status: 401, code: "unauthorized", message: nil)))
        #expect(!FailureText.isConnectionTrouble(SenderError.unknownPeer))
        // 对方明确拒绝的失败，本机的 Tailscale 状态不改变说法
        let expired = SendFailure.rejected(status: 401, code: "unauthorized", message: nil)
        #expect(FailureText.describe(expired, host: "100.109.120.118", status: Self.status("Stopped")) == "配对已失效，请重新配对")
    }

    /** 端口 1 上没人听，连接被拒。发送端要先问 Tailscale，再决定怎么说 */
    @Test func senderAsksTailscaleWhenTheConnectionFails() async throws {
        let host = try Harness()
        let peer = Peer(name: "平板", host: "127.0.0.1", port: 1, token: "peer-token-0123456789-abcdefghij")
        try host.peers.upsert(peer)
        let asked = Box(0)
        let offline = Self.status("Running", peers: [Self.device(address: "127.0.0.1", online: false)])
        let sender = Sender(peers: host.peers, messages: host.messages, tailscale: {
            asked.value += 1
            return offline
        })

        let id = try #require(try sender.sendText("在吗", to: peer.id))
        #expect(await sender.outcome(of: id) == .failed(reason: "对方设备在 Tailscale 上不在线。请在对方设备打开 Tailscale 后重试"))
        #expect(asked.value == 1)

        let plain = Sender(peers: host.peers, messages: host.messages, tailscale: { nil })
        let again = try #require(try plain.sendText("还在吗", to: peer.id))
        #expect(await plain.outcome(of: again) == .failed(reason: Self.generic))
    }
}

/// 飞连方式下能确切分清的只剩两种（SPEC §5.1）：本机一张私网地址都没有、对方的名字解析不了。
/// 其余照旧说「无法连接到对方设备…」，网络名跟方式走，不问 tailscale status
@MainActor
@Suite struct FeilianFailureTextTests {
    private static let notConnected = "这台设备没有连上飞连。请先连上飞连再重试"
    private static let unreachable = "无法连接到对方设备，请确认对方已打开 RemoteSync 且飞连在线"

    private let refused = URLError(.cannotConnectToHost)
    private let timedOut = URLError(.timedOut)
    private let lookup = URLError(.cannotFindHost)
    private let addresses = [InterfaceAddress(name: "utun5", address: "192.168.58.204")]

    @Test func noPrivateAddressMeansFeilianIsNotConnected() {
        #expect(FailureText.describe(refused, host: "192.168.58.151", status: nil, mode: .feilian, hasPrivateAddress: false) == Self.notConnected)
        #expect(FailureText.describe(timedOut, host: "192.168.58.151", status: nil, mode: .feilian, hasPrivateAddress: false) == Self.notConnected)
    }

    @Test func withAPrivateAddressTheNetworkNameFollowsTheMode() {
        #expect(FailureText.describe(timedOut, host: "192.168.58.151", status: nil, mode: .feilian, hasPrivateAddress: true) == Self.unreachable)
        #expect(FailureText.describe(refused, host: nil, status: nil, mode: .feilian, hasPrivateAddress: true) == Self.unreachable)
    }

    @Test func aNameThatCannotBeResolvedMentionsFeilian() {
        #expect(
            FailureText.describe(lookup, host: "pad.example.com", status: nil, mode: .feilian, hasPrivateAddress: true)
                == "解析不了对方的名字「pad.example.com」。请确认这台设备的飞连已连接，再检查地址有没有填对"
        )
    }

    /// 飞连方式下发送端不问 tailscale status；一张私网地址都没有就说没连上飞连
    @Test func theSenderDoesNotAskTailscaleInFeilianMode() async throws {
        let host = try Harness()
        let peer = Peer(name: "平板", host: "127.0.0.1", port: 1, token: "peer-token-0123456789-abcdefghij")
        try host.peers.upsert(peer)
        let asked = Box(0)
        let sender = Sender(
            peers: host.peers, messages: host.messages,
            tailscale: { asked.value += 1; return nil },
            mode: { .feilian },
            localAddresses: { [] }
        )

        let id = try #require(try sender.sendText("在吗", to: peer.id))
        #expect(await sender.outcome(of: id) == .failed(reason: Self.notConnected))
        #expect(asked.value == 0)
    }

    @Test func aTimeoutWithAPrivateAddressStillBlamesTheConnection() async throws {
        let host = try Harness()
        let peer = Peer(name: "平板", host: "127.0.0.1", port: 1, token: "peer-token-0123456789-abcdefghij")
        try host.peers.upsert(peer)
        let sender = Sender(
            peers: host.peers, messages: host.messages,
            tailscale: { nil },
            mode: { .feilian },
            localAddresses: { [InterfaceAddress(name: "utun5", address: "192.168.58.204")] }
        )

        let id = try #require(try sender.sendText("在吗", to: peer.id))
        #expect(await sender.outcome(of: id) == .failed(reason: Self.unreachable))
    }
}
