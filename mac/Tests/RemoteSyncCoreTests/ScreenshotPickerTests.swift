import Foundation
import Synchronization
import Testing
@testable import RemoteSyncCore

@MainActor
@Suite struct ScreenshotPickerTests {
    private let peer = Peer(name: "平板", host: "100.64.1.8", port: 57_290, token: "t")

    private func screenshot(_ id: String) -> Screenshot {
        Screenshot(id: id, fileName: "Screenshot_2026-12-10-03-58-12.png", mimeType: "image/png", fileSize: 1, createdAt: 1_733_300_000_000, width: 10, height: 20)
    }

    private func makePicker(
        list: @escaping @Sendable (Peer) async throws -> [Screenshot] = { _ in [] },
        thumbnail: @escaping @Sendable (Peer, String) async throws -> Data = { _, _ in Data() },
        fetch: @escaping @Sendable (Peer, String) async throws -> UUID = { _, _ in UUID() },
        link: @escaping @Sendable () -> any NetworkLink = { TailscaleLink(read: { nil }) }
    ) -> ScreenshotPicker {
        ScreenshotPicker(list: list, thumbnail: thumbnail, fetch: fetch, link: link)
    }

    @Test(arguments: [(nil as String?, true), ("", true), ("android", true), ("Android", true), ("ANDROID", true), ("macOS", false), ("linux", false)])
    func offersScreenshotsFollowsThePlatform(_ platform: String?, offers: Bool) {
        #expect(Peer(name: "设备", host: "100.64.1.8", port: 1, token: "t", platform: platform).offersScreenshots == offers)
    }

    @Test func openShowsLoadingThenLoadedInTheGivenOrder() async throws {
        let items = [screenshot("7"), screenshot("8")]
        let holder = Box<ScreenshotPicker?>(nil)
        let observed = Box<[ScreenshotPicker.Phase]>([])
        let picker = ScreenshotPicker(
            list: { _ in
                if let current = holder.value {
                    observed.value.append(await current.phase)
                }
                return items
            },
            thumbnail: { _, _ in Data() },
            fetch: { _, _ in UUID() },
            link: { TailscaleLink(read: { nil }) }
        )
        holder.value = picker
        await picker.open(for: peer)
        #expect(observed.value == [.loading])
        #expect(picker.phase == .loaded(items))
    }

    @Test func openClearsThePreviousState() async throws {
        let items = [screenshot("7")]
        let picker = makePicker(list: { _ in items }, thumbnail: { _, _ in Data([1]) })
        await picker.open(for: peer)
        await picker.loadThumbnail(items[0], for: peer)
        await picker.fetch(items[0], for: peer)
        #expect(picker.thumbnails[items[0].id] == Data([1]))
        #expect(picker.fetched == "7")

        await picker.open(for: peer)
        #expect(picker.phase == .loaded(items))
        #expect(picker.thumbnails.isEmpty)
        #expect(picker.fetching == nil)
        #expect(picker.fetchFailure == nil)
        #expect(picker.fetched == nil)
    }

    @Test func thumbnailsAreCachedAndFailuresLeaveStateAlone() async throws {
        let calls = Box(0)
        let data = Data([0x89, 0x50])
        let items = [screenshot("7"), screenshot("8")]
        let picker = makePicker(
            list: { _ in items },
            thumbnail: { _, id in
                calls.value += 1
                if id == items[0].id { return data }
                throw SendFailure.transport("缩略图读不出来")
            }
        )
        await picker.open(for: peer)
        await picker.loadThumbnail(items[0], for: peer)
        #expect(picker.thumbnails[items[0].id] == data)
        // 已经有了不再读
        await picker.loadThumbnail(items[0], for: peer)
        #expect(calls.value == 1)
        // 读不到时表里没有它，别的状态不动
        await picker.loadThumbnail(items[1], for: peer)
        #expect(picker.thumbnails[items[1].id] == nil)
        #expect(picker.phase == .loaded(items))
        #expect(picker.fetching == nil)
    }

    @Test func fetchFlowMarksTheCellAndIgnoresOtherTapsWhileBusy() async throws {
        let gate = Gate()
        let otherCalls = Box(0)
        let messageID = UUID()
        let items = [screenshot("7"), screenshot("8")]
        let picker = makePicker(
            list: { _ in items },
            fetch: { _, id in
                if id == "7" { await gate.wait() }
                else { otherCalls.value += 1 }
                return messageID
            }
        )
        await picker.open(for: peer)
        let taking = Task { await picker.fetch(items[0], for: peer) }
        try await waitUntil { picker.fetching == "7" }
        #expect(picker.fetching == "7")
        // 正在取的时候点另一张，闭包不被调
        await picker.fetch(items[1], for: peer)
        #expect(otherCalls.value == 0)
        gate.resume()
        await taking.value
        #expect(picker.fetching == nil)
        #expect(picker.fetched == "7")
        #expect(picker.fetchFailure == nil)
        #expect(picker.takeFetched() == "7")
        #expect(picker.fetched == nil)
    }

