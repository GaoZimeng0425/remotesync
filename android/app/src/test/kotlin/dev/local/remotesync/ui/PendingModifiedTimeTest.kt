package dev.local.remotesync.ui

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.pm.ProviderInfo
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.newId
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowContentResolver
import java.io.File

/** 分享进来和回形针选出的地址经 addAttachments 拷成暂存文件，暂存文件带着原修改时间 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class PendingModifiedTimeTest {
    private val app get() = RuntimeEnvironment.getApplication() as Context
    private val graph get() = testGraph()
    private val uri get() = Uri.parse("content://modtime/item/1")

    /** 能读出字节、查询返回固定形状游标的提供方。列和值由用例配置 */
    private class FakeProvider(private val host: Context) : ContentProvider() {
        var columns: Array<String> = arrayOf(OpenableColumns.DISPLAY_NAME)
        var values: Array<Any?> = arrayOf("文件.bin")
        lateinit var file: File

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
            val cursor = MatrixCursor(columns)
            cursor.addRow(values)
            return cursor
        }

        override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor =
            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)

        override fun onCreate(): Boolean = true

        override fun getType(uri: Uri): String? = null

        override fun insert(uri: Uri, values: ContentValues?): Uri? = null

        override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

        override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
    }

    /** addAttachments 在主线程收尾，拷贝在 IO 上：空转主线程加轮询等它做完 */
    private fun awaitPending(viewModel: AppViewModel, peerId: String, count: Int) {
        val deadline = System.currentTimeMillis() + 10_000
        while (viewModel.attachments.value[peerId]?.size != count) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            if (System.currentTimeMillis() > deadline) throw AssertionError("待发送的附件一直没有出现")
            Thread.sleep(20)
        }
        Shadows.shadowOf(Looper.getMainLooper()).idle()
    }

    @Test
    fun `游标带着 date_modified 时，暂存文件拿到原修改时间`() {
        val peer = graph.peers.upsert(Peer(newId(), "麦Book", "127.0.0.1", 1, "t"))
        val source = File(app.cacheDir, "modtime-分享源.bin").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        FakeProvider(app).apply {
            file = source
            columns = arrayOf(OpenableColumns.DISPLAY_NAME, "date_modified")
            values = arrayOf("旧照片.jpg", 1577934245L)
            attach()
        }
        val viewModel = testViewModel()

        viewModel.addAttachments(peer.id, listOf(uri))
        awaitPending(viewModel, peer.id, 1)

        val pending = requireNotNull(viewModel.attachments.value[peer.id]).single()
        assertEquals("旧照片.jpg", pending.name)
        assertEquals(1577934245000L, pending.file.lastModified())
    }

    @Test
    fun `游标里没有这一列时，暂存文件的时间就是拷完的现在`() {
        val peer = graph.peers.upsert(Peer(newId(), "麦Book", "127.0.0.1", 1, "t"))
        val source = File(app.cacheDir, "modtime-分享源.bin").apply { writeBytes(byteArrayOf(4, 5)) }
        FakeProvider(app).apply {
            file = source
            columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
            values = arrayOf("没有时间的.jpg", 2L)
            attach()
        }
        val viewModel = testViewModel()

        viewModel.addAttachments(peer.id, listOf(uri))
        awaitPending(viewModel, peer.id, 1)

        val pending = requireNotNull(viewModel.attachments.value[peer.id]).single()
        assertNotNull(pending.file.readBytes())
        val age = System.currentTimeMillis() - pending.file.lastModified()
        assertTrue("暂存文件的修改时间离现在 $age 毫秒，应当是刚拷完", age in 0..60_000)
    }
}
