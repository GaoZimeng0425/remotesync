package dev.local.remotesync

import dev.local.remotesync.data.TransferText
import org.junit.Assert.assertEquals
import org.junit.Test

/** 与 Mac 的 Formatters 是同一组用例：写出的字两端逐字一致 */
class TransferTextTest {
    @Test
    fun `速度按 1000 进位，不满 10 带一位小数，10 以上和 B 不带小数`() {
        assertEquals("0 B/s", TransferText.speed(0.0))
        assertEquals("1 B/s", TransferText.speed(1.0))
        assertEquals("512 B/s", TransferText.speed(512.4))
        assertEquals("513 B/s", TransferText.speed(512.6))
        assertEquals("999 B/s", TransferText.speed(999.4))
        assertEquals("1.0 KB/s", TransferText.speed(1000.0))
        assertEquals("1.5 KB/s", TransferText.speed(1500.0))
        assertEquals("9.9 KB/s", TransferText.speed(9949.0))
        assertEquals("10 KB/s", TransferText.speed(9950.0))
        assertEquals("230 KB/s", TransferText.speed(230000.0))
        assertEquals("999 KB/s", TransferText.speed(999499.0))
        assertEquals("1.0 MB/s", TransferText.speed(999500.0))
        assertEquals("2.4 MB/s", TransferText.speed(2400000.0))
        assertEquals("12 MB/s", TransferText.speed(12345678.0))
        assertEquals("1.0 GB/s", TransferText.speed(999500000.0))
        assertEquals("1234 GB/s", TransferText.speed(1234567890123.0))
    }

    @Test
    fun `剩余时间先取整到秒再分档`() {
        assertEquals("还要几秒", TransferText.remaining(0.0))
        assertEquals("还要几秒", TransferText.remaining(5.0))
        assertEquals("还要几秒", TransferText.remaining(9.4))
        assertEquals("还要约 10 秒", TransferText.remaining(9.5))
        assertEquals("还要约 45 秒", TransferText.remaining(45.0))
        assertEquals("还要约 59 秒", TransferText.remaining(59.4))
        assertEquals("还要约 1 分", TransferText.remaining(59.5))
        assertEquals("还要约 1 分 20 秒", TransferText.remaining(80.0))
        assertEquals("还要约 2 分", TransferText.remaining(120.0))
        assertEquals("还要约 59 分 59 秒", TransferText.remaining(3599.4))
        assertEquals("还要 1 小时以上", TransferText.remaining(3599.5))
        assertEquals("还要 1 小时以上", TransferText.remaining(3600.0))
        assertEquals("还要 1 小时以上", TransferText.remaining(Double.POSITIVE_INFINITY))
    }

    @Test
    fun `整行把算得出的段用间隔号连起来`() {
        assertEquals("42% · 2.4 MB/s · 还要约 1 分 20 秒", TransferText.line(0.42f, 2400000.0, 80.0))
        assertEquals("42%", TransferText.line(0.42f, null, null))
        assertEquals("42% · 2.4 MB/s", TransferText.line(0.42f, 2400000.0, null))
        assertEquals("7% · 1.5 KB/s · 还要几秒", TransferText.line(0.07f, 1500.0, 5.0))
    }
}