    @Test func failedFetchKeepsThePopoverUsable() async throws {
        let items = [screenshot("7")]
        let missing = SendFailure.rejected(status: 404, code: "not_found", message: nil)
        let picker = makePicker(list: { _ in items }, fetch: { _, _ in throw missing })
        await picker.open(for: peer)
        await picker.fetch(items[0], for: peer)
        #expect(picker.fetched == nil)
        #expect(picker.fetchFailure == "没能取回这张截图：这张截图已经不在对方设备上了。")
        #expect(picker.fetching == nil)
    }

    @Test func wordingForListFailuresIsVerbatim() async {
        let host = "pad.tail31b91.ts.net"
        let off = SendFailure.rejected(status: 403, code: "screenshots_off", message: "开关关着")
        #expect(
            await ScreenshotText.listFailure(off, host: host, link: TailscaleLink(read: { nil }))
                == "对方设备没有允许取截图。请在对方设备打开 RemoteSync，在设置里打开「允许已配对的设备取截图」。"
        )
        let missing = SendFailure.rejected(status: 404, code: "not_found", message: nil)
        #expect(await ScreenshotText.listFailure(missing, host: host, link: TailscaleLink(read: { nil })) == "对方设备不支持取截图，只有 Android 设备可以。")
        let refused = URLError(.cannotConnectToHost)
        #expect(
            await ScreenshotText.listFailure(refused, host: host, link: TailscaleLink(read: { nil }))
                == "没能读取截图：无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线。"
        )
        let expired = SendFailure.rejected(status: 401, code: "unauthorized", message: nil)
        #expect(await ScreenshotText.listFailure(expired, host: host, link: TailscaleLink(read: { nil })) == "没能读取截图：配对已失效，请重新配对。")
        // 原因自己带着句号时不再加一个
        let badAddress = SendFailure.transport("地址「pad」或端口 0 不合法，请检查后重试。")
        #expect(await ScreenshotText.listFailure(badAddress, host: host, link: TailscaleLink(read: { nil })) == "没能读取截图：地址「pad」或端口 0 不合法，请检查后重试。")
        // 别的 403 不是开关的事，照一般的拒绝说
        let outside = SendFailure.rejected(status: 403, code: "forbidden_network", message: nil)
        #expect(await ScreenshotText.listFailure(outside, host: host, link: TailscaleLink(read: { nil })) == "没能读取截图：对方拒绝了请求。")
    }

    @Test func wordingForFetchFailureIsVerbatim() async {
        let missing = SendFailure.rejected(status: 404, code: "not_found", message: nil)
        #expect(await ScreenshotText.fetchFailure(missing, host: "pad", link: TailscaleLink(read: { nil })) == "没能取回这张截图：这张截图已经不在对方设备上了。")
        // 列表读了以后对方把开关关了
        let off = SendFailure.rejected(status: 403, code: "screenshots_off", message: nil)
        #expect(
            await ScreenshotText.fetchFailure(off, host: "pad", link: TailscaleLink(read: { nil }))
                == "对方设备没有允许取截图。请在对方设备打开 RemoteSync，在设置里打开「允许已配对的设备取截图」。"
        )
        let refused = URLError(.cannotConnectToHost)
        #expect(
            await ScreenshotText.fetchFailure(refused, host: "pad", link: TailscaleLink(read: { nil }))
                == "没能取回这张截图：无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线。"
        )
        // 别的 403 不是开关的事，照一般的拒绝说
        let outside = SendFailure.rejected(status: 403, code: "forbidden_network", message: nil)
        #expect(await ScreenshotText.fetchFailure(outside, host: "pad", link: TailscaleLink(read: { nil })) == "没能取回这张截图：对方拒绝了请求。")
    }

    /// 连接类的失败才去问链路；403、404 有固定的话，不问
    @Test func pickerAsksTheLinkForConnectionTroubleButNotForRejections() async throws {
        let asks = Box(0)
        let counter: @Sendable () -> any NetworkLink = { TailscaleLink(read: { asks.value += 1; return nil }) }
        let refusedPicker = makePicker(list: { _ in throw URLError(.cannotConnectToHost) }, link: counter)
        await refusedPicker.open(for: peer)
        #expect(asks.value == 1)
        #expect(
            refusedPicker.phase == .failed("没能读取截图：无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线。")
        )

        let off = SendFailure.rejected(status: 403, code: "screenshots_off", message: nil)
        let offPicker = makePicker(list: { _ in throw off }, link: counter)
        await offPicker.open(for: peer)
        #expect(asks.value == 1)
        #expect(
            offPicker.phase == .failed("对方设备没有允许取截图。请在对方设备打开 RemoteSync，在设置里打开「允许已配对的设备取截图」。")
        )

        let missing = SendFailure.rejected(status: 404, code: "not_found", message: nil)
        let missingPicker = makePicker(list: { _ in throw missing }, link: counter)
        await missingPicker.open(for: peer)
        #expect(asks.value == 1)
        #expect(missingPicker.phase == .failed("对方设备不支持取截图，只有 Android 设备可以。"))
    }
}

/// 一次性闸门：取回的闭包在 `wait()` 上停住，测试放开它才走
final class Gate: @unchecked Sendable {
    private let cell = Mutex<CheckedContinuation<Void, Never>?>(nil)

    func wait() async {
        await withCheckedContinuation { gate in
            cell.withLock { $0 = gate }
        }
    }

    func resume() {
        cell.withLock {
            $0?.resume()
            $0 = nil
        }
    }
}
