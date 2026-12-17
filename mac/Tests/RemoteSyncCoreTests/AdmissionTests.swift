import Testing
@testable import RemoteSyncCore

/// 准入按「网」问，不按连接方式问（SPEC §3.1、§4）
@Suite struct AdmissionTests {
    @Test func eachNetworkRejectsInItsOwnWords() {
        let words: [ConnectionMode: String] = [
            .tailscale: "只接受来自 Tailscale 网络的连接",
            .feilian: "只接受来自飞连或局域网的连接",
        ]
        for (mode, sentence) in words {
            let rejection = mode.network.rejection
            #expect(rejection.message == sentence)
            #expect(rejection.status == 403)
            #expect(rejection.code == "forbidden_network")
        }
    }

    /// 两档互斥：同一张地址最多只有一种网放行。回环两种都放行，不在这张表里
    @Test(arguments: [
        "100.64.0.1", "100.127.255.255", "fd7a:115c:a1e0::1", "::ffff:100.64.0.1",
        "10.0.0.1", "172.16.0.1", "192.168.1.5", "::ffff:192.168.1.5",
    ])
    func theTwoNetworksNeverAdmitTheSameAddress(host: String) {
        let admitting = ConnectionMode.allCases.filter { $0.network.admits(host) }
        #expect(admitting.count == 1)
    }
}
