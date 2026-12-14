import Foundation
import Testing
@testable import RemoteSyncCore

/// 两种链路各自的边界（SPEC §5.1）。和 Android 的 LinkTest 是同一组用例 */
struct NetworkLinkTests {
    private struct Unreadable: Error {}

    @Test func eachNetworkNamesItselfTheWayChineseSentencesNeedIt() {
        #expect(TailscaleLink(read: { nil }).inlineName == " Tailscale ")
        #expect(FeilianLink(addresses: { [] }).inlineName == "飞连")
    }

    @Test(arguments: ConnectionMode.allCases)
    func theModePicksItsOwnLink(mode: ConnectionMode) {
        let picked = mode.link(tailscale: { nil }, addresses: { [] })
        if mode == .tailscale {
            #expect(picked is TailscaleLink)
        } else {
            #expect(picked is FeilianLink)
        }
    }

    /// 读不出本机的 tailscale status（没装、超时、抛错）就不下结论 */
    @Test func aTailscaleLinkThatCannotReadTheStatusKnowsNothing() async {
        #expect(await TailscaleLink(read: { nil }).trouble(reaching: "100.1.2.3") == nil)
        #expect(await TailscaleLink(read: { throw Unreadable() }).trouble(reaching: "100.1.2.3") == nil)
    }

    @Test func aFeilianLinkWithoutAPrivateAddressSaysSo() async {
        let none = ConnectionMode.feilian.link(addresses: { [] })
        #expect(await none.trouble(reaching: "192.168.58.151") == "这台设备没有连上飞连。请先连上飞连再重试")
        let some = ConnectionMode.feilian.link(addresses: { [InterfaceAddress(name: "en0", address: "192.168.58.204")] })
        #expect(await some.trouble(reaching: "192.168.58.151") == nil)
    }
}
