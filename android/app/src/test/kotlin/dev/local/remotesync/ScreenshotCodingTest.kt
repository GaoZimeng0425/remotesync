package dev.local.remotesync

import dev.local.remotesync.data.FetchResponse
import dev.local.remotesync.data.Screenshot
import dev.local.remotesync.data.ScreenshotPage
import dev.local.remotesync.data.Wire
import kotlinx.serialization.SerializationException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 截图三个线上类型的编解码。输入与期望值和 Mac 端是同一组，一个字符都不能改 */
class ScreenshotCodingTest {

    @Test
    fun `Screenshot 编码成字面量再解码逐字段一致，缺 width 解不出来`() {
        val json =
            """{"id":"7","fileName":"Screenshot_2026-12-10-03-58-12.png","mimeType":"image/png","fileSize":123456,"createdAt":1733300000000,"width":3408,"height":2272}"""
        val screenshot = Screenshot(
            id = "7",
            fileName = "Screenshot_2026-12-10-03-58-12.png",
            mimeType = "image/png",
            fileSize = 123_456,
            createdAt = 1_733_300_000_000,
            width = 3408,
            height = 2272,
        )
        assertEquals(json, Wire.encode(screenshot).decodeToString())

        val decoded = Wire.decode<Screenshot>(json.toByteArray())
        assertEquals("7", decoded.id)
        assertEquals("Screenshot_2026-12-10-03-58-12.png", decoded.fileName)
        assertEquals("image/png", decoded.mimeType)
        assertEquals(123_456L, decoded.fileSize)
        assertEquals(1_733_300_000_000L, decoded.createdAt)
        assertEquals(3408, decoded.width)
        assertEquals(2272, decoded.height)

        val missingWidth =
            """{"id":"7","fileName":"a.png","mimeType":"image/png","fileSize":1,"createdAt":1733300000000,"height":2}"""
        val broken = runCatching { Wire.decode<Screenshot>(missingWidth.toByteArray()) }
        assertTrue(broken.exceptionOrNull() is SerializationException)
    }

    @Test
    fun `ScreenshotPage 解出来两条顺序不变，空表解出来是空的`() {
        val json =
            """{"items":[{"id":"9","fileName":"b.png","mimeType":"image/png","fileSize":2,"createdAt":1733300001000,"width":10,"height":20},{"id":"8","fileName":"a.jpg","mimeType":"image/jpeg","fileSize":1,"createdAt":1733300000000,"width":1,"height":2}]}"""
        val page = Wire.decode<ScreenshotPage>(json.toByteArray())
        assertEquals(2, page.items.size)
        assertEquals("9", page.items[0].id)
        assertEquals("b.png", page.items[0].fileName)
        assertEquals("image/png", page.items[0].mimeType)
        assertEquals(2L, page.items[0].fileSize)
        assertEquals(1_733_300_001_000L, page.items[0].createdAt)
        assertEquals(10, page.items[0].width)
        assertEquals(20, page.items[0].height)
        assertEquals("8", page.items[1].id)
        assertEquals("a.jpg", page.items[1].fileName)
        assertEquals("image/jpeg", page.items[1].mimeType)
        assertEquals(1L, page.items[1].fileSize)
        assertEquals(1_733_300_000_000L, page.items[1].createdAt)
        assertEquals(1, page.items[1].width)
        assertEquals(2, page.items[1].height)

        assertEquals(0, Wire.decode<ScreenshotPage>("""{"items":[]}""".toByteArray()).items.size)
    }

    @Test
    fun `FetchResponse 解出来是原来的串`() {
        val json = """{"id":"6f9619ff-8b86-d011-b42d-00c04fc964ff"}"""
        assertEquals("6f9619ff-8b86-d011-b42d-00c04fc964ff", Wire.decode<FetchResponse>(json.toByteArray()).id)
    }
}
