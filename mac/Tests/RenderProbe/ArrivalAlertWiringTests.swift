import AppKit
import RemoteSyncCore
import SwiftUI
import TestScratch
import Testing
@testable import RemoteSync

/// 「提示音和 Dock 弹跳」的开关接到收到消息的那条路上（SPEC §4.3）。两个出口换成记数的，用例里不响铃、不弹提示条
@MainActor
@Suite struct ArrivalAlertWiringTests {
    private func makeModel() throws -> (model: AppModel, peer: Peer) {
        // 被禁止的应用不会成为前台应用，也弹不出提示条
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = TestScratch.make("RemoteSyncAlert")
        let model = AppModel(paths: AppPaths(root: root))
        let peer = try model.peers.upsert(Peer(name: "平板", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        return (model, peer)
    }

    /// 把两个提醒出口换成记数的，返回响铃的次数和弹过的提示条
    private func record(_ model: AppModel) -> (rings: () -> Int, shown: () -> [ArrivalNotice.Item]) {
        var rings = 0
        var shown: [ArrivalNotice.Item] = []
        model.soundAndBounce = { rings += 1 }
        model.showNotice = { shown.append($0) }
        return ({ rings }, { shown })
    }

    @Test func notWatchingRingsAndShowsTheBannerByDefault() throws {
        let (model, peer) = try makeModel()
        let (rings, shown) = record(model)

        model.announce(Message(peerID: peer.id, direction: .received, kind: .text, text: "在吗"))

        #expect(rings() == 1)
        #expect(shown().count == 1)
        #expect(shown().first?.sender == "平板")
    }

    @Test func switchedOffShowsTheBannerWithoutRinging() throws {
        let (model, peer) = try makeModel()
        #expect(model.setArrivalSoundAndBounce(false) == nil)
        let (rings, shown) = record(model)

        model.announce(Message(peerID: peer.id, direction: .received, kind: .text, text: "在吗"))

        #expect(rings() == 0)
        #expect(shown().count == 1)
    }

    @Test func setArrivalSoundAndBouncePersistsToConfigFile() throws {
        let (model, _) = try makeModel()
        #expect(model.arrivalSoundAndBounce)
        #expect(model.setArrivalSoundAndBounce(false) == nil)
        #expect(!model.arrivalSoundAndBounce)
        let text = String(decoding: try Data(contentsOf: model.paths.configFile), as: UTF8.self)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(saved["arrivalSoundAndBounce"] as? Bool == false)

        #expect(model.setArrivalSoundAndBounce(true) == nil)
        #expect(model.arrivalSoundAndBounce)
    }
}
