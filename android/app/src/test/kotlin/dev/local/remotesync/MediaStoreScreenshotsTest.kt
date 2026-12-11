package dev.local.remotesync

import android.content.ContentProvider
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.MediaStore
import dev.local.remotesync.data.ScreenshotQuery
import dev.local.remotesync.media.MediaStoreScreenshots
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream

/** 媒体库里截图目录的查询、缩略图与原图拷贝。媒体库是登记进 ContentResolver 的假提供方 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33])
class MediaStoreScreenshotsTest {
    private val app get() = RuntimeEnvironment.getApplication()
    private val directory get() = File(app.cacheDir, "media-store-截图")
    private lateinit var media: FakeMediaStore
    private lateinit var source: MediaStoreScreenshots

    @Before
    fun setUp() {
        directory.deleteRecursively()
        directory.mkdirs()
        media = FakeMediaStore(app)
        media.attach()
        source = MediaStoreScreenshots(app.contentResolver)
    }

    @After
    fun tearDown() {
        directory.deleteRecursively()
    }

    /** 在假媒体库里登记一行，图片文件真的躺在 cacheDir 里，宽高与拍摄时间可指定 */
    private fun add(
        id: Long,
        path: String,
        dateTaken: Long,
        dateAdded: Long = dateTaken / 1000 - 60,
        dateModified: Long = 0,
        width: Int = 100,
        height: Int = 50,
        mime: String = "image/png",
        name: String = "S$id.png",
        bytes: ByteArray? = null,
    ): FakeMediaStore.Row {
        val file = File(directory, "$id.img")
        if (bytes != null) file.writeBytes(bytes) else FileOutputStream(file).use { it.write(1) }
        val row = FakeMediaStore.Row(
            id = id, file = file, name = name, mime = mime,
            size = file.length(), dateTaken = dateTaken, dateAdded = dateAdded, dateModified = dateModified,
            path = path, width = width, height = height,
        )
        media.add(row)
        return row
    }

    private fun <T> run(body: suspend () -> T): T = runBlocking { body() }

    @Test
    fun `列表要两个目录下和子目录里的，带斜杠不带斜杠都认，别的目录不要`() {
        add(id = 1, path = "DCIM/Screenshots/", dateTaken = 3_000)
        add(id = 2, path = "Pictures/Screenshots", dateTaken = 2_000)
        add(id = 3, path = "DCIM/Screenshots/2026-12/", dateTaken = 1_000)
        add(id = 4, path = "DCIM/Camera/", dateTaken = 4_000)
        add(id = 5, path = "Download/Screenshots/", dateTaken = 5_000)

        val recent = run { source.recent() }

        assertEquals(listOf("1", "2", "3"), recent.map { it.id })
        assertEquals("S1.png", recent[0].fileName)
        assertEquals("image/png", recent[0].mimeType)
    }

    @Test
    fun `新的在前，超过二十条只要二十条`() {
        // 拍摄时间两两相同：同一点的按编号大的在前
        for (i in 1..22) add(id = i.toLong(), path = "DCIM/Screenshots/", dateTaken = i / 2L)

        val recent = run { source.recent() }

        assertEquals(20, recent.size)
        assertEquals(listOf("22", "21", "20"), recent.take(3).map { it.id })
        assertEquals(11L, recent.first().createdAt)
        assertEquals("3", recent.last().id)
    }

    @Test
    fun `datetaken 拿不到时用入库时间，宽高缺的时候解一次边界补上`() {
        val bytes = jpegBytes(30, 40)
        add(id = 7, path = "DCIM/Screenshots/", dateTaken = 0, dateAdded = 1_733_300_000, width = 0, height = 0, bytes = bytes)
        // 只缺宽的时候高也要对得上
        add(id = 8, path = "DCIM/Screenshots/", dateTaken = 0, dateAdded = 1_733_300_000, width = 0, height = 40, bytes = bytes)

        val recent = run { source.recent() }

        assertEquals(listOf("8", "7"), recent.map { it.id })
        for (screenshot in recent) {
            assertEquals(1_733_300_000_000L, screenshot.createdAt)
            assertEquals(30, screenshot.width)
            assertEquals(40, screenshot.height)
        }
    }

    @Test
    fun `缩略图把大图缩到最长边五百一十二，是能解回去的 JPEG`() {
        val bytes = jpegBytes(3408, 2272)
        add(id = 9, path = "DCIM/Screenshots/", dateTaken = 1_000, bytes = bytes)

        val thumbnail = run { source.thumbnail("9") }

        assertNotNull(thumbnail)
        assertJpegHeader(thumbnail!!)
        val decoded = BitmapFactory.decodeByteArray(thumbnail, 0, thumbnail.size)
        assertNotNull(decoded)
        assertEquals(512, maxOf(decoded!!.width, decoded.height))
    }

    @Test
    fun `本来就不到五百一十二的图不放大，开头还是 JPEG`() {
        val bytes = jpegBytes(100, 50)
        add(id = 10, path = "Pictures/Screenshots/", dateTaken = 1_000, bytes = bytes)

        val thumbnail = run { source.thumbnail("10") }

        assertNotNull(thumbnail)
        assertJpegHeader(thumbnail!!)
        val decoded = BitmapFactory.decodeByteArray(thumbnail, 0, thumbnail.size)
        assertNotNull(decoded)
        assertEquals(100, decoded!!.width)
        assertEquals(50, decoded.height)
    }

    @Test
    fun `正好五百一十二的图照旧是五百一十二`() {
        add(id = 15, path = "DCIM/Screenshots/", dateTaken = 1_000, bytes = jpegBytes(512, 300))

        val thumbnail = run { source.thumbnail("15") }

        val decoded = BitmapFactory.decodeByteArray(thumbnail, 0, thumbnail!!.size)
        assertNotNull(decoded)
        assertEquals(512, decoded!!.width)
        assertEquals(300, decoded.height)
    }

    @Test
    fun `找不到的编号缩略图是空、find 是空、copyOriginal 返回 false`() {
        add(id = 11, path = "DCIM/Screenshots/", dateTaken = 1_000)
        val target = File(directory, "copy.img")

        run {
            assertNull(source.thumbnail("999"))
            assertNull(source.find("999"))
            assertFalse(source.copyOriginal("999", target))
        }
        assertFalse(target.exists())
    }

    @Test
    fun `copyOriginal 写出来的字节和原图一样`() {
        val bytes = jpegBytes(60, 40)
        add(id = 12, path = "DCIM/Screenshots/", dateTaken = 1_000, bytes = bytes)
        val target = File(directory, "copy.img")

        val copied = run { source.copyOriginal("12", target) }

        assertTrue(copied)
        assertArrayEquals(bytes, target.readBytes())
        val found = run { source.find("12") }
        assertEquals("12", found!!.id)
        assertEquals("S12.png", found.fileName)
        assertEquals("image/png", found.mimeType)
        assertEquals(bytes.size.toLong(), found.fileSize)
    }

    @Test
    fun `copyOriginal 拷出来的副本带着库里的修改时间`() {
        val bytes = jpegBytes(50, 30)
        add(id = 16, path = "DCIM/Screenshots/", dateTaken = 1_000, dateModified = 1577934245, bytes = bytes)
        val target = File(directory, "copy.img")

        val copied = run { source.copyOriginal("16", target) }

        assertTrue(copied)
        assertArrayEquals(bytes, target.readBytes())
        assertEquals(1577934245000L, target.lastModified())
    }

    @Test
    fun `别的目录里的照片按编号也取不到，缩略图、find、copyOriginal 都当没有这一张`() {
        val bytes = jpegBytes(80, 60)
        add(id = 13, path = "DCIM/Camera/", dateTaken = 1_000, bytes = bytes)
        add(id = 14, path = "Download/Screenshots/", dateTaken = 1_000, bytes = bytes)
        val target = File(directory, "copy.img")

        val found = run {
            listOf(
                source.thumbnail("13"),
                source.find("13"),
                source.thumbnail("14"),
                source.find("14"),
                source.copyOriginal("13", target),
                source.copyOriginal("14", target),
            )
        }

        assertEquals(listOf(null, null, null, null, false, false), found)
        assertFalse(target.exists())
    }

    /** 造一张真的 JPEG，放在 cacheDir 下给假媒体库的 openFile 用 */
    private fun jpegBytes(width: Int, height: Int): ByteArray {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        bitmap.eraseColor(android.graphics.Color.RED)
        val output = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 90, output)
        bitmap.recycle()
        return output.toByteArray()
    }

    private fun assertJpegHeader(bytes: ByteArray) {
        assertTrue("缩略图开头应是 ff d8，实际 ${bytes[0]} ${bytes[1]}", bytes[0] == 0xFF.toByte() && bytes[1] == 0xD8.toByte())
    }
}
