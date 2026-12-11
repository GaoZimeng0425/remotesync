import Foundation
import Testing
@testable import RemoteSyncCore

/// 时间全部注入，和 Android 的 TransferTrackerTest 是同一组输入与期望值
@Suite struct TransferTrackerTests {
    @Test func speedIsNilAtTheStartingMoment() {
        let rate = TransferRate(startedAt: 0)
        #expect(rate.bytesPerSecond(at: 0) == nil)
    }

    @Test func speedIsNilWhileTheSpanIsUnderOneSecond() {
        var rate = TransferRate(startedAt: 0)
        rate.record(sent: 500, at: 0.5)
        #expect(rate.bytesPerSecond(at: 0.5) == nil)
    }

    @Test func steadySamplesGiveSpeedAndRemaining() {
        var rate = TransferRate(startedAt: 0)
        rate.record(sent: 1000, at: 1)
        rate.record(sent: 2000, at: 2)
        #expect(rate.bytesPerSecond(at: 2) == 1000)
        #expect(rate.remainingSeconds(total: 10000, at: 2) == 8)
    }

    @Test func speedFollowsTheRecentSamplesNotTheOverallAverage() {
        var rate = TransferRate(startedAt: 0)
        for (time, sent) in [(0.0, Int64(0)), (1, Int64(1000)), (2, Int64(2000)), (3, Int64(3000)), (4, Int64(6000)), (5, Int64(9000))] {
            rate.record(sent: sent, at: time)
        }
        #expect(rate.bytesPerSecond(at: 5) == 1800)
        rate.record(sent: 12000, at: 6)
        rate.record(sent: 15000, at: 7)
        rate.record(sent: 18000, at: 8)
        #expect(rate.bytesPerSecond(at: 8) == 3000)
    }

    @Test func windowDropsSamplesOlderThanFiveSeconds() {
        var rate = TransferRate(startedAt: 0)
        for second in 0 ... 6 {
            rate.record(sent: Int64(second) * 1000, at: TimeInterval(second))
        }
        rate.record(sent: 9000, at: 7)
        rate.record(sent: 12000, at: 8)
        rate.record(sent: 15000, at: 9)
        rate.record(sent: 18000, at: 10)
        // 窗口里最老的是 5 秒那个，不是开传那个
        #expect(rate.bytesPerSecond(at: 10) == 2600)
    }

    @Test func remainingIsZeroWhenEverythingIsSent() {
        var rate = TransferRate(startedAt: 0)
        rate.record(sent: 1000, at: 1)
        #expect(rate.remainingSeconds(total: 1000, at: 1) == 0)
    }

    @Test func singleSampleGivesNoSpeed() {
        let rate = TransferRate(startedAt: 0)
        #expect(rate.bytesPerSecond(at: 3) == nil)
    }

    @Test func feedReportsOnlyWhenWorthShowing() {
        var tracker = TransferTracker(startedAt: 0)
        let total: Int64 = 100_000
        #expect(tracker.feed(sent: 400, total: total, at: 0.4) == nil)
        let first = tracker.feed(sent: 1000, total: total, at: 0.5)
        #expect(first?.fraction == 0.01)
        #expect(tracker.feed(sent: 1400, total: total, at: 0.7) == nil)
        #expect(tracker.feed(sent: 1700, total: total, at: 1.499) == nil)
        let second = tracker.feed(sent: 1800, total: total, at: 1.5)
        #expect(second?.fraction == 0.018)
        #expect(second?.bytesPerSecond != nil)
        #expect(second?.remainingSeconds != nil)
        // 传完了一定上报
        let last = tracker.feed(sent: 100_000, total: total, at: 1.6)
        #expect(last?.fraction == 1)
    }

    @Test func feedStaysQuietWhenNothingCanBeSent() {
        var tracker = TransferTracker(startedAt: 0)
        #expect(tracker.feed(sent: 0, total: 0, at: 0) == nil)
    }

    @Test func reportsCarrySpeedAndRemainingOnceTheyExist() throws {
        var tracker = TransferTracker(startedAt: 0)
        let early = tracker.feed(sent: 1000, total: 10000, at: 0.5)
        #expect(early?.bytesPerSecond == nil)
        #expect(early?.remainingSeconds == nil)
        let later = tracker.feed(sent: 3600, total: 10000, at: 1.2)
        #expect(later?.bytesPerSecond == 3000)
        let remaining = try #require(later?.remainingSeconds)
        #expect(abs(remaining - 2.133333) < 0.000001)
    }
}
