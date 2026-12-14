import Foundation
import Testing
@testable import RemoteSyncCore

/// 两种链路各自的边界（SPEC §3.6、§5.1、§5.5）。和 Android 的 NetworkLinkTest 是同一组用例，
/// 多出来的几条是 Mac 独有的事：读 tailscale status、设备发现、在线状态、打招呼、渠道图标的说明 */
@MainActor
struct NetworkLinkTests {
    private struct Unreadable: Error {}

    private nonisolated static let mac = TailscaleDevice(
        key: "nABC", hostName: "这台 Mac", dnsName: "mac.tail31b91.ts.net.", os: "macOS",
        addresses: ["100.119.43.15", "fd7a:115c:a1e0::1"], online: true, isSelf: true
    )

    private nonisolated static func status() -> TailscaleStatus {
        TailscaleStatus(selfDevice: mac, peers: [], magicDNSSuffix: "tail31b91.ts.net", backendState: "Running")
    }

    /// 本机网卡上只有一张局域网私网地址，网卡也是默认网卡 */
    private static let lan = [InterfaceAddress(name: "en0", address: "192.168.58.204")]

    /// 读出来永远是同一份状态的 Tailscale 链路。[known] 为真时，上一次读到的也是它 */
    private static func tailscale(_ status: @escaping @Sendable () async throws -> TailscaleStatus?, known: Bool = false) -> any NetworkLink {
        if known { return TailscaleLink(read: status, lastKnown: { Self.status() }) }
        return TailscaleLink(read: status)
    }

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

    /// 配对码里放的主机和给人看的地址都问链路（SPEC §3.6）。Tailscale 两样不同：给人看的是名字，进二维码的是 IPv4 */
    @Test func ownAddressesFollowTheLink() async {
        let tailscale = Self.tailscale({ Self.status() }, known: true)
        #expect(await tailscale.ownAddress() == "100.119.43.15")
        #expect(tailscale.pairHost == "100.119.43.15")
        #expect(tailscale.shownAddress == "mac.tail31b91.ts.net.")

        let feilian = ConnectionMode.feilian.link(addresses: { Self.lan }, defaultInterface: { "en0" })
        #expect(await feilian.ownAddress() == "192.168.58.204")
        #expect(feilian.pairHost == "192.168.58.204")
        #expect(feilian.shownAddress == "192.168.58.204")
        #expect(ConnectionMode.feilian.link(addresses: { [] }).pairHost == nil)
    }

    /// 地址会变的网每一轮都打招呼，对端才跟得上（SPEC §4.3） */
    @Test func onlyFeilianAnnouncesEveryRound() {
        #expect(TailscaleLink(read: { nil }).announcesEveryRound == false)
        #expect(ConnectionMode.feilian.link(addresses: { [] }).announcesEveryRound)
    }

    /// 空设备列表那句，和「这台 Mac 在哪种网里」的叫法，跟链路走（SPEC §5.5） */
    @Test func theSentencesFollowTheLink() {
        let tailscale = TailscaleLink(read: { nil })
        #expect(tailscale.emptySentence == "添加一台 Tailscale 网络里的设备，就可以互发文字和文件。")
        #expect(tailscale.networkPhrase == "Tailscale 网络")
        let feilian = ConnectionMode.feilian.link(addresses: { [] })
        #expect(feilian.emptySentence == "添加一台连着飞连、或者在同一个局域网里的设备，就可以互发文字和文件。")
        #expect(feilian.networkPhrase == "飞连或局域网")
    }

    /// 添加设备页的几句跟链路走（SPEC §5.5）：飞连读不出设备列表，二维码直接展开，也不问 MagicDNS 名 */
    @Test func theAddPeerSheetFollowsTheLink() {
        let tailscale = TailscaleLink(read: { nil })
        #expect(tailscale.discoversDevices)
        #expect(
            tailscale.intro(showsQR: false)
                == "选一台 Tailscale 网络里的设备发起配对，或者让手机、平板扫这台 Mac 的二维码。对方需要先打开 RemoteSync，并点「同意」。"
        )
        #expect(tailscale.intro(showsQR: true) == "让手机、平板上的 RemoteSync 扫这个二维码发起配对。对方需要先打开 RemoteSync，并点「同意」。")
        #expect(tailscale.addressPlaceholder == "或输入对方的 MagicDNS 名或 IP")
        #expect(tailscale.qrCaption == "在对方的 RemoteSync 里点「添加设备」，再点「扫码配对」。那台设备要先连上 Tailscale。")
        #expect(tailscale.qrUnavailable == "读不到这台 Mac 的 Tailscale 地址，显示不了配对二维码。可以在下面手动输入对方地址。")

