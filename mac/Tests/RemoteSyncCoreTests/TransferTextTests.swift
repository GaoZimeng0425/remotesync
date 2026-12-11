import Foundation
import Testing
@testable import RemoteSyncCore

/// 不用系统的字节格式化器：它在中文环境下和 Android 对不上。和 Android 是同一组输入与期望值
@Suite struct TransferTextTests {
    @Test func speedStepsUpByOneThousand() {
        #expect(Formatters.speed(0) == "0 B/s")
        #expect(Formatters.speed(1) == "1 B/s")
        #expect(Formatters.speed(512.4) == "512 B/s")
        #expect(Formatters.speed(512.6) == "513 B/s")
        #expect(Formatters.speed(999.4) == "999 B/s")
        #expect(Formatters.speed(1000) == "1.0 KB/s")
        #expect(Formatters.speed(1500) == "1.5 KB/s")
        #expect(Formatters.speed(9949) == "9.9 KB/s")
        #expect(Formatters.speed(9950) == "10 KB/s")
        #expect(Formatters.speed(230000) == "230 KB/s")
        #expect(Formatters.speed(999499) == "999 KB/s")
        #expect(Formatters.speed(999500) == "1.0 MB/s")
        #expect(Formatters.speed(2400000) == "2.4 MB/s")
        #expect(Formatters.speed(12345678) == "12 MB/s")
        #expect(Formatters.speed(999500000) == "1.0 GB/s")
        #expect(Formatters.speed(1234567890123) == "1234 GB/s")
    }

    @Test func remainingRoundsToWholeSecondsAndBuckets() {
        #expect(Formatters.remaining(0) == "还要几秒")
        #expect(Formatters.remaining(5) == "还要几秒")
        #expect(Formatters.remaining(9.4) == "还要几秒")
        #expect(Formatters.remaining(9.5) == "还要约 10 秒")
        #expect(Formatters.remaining(45) == "还要约 45 秒")
        #expect(Formatters.remaining(59.4) == "还要约 59 秒")
        #expect(Formatters.remaining(59.5) == "还要约 1 分")
        #expect(Formatters.remaining(80) == "还要约 1 分 20 秒")
        #expect(Formatters.remaining(120) == "还要约 2 分")
        #expect(Formatters.remaining(3599.4) == "还要约 59 分 59 秒")
        #expect(Formatters.remaining(3599.5) == "还要 1 小时以上")
        #expect(Formatters.remaining(3600) == "还要 1 小时以上")
        #expect(Formatters.remaining(.infinity) == "还要 1 小时以上")
    }

    @Test func transferLineJoinsOnlyThePartsThatExist() {
        #expect(Formatters.transferLine(fraction: 0.42, bytesPerSecond: 2400000, remainingSeconds: 80) == "42% · 2.4 MB/s · 还要约 1 分 20 秒")
        #expect(Formatters.transferLine(fraction: 0.42, bytesPerSecond: nil, remainingSeconds: nil) == "42%")
        #expect(Formatters.transferLine(fraction: 0.42, bytesPerSecond: 2400000, remainingSeconds: nil) == "42% · 2.4 MB/s")
        #expect(Formatters.transferLine(fraction: 0.07, bytesPerSecond: 1500, remainingSeconds: 5) == "7% · 1.5 KB/s · 还要几秒")
    }
}
