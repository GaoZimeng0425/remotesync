import RemoteLinkCore
import Testing
@testable import RemoteSyncCore

/// 这台设备对外报哪些地址（SPEC §3.6）。网卡怎么归类在 remote-link 里，这里守先后次序
@Suite struct LocalAddressesTests {
    private func interfaces(_ pairs: [(String, String)], defaultName: String? = nil) throws -> LocalInterfaces {
        LocalInterfaces(
            entries: try pairs.map { LocalInterface(name: $0.0, address: try #require(NetAddress($0.1))) }, defaultName: defaultName
        )
    }

    /// 三种网都连着时一种一个，Tailscale 在前（飞连的地址在 utun5、局域网的在 en0，2026-12-12 实测的形状）
    @Test func everyConnectedNetworkIsReportedTailscaleFirst() throws {
        let pairs = [("en0", "172.28.96.235"), ("utun5", "192.168.58.204"), ("utun3", "100.100.1.1")]
        #expect(try interfaces(pairs, defaultName: "en0").ownAddresses == [
            OwnAddress(kind: .tailscale, address: "100.100.1.1"),
            OwnAddress(kind: .feilian, address: "192.168.58.204"),
            OwnAddress(kind: .lan, address: "172.28.96.235"),
        ])
    }

    @Test func theDefaultInterfaceIsTheLan() throws {
        let pairs = [("en5", "10.63.199.49"), ("en0", "172.28.96.60")]
        #expect(try interfaces(pairs, defaultName: "en0").ownAddresses == [OwnAddress(kind: .lan, address: "172.28.96.60")])
        #expect(try interfaces(pairs).ownAddresses == [OwnAddress(kind: .lan, address: "10.63.199.49")])
    }

    @Test func withNothingConnectedThereIsNothingToReport() throws {
        #expect(try interfaces([("lo0", "127.0.0.1")]).ownAddresses.isEmpty)
    }
}
