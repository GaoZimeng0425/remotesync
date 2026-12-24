import RemoteLinkCore
import Testing
@testable import RemoteSyncCore

/// 飞连方式下对外报哪个地址（SPEC §3.6）。网卡怎么归类在 remote-link 里，这里守先后次序
@Suite struct LocalAddressesTests {
    private func link(_ pairs: [(String, String)], defaultName: String? = nil) throws -> FeilianLink {
        let entries = try pairs.map { LocalInterface(name: $0.0, address: try #require(NetAddress($0.1))) }
        let interfaces = LocalInterfaces(entries: entries, defaultName: defaultName)
        return FeilianLink(interfaces: { interfaces })
    }

    /// 飞连分给这台 Mac 的地址在 utun5 上，居舍的局域网地址在 en0 上（2026-12-12 实测的形状）
    @Test @MainActor func theTunnelAddressBeatsTheLanOne() throws {
        #expect(try link([("en0", "172.28.96.235"), ("utun5", "192.168.58.204")], defaultName: "en0").pairHost == "192.168.58.204")
    }

    /// 隧道上没有私网地址（Tailscale 的 100.x 不是私网）时退回局域网，默认网卡优先
    @Test @MainActor func withoutATunnelAddressTheDefaultInterfaceIsUsed() throws {
        let pairs = [("utun3", "100.100.1.1"), ("en5", "10.63.199.49"), ("en0", "172.28.96.60")]
        #expect(try link(pairs, defaultName: "en0").pairHost == "172.28.96.60")
        #expect(try link(pairs).pairHost == "10.63.199.49")
    }

    @Test @MainActor func withoutAPrivateAddressItIsNotConnected() async throws {
        let link = try link([("lo0", "127.0.0.1"), ("utun3", "100.100.1.1")])
        #expect(link.pairHost == nil)
        #expect(await link.trouble(reaching: nil) == FailureText.feilianNotConnected)
    }
}