        let feilian = ConnectionMode.feilian.link(addresses: { [] })
        #expect(!feilian.discoversDevices)
        #expect(feilian.intro(showsQR: false) == "让手机、平板上的 RemoteSync 扫这个二维码发起配对，或在下面输入对方的 IP。对方需要先打开 RemoteSync，并点「同意」。")
        #expect(feilian.intro(showsQR: true) == feilian.intro(showsQR: false))
        #expect(feilian.addressPlaceholder == "或输入对方的 IP")
        #expect(feilian.qrCaption == "在对方的 RemoteSync 里点「添加设备」，再点「扫码配对」。两台设备要先连上飞连。")
        #expect(feilian.qrUnavailable == "这台 Mac 现在没有可用于飞连的地址。请先连上飞连，或者连上一个局域网。")
    }

    /// 渠道图标悬停的四句话（SPEC §5.5）：对端记的地址属于哪种网、这台 Mac 现在用哪种网，对得上和对不上各有一句 */
    @Test(arguments: ConnectionMode.allCases)
    func theChannelHelpNamesBothSides(mode: ConnectionMode) {
        let link = mode.link(tailscale: { nil }, addresses: { [] })
        switch mode {
        case .feilian:
            #expect(link.help(for: .feilian) == "走飞连：这台设备记的地址是飞连给的私网地址。")
            #expect(link.help(for: .tailscale) == "这台设备记的还是 Tailscale 的地址，这台 Mac 现在用的是飞连，连不上它。要重新扫码配对。")
        case .tailscale:
            #expect(link.help(for: .tailscale) == "走 Tailscale：这台设备记的地址在 Tailscale 网络里。")
            #expect(link.help(for: .feilian) == "这台设备记的是飞连的地址，这台 Mac 现在用的是 Tailscale，连不上它。切到飞连，或者重新扫码配对。")
        }
    }

    /// 在线状态（SPEC §5.5）：Tailscale 看上一次读到的状态，飞连看打招呼的上一轮；都还没看到就是不知道 */
    @Test func presenceComesFromWhatTheLinkLastLearned() {
        let pad = Peer(name: "平板", host: "100.109.120.118", port: 57_290, token: Tokens.generate())
        #expect(Self.tailscale({ Self.status() }, known: true).presence(of: pad) == .unknown)
        let offline = TailscaleDevice(
            key: "nDEF", hostName: "Xiaomi Pad", dnsName: nil, os: "android", addresses: ["100.109.120.118"], online: false, isSelf: false
        )
        let status = TailscaleStatus(selfDevice: Self.mac, peers: [offline], magicDNSSuffix: "tail31b91.ts.net", backendState: "Running")
        #expect(TailscaleLink(read: { nil }, lastKnown: { status }).presence(of: pad) == .offline(lastSeen: nil))
        #expect(ConnectionMode.feilian.link(addresses: { [] }, lastRound: { [pad.id: .reachable] }).presence(of: pad) == .reachable)
        #expect(ConnectionMode.feilian.link(addresses: { [] }).presence(of: pad) == .unknown)
    }

    /// 设备发现（SPEC §1）：Tailscale 读得出设备列表，读不了时说该怎么办；飞连没有设备列表 */
    @Test func onlyTailscaleHasADeviceList() async {
        switch await Self.tailscale({ Self.status() }).devices() {
        case .list(let status): #expect(status.selfDevice.hostName == "这台 Mac")
        case let other: Issue.record("Tailscale 读得出状态，应该给出设备列表，给的是 \(other)")
        }
        #expect(await unreadable(Self.tailscale({ nil })) == "读取 Tailscale 设备列表失败；可以在下面手动输入对方地址。")
        #expect(await unreadable(Self.tailscale({ throw TailscaleStatus.Failure.executableNotFound })) == "找不到 tailscale 命令，列不出设备；可以在下面手动输入对方地址。")
        switch await ConnectionMode.feilian.link(addresses: { [] }).devices() {
        case .none: break
        case let other: Issue.record("飞连没有设备列表，给的是 \(other)")
        }
    }

    /// 读不出设备列表时该说的那句；读得出、没有设备列表都是 nil */
    private func unreadable(_ link: any NetworkLink) async -> String? {
        if case let .unreadable(message) = await link.devices() { return message }
        return nil
    }
}
