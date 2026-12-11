package dev.local.remotesync

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.pm.ProviderInfo
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import dev.local.remotesync.data.modifiedTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowContentResolver
import java.io.File
import java.io.FileNotFoundException

/** modifiedTime 的取值规则：file 方案直接问文件，查询列各用各的 try，查不到是 0 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class SourceModifiedTimeTest {
    private val app get() = RuntimeEnvironment.getApplication() as Context
    private val resolver get() = app.contentResolver
    private val uri get() = Uri.parse("content://modtime/item/1")

    /** 返回固定形状的游标；throwColumns 里的列让那一次查询抛错，演练单次查询的失败 */
    private class FakeProvider(private val host: Context) : ContentProvider() {
        var columns: Array<String> = arrayOf("last_modified")
        var values: Array<Any?> = arrayOf(0L)
        var empty = false
        var throwColumns: Set<String> = emptySet()

        fun attach() {
            ShadowContentResolver.registerProviderInternal("modtime", this)
            attachInfo(
                host,
                ProviderInfo().apply {
                    authority = "modtime"
                    packageName = host.packageName
                    exported = true
                    name = "modtime"
                },
            )
        }

        override fun query(
            uri: Uri,
            projection: Array<out String>?,
            selection: String?,
            selectionArgs: Array<out String>?,
            sortOrder: String?,
        ): Cursor {
            if (projection?.firstOrNull() in throwColumns) throw IllegalStateException("这一列的查询炸了")
            val cursor = MatrixCursor(columns)
            if (!empty) cursor.addRow(values)
            return cursor
        }

        override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor = throw FileNotFoundException("没有这一行：$uri")

        override fun onCreate(): Boolean = true

        override fun getType(uri: Uri): String? = null

        override fun insert(uri: Uri, values: ContentValues?): Uri? = null

        override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

        override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
    }

    @Test
    fun `file 开头的地址取文件自己的修改时间，文件不存在是 0`() {
        val file = File(app.cacheDir, "modtime-源.bin").apply { writeBytes(byteArrayOf(1)) }
        assertTrue("这一套文件系统不支持 setLastModified，用例量不了", file.setLastModified(1577934245000))

        assertEquals(1577934245000L, resolver.modifiedTime(Uri.fromFile(file)))
        assertEquals(0L, resolver.modifiedTime(Uri.fromFile(File(app.cacheDir, "modtime-没有这个文件.bin"))))
    }

    @Test
    fun `文档提供方的 last_modified 是毫秒，取它`() {
        FakeProvider(app).apply {
            columns = arrayOf("last_modified")
            values = arrayOf(1577934245000L)
            attach()
        }
        assertEquals(1577934245000L, resolver.modifiedTime(uri))
    }

    @Test
    fun `媒体库的 date_modified 是秒，乘一千`() {
        FakeProvider(app).apply {
            columns = arrayOf("date_modified")
            values = arrayOf(1577934245L)
            attach()
        }
        assertEquals(1577934245000L, resolver.modifiedTime(uri))
    }

    @Test
    fun `两种列都在时取先查到的 last_modified`() {
        FakeProvider(app).apply {
            columns = arrayOf("last_modified", "date_modified")
            values = arrayOf(1577934245000L, 999L)
            attach()
        }
        assertEquals(1577934245000L, resolver.modifiedTime(uri))
    }

    @Test
    fun `游标是空的、没有这一列、值是零或者负数，都是 0`() {
        val provider = FakeProvider(app).apply {
            columns = arrayOf("last_modified")
            values = arrayOf(1577934245000L)
            attach()
        }
        assertEquals(1577934245000L, resolver.modifiedTime(uri))

        provider.empty = true
        assertEquals("游标是空的", 0L, resolver.modifiedTime(uri))

        provider.empty = false
        provider.columns = arrayOf("_display_name")
        provider.values = arrayOf("名字")
        assertEquals("没有这两列", 0L, resolver.modifiedTime(uri))

        provider.columns = arrayOf("last_modified")
        provider.values = arrayOf(0L)
        assertEquals("值是零", 0L, resolver.modifiedTime(uri))

        provider.values = arrayOf(-5L)
        assertEquals("值是负数", 0L, resolver.modifiedTime(uri))
    }

    @Test
    fun `一次查询抛错只算那一列查不到，另一列接着查`() {
        val provider = FakeProvider(app).apply {
            columns = arrayOf("last_modified", "date_modified")
            values = arrayOf(1L, 1577934245L)
            throwColumns = setOf("last_modified")
            attach()
        }
        assertEquals(1577934245000L, resolver.modifiedTime(uri))

        provider.throwColumns = setOf("last_modified", "date_modified")
        assertEquals("两次都抛错", 0L, resolver.modifiedTime(uri))
    }
}
