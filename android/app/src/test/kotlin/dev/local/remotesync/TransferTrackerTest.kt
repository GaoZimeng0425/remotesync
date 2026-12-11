package dev.local.remotesync

import dev.local.remotesync.data.TransferRate
import dev.local.remotesync.data.TransferTracker
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** 与 Mac 的 TransferTrackerTests 是同一组用例：输入和期望值两端一致，时间全部注入 */
class TransferTrackerTest {
    @Test
    fun `开传那一刻算不出速度`() {
        val rate = TransferRate(0)
        assertNull(rate.bytesPerSecond(0))
    }

    @Test
    fun `开传半秒时样本跨度不满 1 秒算不出速度`() {
        val rate = TransferRate(0)
        rate.record(500, 500)
        assertNull(rate.bytesPerSecond(500))
    }

    @Test
    fun `匀速时速度是字节数除以秒数，剩余是没传的除以速度`() {
        val rate = TransferRate(0)
        rate.record(1000, 1000)
        rate.record(2000, 2000)
        assertEquals(1000.0, rate.bytesPerSecond(2000)!!, 1e-9)
        assertEquals(8.0, rate.remainingSeconds(10000, 2000)!!, 1e-9)
    }

    @Test
    fun `速度跟着快慢变，不是开传以来的平均`() {
        val rate = TransferRate(0)
        rate.record(1000, 1000)
        rate.record(2000, 2000)
        rate.record(3000, 3000)
        rate.record(6000, 4000)
        rate.record(9000, 5000)
        assertEquals(1800.0, rate.bytesPerSecond(5000)!!, 1e-9)
        rate.record(12000, 6000)
        rate.record(15000, 7000)
        rate.record(18000, 8000)
        assertEquals(3000.0, rate.bytesPerSecond(8000)!!, 1e-9)
    }

    @Test
    fun `速度只取最近 5 秒窗口里的样本`() {
        val rate = TransferRate(0)
        for (second in 0..6) rate.record(second * 1000L, second * 1000L)
        rate.record(9000, 7000)
        rate.record(12000, 8000)
        rate.record(15000, 9000)
        rate.record(18000, 10000)
        assertEquals(2600.0, rate.bytesPerSecond(10000)!!, 1e-9)
    }

    @Test
    fun `已经传完时剩余是零`() {
        val rate = TransferRate(0)
        rate.record(1000, 1000)
        assertEquals(0.0, rate.remainingSeconds(1000, 1000)!!, 1e-9)
    }

    @Test
    fun `窗口里只有起点一个样本时算不出速度`() {
        val rate = TransferRate(0)
        assertNull(rate.bytesPerSecond(3000))
    }

    @Test
    fun `整百分比变大传完或距上次上报满 1 秒才上报`() {
        val tracker = TransferTracker(0)
        assertNull(tracker.feed(400, 100_000, 400))
        val atOnePercent = tracker.feed(1000, 100_000, 500)!!
        assertEquals(0.01f, atOnePercent.fraction)
        assertNull(tracker.feed(1400, 100_000, 700))
        assertNull(tracker.feed(1700, 100_000, 1499))
        val oneSecondLater = tracker.feed(1800, 100_000, 1500)!!
        assertEquals(0.018f, oneSecondLater.fraction)
        assertNotNull(oneSecondLater.bytesPerSecond)
        assertNotNull(oneSecondLater.remainingSeconds)
        val finished = tracker.feed(100_000, 100_000, 1600)!!
        assertEquals(1f, finished.fraction)
    }

    @Test
    fun `总长是 0 的时候不上报也不崩`() {
        assertNull(TransferTracker(0).feed(0, 0, 0))
    }

    @Test
    fun `上报里带速度和剩余时间，算不出时是空`() {
        val early = TransferTracker(0)
        val atOnePercent = early.feed(1000, 10_000, 500)!!
        assertNull(atOnePercent.bytesPerSecond)
        assertNull(atOnePercent.remainingSeconds)

        val steady = TransferTracker(0)
        val sample = steady.feed(3600, 10_000, 1200)!!
        assertEquals(3000.0, sample.bytesPerSecond!!, 1e-9)
        assertEquals(2.133333, sample.remainingSeconds!!, 1e-6)
    }
}
