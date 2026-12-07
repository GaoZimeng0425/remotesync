package dev.local.remotesync.ui

import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId

class TimeTextTest {
    private val today: LocalDate = LocalDate.of(2026, 12, 5)

    private fun at(date: LocalDate, hour: Int, minute: Int): Long =
        date.atTime(hour, minute).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()

    @Test
    fun `设备列表里的时间：今天写时刻，昨天写昨天，更早写月日，跨年带年份`() {
        assertEquals("09:41", TimeText.listStamp(at(today, 9, 41), today))
        assertEquals("昨天", TimeText.listStamp(at(today.minusDays(1), 23, 5), today))
        assertEquals("11月30日", TimeText.listStamp(at(today.minusDays(5), 8, 0), today))
        assertEquals("2025年12月31日", TimeText.listStamp(at(LocalDate.of(2025, 12, 31), 8, 0), today))
    }

    @Test
    fun `会话里的日期分隔线：今天、昨天，更早写月日`() {
        assertEquals("今天", TimeText.daySeparator(at(today, 1, 0), today))
        assertEquals("昨天", TimeText.daySeparator(at(today.minusDays(1), 1, 0), today))
        assertEquals("12月3日", TimeText.daySeparator(at(today.minusDays(2), 1, 0), today))
    }
}
