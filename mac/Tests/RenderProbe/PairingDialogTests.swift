import RemoteSyncCore
import Testing
@testable import RemoteSync
// Pending 的逐成员构造器是 internal 的，得用 @testable 才构得出来
@testable import RemoteSyncCore

/// 配对确认框的两句话（SPEC §5.5「配对的确认框」）。系统弹窗离屏渲不出来，
/// 钉的是拼正文的那个函数：来源地址必须写出来，令牌对上已有记录时明说是换了地址
@MainActor
@Suite struct PairingDialogTests {
    private let request = PairRequest(deviceName: "平板", port: 57_290, token: Tokens.generate())

    @Test func aStrangerGetsTheSourceAddressAndThePlainSecondLine() {
        let pending = PairingCoordinator.Pending(request: request, remote: RemoteHost(address: "192.168.58.151"), known: nil)
        #expect(
            PairingConfirmation.message(for: pending)
                == "「平板」想和这台 Mac 互发消息，来自 192.168.58.151。\n同意后双方可以互发文字和文件。"
        )
    }

    @Test func aReturningPeerIsToldApartFromAnImpostor() {
        let known = Peer(name: "平板", host: "100.64.1.8", port: 2, token: Tokens.generate())
        let pending = PairingCoordinator.Pending(request: request, remote: RemoteHost(address: "192.168.58.151"), known: known)
        #expect(
            PairingConfirmation.message(for: pending)
                == "「平板」想和这台 Mac 互发消息，来自 192.168.58.151。\n它之前和这台 Mac 配对过，地址从 100.64.1.8 变成了 192.168.58.151。同意后按新的地址更新它，会话记录和别名都留着。"
        )
    }

    /// 双栈监听下 IPv4 来源带着 `::ffff:` 前缀（AGENTS.md 记过回环的例子），确认框里给规范形式
    @Test func aMappedIPv4SourceIsShownInItsCanonicalForm() {
        let pending = PairingCoordinator.Pending(request: request, remote: RemoteHost(address: "::ffff:192.168.58.151"), known: nil)
        #expect(
            PairingConfirmation.message(for: pending)
                == "「平板」想和这台 Mac 互发消息，来自 192.168.58.151。\n同意后双方可以互发文字和文件。"
        )
    }

    /// 「添加设备」开着时挂在主窗口上的确认框出不来，得换它里面那一份；两份不能同时亮
    @Test func onlyOneOfTheTwoAlertsShowsWhileAPairingRequestIsPending() {
        #expect(PairingConfirmation.shows(hasPending: false, addingPeer: false, insideAddPeerSheet: false) == false)
        #expect(PairingConfirmation.shows(hasPending: false, addingPeer: true, insideAddPeerSheet: true) == false)
        #expect(PairingConfirmation.shows(hasPending: false, addingPeer: true, insideAddPeerSheet: false) == false)
        #expect(PairingConfirmation.shows(hasPending: true, addingPeer: false, insideAddPeerSheet: false))
        #expect(PairingConfirmation.shows(hasPending: true, addingPeer: false, insideAddPeerSheet: true) == false)
        #expect(PairingConfirmation.shows(hasPending: true, addingPeer: true, insideAddPeerSheet: false) == false)
        #expect(PairingConfirmation.shows(hasPending: true, addingPeer: true, insideAddPeerSheet: true))
    }
}
