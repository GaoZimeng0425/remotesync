import Testing
@testable import RemoteSyncCore

/// 渠道图标按对端记的地址判（SPEC §5.5），不按本机当前的连接方式
struct PeerChannelTests {
    private static let cases: [(host: String, addresses: [String]?, expected: PeerChannel?)] = [
        ("100.64.23.11", nil, .tailscale),
        ("fd7a:115c:a1e0::be2d:7777", nil, .tailscale),
        ("mobile-r2.tail31b91.ts.net", ["100.64.23.11"], .tailscale),
        ("mobile-r2.TAIL31B91.TS.NET.", nil, .tailscale),
        // 名字先判，地址里有私网的也还是 Tailscale
        ("mini.tail-net.ts.net", ["192.168.1.9"], .tailscale),
        ("192.168.56.187", ["192.168.56.187"], .feilian),
        ("::ffff:192.168.56.187", nil, .feilian),
        ("10.1.2.3", nil, .feilian),
        ("172.16.0.1", nil, .feilian),
        ("172.31.255.254", nil, .feilian),
        ("home.example.com", ["192.168.1.9"], .feilian),
        // 172.32 不在私网段里；回环、公网地址、认不出的域名都不显示图标
        ("172.32.0.1", nil, nil),
        ("127.0.0.1", nil, nil),
        ("203.0.113.9", nil, nil),
        ("home.example.com", ["203.0.113.9"], nil),
        ("localhost", nil, nil),
    ]

    @Test(arguments: cases)
    func theChannelFollowsTheRecordedAddress(host: String, addresses: [String]?, expected: PeerChannel?) {
        #expect(NetPolicy.channel(host: host, addresses: addresses) == expected)
        let peer = Peer(name: "对端", host: host, port: 57_290, token: Tokens.generate(), addresses: addresses)
        #expect(peer.channel == expected)
    }

    @Test func theHelpTextNamesTheChannelAndSaysWhatToDoWhenItDoesNotMatchTheMode() {
        #expect(PeerChannel.feilian.help(mode: .feilian) == "走飞连：这台设备记的地址是飞连给的私网地址。")
        #expect(PeerChannel.tailscale.help(mode: .tailscale) == "走 Tailscale：这台设备记的地址在 Tailscale 网络里。")
        #expect(PeerChannel.feilian.help(mode: .tailscale) == "这台设备记的是飞连的地址，这台 Mac 现在用的是 Tailscale，连不上它。切到飞连，或者重新扫码配对。")
        #expect(PeerChannel.tailscale.help(mode: .feilian) == "这台设备记的还是 Tailscale 的地址，这台 Mac 现在用的是飞连，连不上它。要重新扫码配对。")
        #expect(PeerChannel.tailscale.title == "Tailscale")
        #expect(PeerChannel.feilian.title == "飞连")
    }
}
