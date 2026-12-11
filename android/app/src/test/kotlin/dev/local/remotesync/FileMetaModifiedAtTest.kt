package dev.local.remotesync

import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.Wire
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

/** FileMeta.modifiedAt 的编解码，与 Mac 端是同一组输入与期望值 */
class FileMetaModifiedAtTest {
    private val head = "{\"createdAt\":1733300000000,\"fileName\":\"季度报表.pdf\",\"fileSize\":123,\"id\":\"2b7c9f36-1d4e-4a5b-8c6f-0e1f2a3b4c5d\",\"kind\":\"file\",\"mimeType\":\"application/pdf\""

    private fun header(tail: String): FileMeta =
        FileMeta.fromHeader(Base64.getEncoder().encodeToString((head + tail + "}").toByteArray(Charsets.UTF_8)))

    private fun assertBadRequest(tail: String) {
        val broken = assertThrows(ProtocolError.BadRequest::class.java) { header(tail) }
        assertEquals("请求无效：文件信息无法解析", broken.message)
    }

    @Test
    fun `带 modifiedAt 时解出来的就是它`() {
        assertEquals(1733200000000L, header(",\"modifiedAt\":1733200000000").modifiedAt)
    }

    @Test
    fun `不带 modifiedAt 的旧请求按 0 处理`() {
        assertEquals(0L, header("").modifiedAt)
    }

    @Test
    fun `modifiedAt 是 0 就是 0`() {
        assertEquals(0L, header(",\"modifiedAt\":0").modifiedAt)
    }

    @Test
    fun `modifiedAt 是负数归成 0`() {
        assertEquals(0L, header(",\"modifiedAt\":-5").modifiedAt)
    }

    @Test
    fun `别的没见过的键不影响 modifiedAt`() {
        assertEquals(1733200000000L, header(",\"modifiedAt\":1733200000000,\"future\":true").modifiedAt)
    }

    @Test
    fun `modifiedAt 是 null 是解析失败`() {
        assertBadRequest(",\"modifiedAt\":null")
    }

    @Test
    fun `modifiedAt 是字符串是解析失败`() {
        assertBadRequest(",\"modifiedAt\":\"昨天\"")
    }

    @Test
    fun `modifiedAt 是小数是解析失败`() {
        assertBadRequest(",\"modifiedAt\":1.5")
    }

    @Test
    fun `编码时 modifiedAt 原样写出，读不到时写 0`() {
        val meta = FileMeta(
            "2b7c9f36-1d4e-4a5b-8c6f-0e1f2a3b4c5d", "file", "季度报表.pdf", "application/pdf",
            123, 1733300000000, modifiedAt = 1733200000000,
        )
        val json = String(Wire.encode(meta), Charsets.UTF_8)
        assertTrue(json, json.contains("\"modifiedAt\":1733200000000"))
        assertTrue(String(Wire.encode(meta.copy(modifiedAt = 0)), Charsets.UTF_8).contains("\"modifiedAt\":0"))
    }
}
