import AppKit
import Foundation
import TestScratch
import Testing
@testable import RemoteSync
import RemoteSyncCore

/// 侧栏状态点的数据从 AppModel 里来：读一次、定时读、回到前台读、读挂了各是什么样子。reader 一律换成定死的，不碰真机的 Tailscale
@MainActor
@Suite struct PeerPresenceTests {
    private static let lastSeenRaw = "2026-12-10T08:30:00Z"
    // 这一组自己的通知中心。回到前台要真发一条通知，发到全进程共用的默认中心上会串进别的用例的模型
    private let notifications = NotificationCenter()

    private static func status() throws -> TailscaleStatus {
        let text = """
        {
          "BackendState": "Running",
          "MagicDNSSuffix": "tail-net.ts.net",
          "Self": {"ID": "s", "HostName": "mac", "DNSName": "mac.tail-net.ts.net.", "OS": "macOS", "TailscaleIPs": ["100.64.0.1"], "Online": true},
          "Peer": {
            "pad": {"ID": "1", "HostName": "pad", "DNSName": "pad.tail-net.ts.net.", "OS": "android", "TailscaleIPs": ["100.64.1.8"], "Online": true, "CurAddr": "100.64.1.8:41641"},
            "stale": {"ID": "2", "HostName": "stale", "DNSName": "stale.tail-net.ts.net.", "OS": "android", "TailscaleIPs": ["100.64.1.9"], "Online": false, "LastSeen": "\(lastSeenRaw)", "CurAddr": ""}
          }
        }
        """
        return try TailscaleStatus.parse(Data(text.utf8))
    }

    private func makeModel() throws -> AppModel {
        let root = TestScratch.make("RemoteSyncPresence")
        return AppModel(paths: AppPaths(root: root), notifications: notifications)
    }

    private func upsertPeers(in model: AppModel) throws -> (pad: Peer, stale: Peer, ghost: Peer) {
        let pad = try model.peers.upsert(Peer(name: "平板", host: "pad.tail-net.ts.net.", port: 57_290, token: Tokens.generate()))
        let stale = try model.peers.upsert(Peer(name: "旧手机", host: "stale.tail-net.ts.net.", port: 57_290, token: Tokens.generate()))
        let ghost = try model.peers.upsert(Peer(name: "手填的", host: "mini.tail-net.ts.net", port: 57_290, token: Tokens.generate()))
        return (pad, stale, ghost)
    }

    @Test func presenceIsUnknownBeforeAnythingIsRead() throws {
        let model = try makeModel()
        let (pad, _, _) = try upsertPeers(in: model)
        #expect(model.tailscale == nil)
        #expect(model.presence(for: pad) == .unknown)
    }

    @Test func presenceReflectsTheStatusReadThroughTheModel() async throws {
        let model = try makeModel()
        let (pad, stale, ghost) = try upsertPeers(in: model)
        let status = try Self.status()
        let lastSeen = try #require(ISO8601DateFormatter().date(from: Self.lastSeenRaw))
        model.readTailscale = { status }
        await model.refreshTailscale()
        #expect(model.tailscale != nil)
        #expect(model.presence(for: pad) == .online(direct: true))
        #expect(model.presence(for: stale) == .offline(lastSeen: lastSeen))
        #expect(model.presence(for: ghost) == .unknown)
    }

    @Test func aPeerKnownOnlyByAddressStillHasAPresence() async throws {
        let model = try makeModel()
        // 配对时只记下 IP 的对端，host 不是 MagicDNS 名，只能靠它记下的地址去找
        let byAddress = try model.peers.upsert(
            Peer(name: "手填的", host: "mini.tail-net.ts.net", port: 57_290, token: Tokens.generate(), addresses: ["100.64.1.8"])
        )
        model.readTailscale = { try Self.status() }

        await model.refreshTailscale()

        #expect(model.presence(for: byAddress) == .online(direct: true))
    }

    @Test func aFailedReadKeepsPresenceUnknown() async throws {
        let model = try makeModel()
        let (pad, _, _) = try upsertPeers(in: model)
        model.readTailscale = { throw TailscaleStatus.Failure.commandFailed(1) }
        await model.refreshTailscale()
        #expect(model.tailscale == nil)
        #expect(model.presence(for: pad) == .unknown)
    }

    /// 每被调一次记一次数
    private final class ReadCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func hit() {
            lock.lock()
            count += 1
            lock.unlock()
        }

        var reads: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    @Test func pollsPeriodicallyAndStopsForGood() async throws {
        let model = try makeModel()
        let status = try Self.status()
        let counter = ReadCounter()
        model.readTailscale = {
            counter.hit()
            return status
        }
        model.tailscalePollInterval = .milliseconds(20)
        model.startTailscalePolling()
        // 全量并跑时渲图的用例会占住主执行器几秒，轮询被挤到后面，上限放宽到 10 秒
        let deadline = Date().addingTimeInterval(10)
        while counter.reads < 3 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(counter.reads >= 3)
        model.stopTailscalePolling()
        try await Task.sleep(for: .milliseconds(200))
        let settled = counter.reads
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.reads == settled)
    }

    /// 在跑的读同一时刻最多一个，说明连调两次 start 没有起两条循环
    private final class ReadProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var running = 0
        private var peak = 0
        private var entries = 0

        func enter() {
            lock.lock()
            running += 1
            entries += 1
            peak = max(peak, running)
            lock.unlock()
        }

        func leave() {
            lock.lock()
            running -= 1
            lock.unlock()
        }

        var maxConcurrent: Int {
            lock.lock()
            defer { lock.unlock() }
            return peak
        }

        var readCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return entries
        }
    }

    @Test func startingTwiceKeepsASingleLoop() async throws {
        let model = try makeModel()
        let status = try Self.status()
        let probe = ReadProbe()
        model.readTailscale = {
            probe.enter()
            try? await Task.sleep(for: .milliseconds(50))
            probe.leave()
            return status
        }
        model.tailscalePollInterval = .milliseconds(20)
        model.startTailscalePolling()
        model.startTailscalePolling()
        // 与上一条同理，等出足够的读再收尾，不按墙钟等
        let deadline = Date().addingTimeInterval(10)
        while probe.readCount < 3 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.stopTailscalePolling()
        #expect(probe.readCount >= 3)
        #expect(probe.maxConcurrent == 1)
    }

    /// 等读数涨到 n，返回等到时的读数。上限的理由同定时读的那两条
    private func readsReaching(_ wanted: Int, on counter: ReadCounter) async -> Int {
        let deadline = Date().addingTimeInterval(10)
        while counter.reads < wanted && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return counter.reads
    }

    @Test func becomingActiveReadsOnceUntilPollingStops() async throws {
        let model = try makeModel()
        let status = try Self.status()
        let counter = ReadCounter()
        model.readTailscale = {
            counter.hit()
            return status
        }
        // 定时读久得等不到，数到的都是回到前台触发的
        model.tailscalePollInterval = .seconds(60)
        model.startTailscalePolling()

        notifications.post(name: NSApplication.didBecomeActiveNotification, object: NSApplication.shared)
        let whilePolling = await readsReaching(1, on: counter)

        model.stopTailscalePolling()
        let stopped = counter.reads
        notifications.post(name: NSApplication.didBecomeActiveNotification, object: NSApplication.shared)
        try await Task.sleep(for: .milliseconds(300))

        #expect(whilePolling == 1)
        #expect(counter.reads == stopped)
    }
}
