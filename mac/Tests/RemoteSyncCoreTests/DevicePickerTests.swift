import Foundation
import Testing
@testable import RemoteSyncCore

@MainActor
@Suite struct DevicePickerTests {
    private func peer(_ name: String) -> Peer {
        Peer(name: name, host: "100.115.92.21", port: 57_290, token: "peer-token-0123456789-abcdefghij")
    }

    private func aliased(_ name: String, _ alias: String?) -> Peer {
        var peer = peer(name)
        peer.alias = alias
        return peer
    }

    @Test func omittedQueryWithOnePairedDeviceUsesIt() {
        let mac = peer("MacBook Pro")
        #expect(DevicePicker.pick(nil, among: [mac]) == .matched(mac))
        #expect(DevicePicker.pick("   ", among: [mac]) == .matched(mac))
    }

    @Test func omittedQueryWithoutDevicesIsNonePaired() {
        #expect(DevicePicker.pick(nil, among: []) == .nonePaired)
        #expect(DevicePicker.pick("", among: []) == .nonePaired)
    }

    @Test func anyQueryWithoutDevicesIsNonePaired() {
        #expect(DevicePicker.pick("iPad", among: []) == .nonePaired)
    }

    @Test func omittedQueryWithManyDevicesIsAmbiguousInStorageOrder() {
        let mac = peer("MacBook Pro")
        let pixel = peer("Pixel")
        #expect(DevicePicker.pick(nil, among: [mac, pixel]) == .ambiguous(candidates: ["MacBook Pro", "Pixel"]))
    }

    @Test func exactMatchWinsOverContainsAndIgnoresCase() {
        let mac = peer("Mac")
        let macBook = peer("MacBook Pro")
        // "mac" 按包含能对上两台，按完全相等只有一台
        #expect(DevicePicker.pick("mac", among: [macBook, mac]) == .matched(mac))
        #expect(DevicePicker.pick("  MACBOOK PRO  ", among: [macBook, mac]) == .matched(macBook))
    }

    @Test func uniquePartialMatchIsUsed() {
        let macBook = peer("MacBook Pro")
        let mini = peer("Mac mini")
        let pixel = peer("Pixel")
        #expect(DevicePicker.pick("mini", among: [macBook, mini, pixel]) == .matched(mini))
        #expect(DevicePicker.pick("PIXEL", among: [macBook, mini, pixel]) == .matched(pixel))
    }

    @Test func ambiguousMatchesListCandidatesInStorageOrder() {
        let macBook = peer("MacBook Pro")
        let mini = peer("Mac mini")
        let pixel = peer("Pixel")
        #expect(DevicePicker.pick("mac", among: [macBook, pixel, mini]) == .ambiguous(candidates: ["MacBook Pro", "Mac mini"]))
    }

    @Test func nothingMatchesListsAllDevicesAsCandidates() {
        let macBook = peer("MacBook Pro")
        let pixel = peer("Pixel")
        #expect(DevicePicker.pick("iPad", among: [macBook, pixel]) == .notFound(candidates: ["MacBook Pro", "Pixel"]))
    }

    @Test func duplicatedExactNamesAreAmbiguous() {
        let first = peer("手机")
        let second = peer("手机")
        #expect(DevicePicker.pick("手机", among: [first, second]) == .ambiguous(candidates: ["手机", "手机"]))
    }

    @Test func renamedDeviceIsFoundByAliasAndByReportedName() {
        let mac = aliased("麦Book", "平板")
        #expect(DevicePicker.pick("平板", among: [mac]) == .matched(mac))
        #expect(DevicePicker.pick("麦Book", among: [mac]) == .matched(mac))
    }

    @Test func aliasAloneDisambiguatesAmongMany() {
        let mac = aliased("麦Book", "平板")
        let pixel = peer("Pixel")
        #expect(DevicePicker.pick("平板", among: [mac, pixel]) == .matched(mac))
    }

    @Test func exactAliasMatchWinsOverAnotherAliasThatContainsIt() {
        let mac = aliased("麦Book", "平板")
        let pixel = aliased("Pixel", "平板二号")
        #expect(DevicePicker.pick("平板", among: [mac, pixel]) == .matched(mac))
    }

    @Test func partialAliasMatchIsUsed() {
        let mac = aliased("麦Book", "平板二号")
        let pixel = peer("Pixel")
        #expect(DevicePicker.pick("平板", among: [mac, pixel]) == .matched(mac))
    }

    @Test func candidatesListDisplayNames() {
        let mac = aliased("麦Book", "平板")
        let mini = aliased("Mac mini", "平板")
        let pixel = peer("Pixel")
        #expect(DevicePicker.pick("iPad", among: [mac, pixel]) == .notFound(candidates: ["平板", "Pixel"]))
        #expect(DevicePicker.pick("平板", among: [mac, mini]) == .ambiguous(candidates: ["平板", "平板"]))
    }
}
