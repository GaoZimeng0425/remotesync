package dev.local.remotesync

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.Looper
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.newId
import dev.local.remotesync.ui.AppViewModel
import dev.local.remotesync.ui.PendingAttachment
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import java.io.File

/**
 * 系统分享入口：清单能不能接到 SEND、Intent 怎么解析、share 落到哪个会话。
 * Robolectric 读的是应用真实的合并清单，清单改坏了清单解析这组会红。
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class ShareIntentTest {

    // 清单解析

    private fun resolving(action: String, type: String): List<String> {
        val intent = Intent(action).setTypeAndNormalize(type)
        return RuntimeEnvironment.getApplication().packageManager
            .queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
            .map { it.activityInfo.name }
    }

    @Test
    fun `SEND 配图片类型解析到主界面`() {
        assertEquals(listOf(MainActivity::class.java.name), resolving(Intent.ACTION_SEND, "image/png"))
    }

    @Test
    fun `SEND 配纯文字类型解析到主界面`() {
        assertEquals(listOf(MainActivity::class.java.name), resolving(Intent.ACTION_SEND, "text/plain"))
    }

    @Test
    fun `SEND_MULTIPLE 配任意类型解析到主界面`() {
        assertEquals(listOf(MainActivity::class.java.name), resolving(Intent.ACTION_SEND_MULTIPLE, "*/*"))
    }

    @Test
    fun `VIEW 不解析到主界面`() {
        // 对照：同一个查法查分享查得到，VIEW 查不到才算数
        assertEquals(listOf(MainActivity::class.java.name), resolving(Intent.ACTION_SEND, "image/png"))
        assertTrue(resolving(Intent.ACTION_VIEW, "image/*").none { it == MainActivity::class.java.name })
    }

    // Intent 解析

    @Test
    fun `SEND 带单个文件`() {
        val uri = Uri.parse("content://media/images/1")
        val intent = Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, uri)
        val shared = intent.sharedContent()
        assertEquals(listOf(uri), shared?.uris)
        assertNull(shared?.text)
    }

    @Test
    fun `SEND_MULTIPLE 保留文件顺序`() {
        val first = Uri.parse("content://media/images/1")
        val second = Uri.parse("content://media/images/2")
        val intent = Intent(Intent.ACTION_SEND_MULTIPLE).putExtra(Intent.EXTRA_STREAM, arrayListOf(first, second))
        assertEquals(listOf(first, second), intent.sharedContent()?.uris)
    }

    @Test
    fun `SEND 带文字`() {
        val intent = Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_TEXT, "看看这个链接")
        val shared = intent.sharedContent()
        assertEquals(emptyList<Uri>(), shared?.uris)
        assertEquals("看看这个链接", shared?.text)
    }

    @Test
    fun `SEND 的 EXTRA_STREAM 塞了列表也读出来`() {
        val uri = Uri.parse("content://media/images/1")
        val intent = Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, arrayListOf(uri))
        assertEquals(listOf(uri), intent.sharedContent()?.uris)
    }

    @Test
    fun `主入口的 Intent 不算分享`() {
        assertNull(Intent(Intent.ACTION_MAIN).sharedContent())
    }

    @Test
    fun `两样都没有不算分享`() {
        assertNull(Intent(Intent.ACTION_SEND).sharedContent())
    }

    @Test
    fun `只有空白文字不算分享`() {
        val intent = Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_TEXT, "   ")
        assertNull(intent.sharedContent())
    }

    // 入口行为

    private fun graph(): Graph = (RuntimeEnvironment.getApplication() as RemoteSyncApp).graph

    /** 先配对再建 ViewModel，默认选中才有目标会话 */
    private fun pairedViewModel(): Pair<AppViewModel, Peer> {
        val graph = graph()
        val mac = graph.peers.upsert(
            Peer(
                id = "share-peer-mac",
                name = "麦Book Pro",
                host = "mbp-abc123.tail-net.ts.net.",
                port = 57290,
                token = "share-token-mac",
            )
        )
        return AppViewModel(graph) to mac
    }

    @Test
    fun `share 落到已配对设备并保存文字`() {
        val (viewModel, mac) = pairedViewModel()
        assertEquals(mac.id, viewModel.share(emptyList(), "分享的一段文字"))
        assertEquals("分享的一段文字", viewModel.sharedText.value[mac.id])
    }

    @Test
    fun `takeSharedText 取走后第二次是 null`() {
        val (viewModel, mac) = pairedViewModel()
        viewModel.share(emptyList(), "只并入一次的文字")
        assertEquals("只并入一次的文字", viewModel.takeSharedText(mac.id))
        assertNull(viewModel.takeSharedText(mac.id))
    }

    @Test
    fun `share 的文件进待发送且内容不变`() {
        val (viewModel, mac) = pairedViewModel()
        val source = File(graph().app.cacheDir, "share-source.txt").apply { writeText("分享的文件内容") }
        assertEquals(mac.id, viewModel.share(listOf(Uri.fromFile(source)), null))
        val attachment = awaitAttachment(viewModel, mac.id)
        assertEquals("share-source.txt", attachment.name)
        assertTrue(attachment.file.readBytes().contentEquals(source.readBytes()))
    }

    @Test
    fun `没有已配对设备时分享被丢弃`() {
        val viewModel = AppViewModel(graph())
        assertNull(viewModel.share(emptyList(), "文字"))
        assertNull(viewModel.share(listOf(Uri.parse("content://media/images/1")), null))
        assertTrue(viewModel.sharedText.value.isEmpty())
    }

    @Test
    fun `同一个会话连着打开两次是两次不同的请求`() {
        val first = OpenRequest("share-peer-mac")
        val second = OpenRequest("share-peer-mac")
        assertEquals("share-peer-mac", second.peerId)
        assertNotEquals(first, second)
    }

    @Test
    fun `选中的设备优先于第一台`() {
        val graph = graph()
        graph.peers.upsert(
            Peer(id = "share-peer-first", name = "第一台", host = "first.tail-net.ts.net.", port = 57290, token = "share-token-first"),
        )
        val second = graph.peers.upsert(
            Peer(id = "share-peer-second", name = "第二台", host = "second.tail-net.ts.net.", port = 57290, token = "share-token-second"),
        )
        val viewModel = AppViewModel(graph)
        viewModel.select(second.id)
        assertEquals(second.id, viewModel.share(emptyList(), "文字"))
    }

    @Test
    fun `连着分享两段文字，待并入的是接在一起的`() {
        val (viewModel, mac) = pairedViewModel()
        viewModel.share(emptyList(), "第一段")
        viewModel.share(emptyList(), "第二段")
        assertEquals("第一段\n第二段", viewModel.sharedText.value[mac.id])
    }

    @Test
    fun `同一份分享只加一次，换一份才再加`() {
        val guard = ShareGuard.restore(null)
        val first = Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_TEXT, "第一段").sharedContent() ?: error("没解析出分享")
        assertTrue(guard.admit(first))
        assertFalse(guard.admit(first))
        val second = Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_TEXT, "第二段").sharedContent() ?: error("没解析出分享")
        assertTrue(guard.admit(second))
    }

    @Test
    fun `加过的分享记进实例状态，重建后同一份不再加`() {
        val shared = Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_TEXT, "一段文字").sharedContent() ?: error("没解析出分享")
        val before = ShareGuard.restore(null)
        assertTrue(before.admit(shared))
        val restored = ShareGuard.restore(Bundle().also(before::save))
        assertFalse(restored.admit(shared))
        assertTrue(ShareGuard.restore(Bundle()).admit(shared))
    }

    @Test
    fun `share 不落消息库`() {
        val (viewModel, mac) = pairedViewModel()
        val source = File(graph().app.cacheDir, "share-source.txt").apply { writeText("内容") }
        // 先写一条再读出来：这个读法读得到消息，后面的「是空的」才算数
        runBlocking {
            val archive = graph().messages
            archive.append(
                Message(newId(), mac.id, MessageDirection.SENT, MessageKind.TEXT, createdAt = System.currentTimeMillis()),
            )
            assertEquals(1, archive.messages(mac.id).size)
            archive.remove(archive.messages(mac.id))
        }
        viewModel.share(listOf(Uri.fromFile(source)), "说明")
        awaitAttachment(viewModel, mac.id)
        val messages = runBlocking { graph().messages.messages(mac.id) }
        assertTrue(messages.isEmpty())
    }

    /** 附件拷贝跑在 IO 线程，收尾回主线程，轮询等它出现 */
    private fun awaitAttachment(viewModel: AppViewModel, peerId: String): PendingAttachment {
        val deadline = System.currentTimeMillis() + 5_000
        while (System.currentTimeMillis() < deadline) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            viewModel.attachments.value[peerId]?.firstOrNull()?.let { return it }
            Thread.sleep(10)
        }
        error("分享的文件没有进待发送附件")
    }
}
