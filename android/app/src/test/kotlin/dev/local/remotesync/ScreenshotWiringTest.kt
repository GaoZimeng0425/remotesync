package dev.local.remotesync

import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.newId
import dev.local.remotesync.media.PhotoPermission
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import java.io.File
import java.net.ServerSocket
import kotlin.time.Duration.Companion.seconds

/** 装配：Graph 把设置里的开关、读照片的权限、媒体库和发文件接到了接收端上。端点各自的分支在 ScreenshotRoutesTest */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class ScreenshotWiringTest {
    private val app get() = RuntimeEnvironment.getApplication() as RemoteSyncApp
    private val graph get() = app.graph
    private val pending get() = File(app.cacheDir, "pending")

    @Test
    fun `开关和读照片的权限都齐了，取截图才可用`() {
        val receiver = graph.receiver
        assertFalse(receiver.screenshotsEnabled())

        graph.settings.setScreenshotsAllowed(true)
        assertFalse("只有开关开着还不够", receiver.screenshotsEnabled())

        Shadows.shadowOf(app).grantPermissions(PhotoPermission.required)
        assertTrue(receiver.screenshotsEnabled())

        graph.settings.setScreenshotsAllowed(false)
        assertFalse(receiver.screenshotsEnabled())
    }

    @Test
    fun `取回把媒体库里那张原图发成一条文件消息，回给对方的就是它的 ID`() = runBlocking {
        val bytes = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 1, 2, 3)
        val media = FakeMediaStore(app)
        media.attach()
        media.add(
            FakeMediaStore.Row(
                id = 5,
                file = File(app.cacheDir, "shot.png").also { it.writeBytes(bytes) },
                name = "Shot.png",
                mime = "image/png",
                size = bytes.size.toLong(),
                dateTaken = 1_733_300_000_000,
                dateAdded = 1_733_299_940,
                path = "DCIM/Screenshots/",
                width = 3408,
                height = 2272,
            ),
        )
        val peer = registerPeer()
        allow()

        val response = graph.receiver.fetchScreenshot("5", fromToken = null, remoteAddress = "127.0.0.1")

        val message = graph.messages.find(response.id, MessageDirection.SENT)
        assertNotNull(message)
        assertEquals(MessageKind.FILE, message!!.kind)
        assertEquals(peer.id, message.peerId)
        assertEquals("Shot.png", message.fileName)
        assertEquals("image/png", message.mimeType)
        assertEquals(bytes.size.toLong(), message.fileSize)
        assertArrayEquals(bytes, File(message.filePath!!).readBytes())
        assertEquals(0, pending.listFiles()?.size)
        settle(response.id)
    }

    @Test
    fun `库里还有这一行但文件已经没了，取回回找不到，待发送里不留东西`() = runBlocking {
        val media = FakeMediaStore(app)
        media.attach()
        media.add(
            FakeMediaStore.Row(
                id = 7,
                file = File(app.cacheDir, "gone.png"),
                name = "Gone.png",
                mime = "image/png",
                size = 1,
                dateTaken = 1_000,
                dateAdded = 1,
                path = "DCIM/Screenshots/",
                width = 1,
                height = 1,
            ),
        )
        val peer = registerPeer()
        allow()

        val error = runCatching { graph.receiver.fetchScreenshot("7", fromToken = null, remoteAddress = "127.0.0.1") }.exceptionOrNull()

        assertTrue("应当回找不到，实际是 $error", error is ProtocolError.NotFound)
        assertEquals(0, pending.listFiles()?.size)
        assertEquals(emptyList<Message>(), graph.messages.messages(peer.id))
    }

    private fun allow() {
        Shadows.shadowOf(app).grantPermissions(PhotoPermission.required)
        graph.settings.setScreenshotsAllowed(true)
    }

    /** 对端放在没人听的回环端口上：这条消息发不出去，但那是发文件那条路自己的事 */
    private fun registerPeer(): Peer =
        graph.peers.upsert(Peer(newId(), "麦Book", "127.0.0.1", ServerSocket(0).use { it.localPort }, "peer-token", addresses = listOf("127.0.0.1")))

    /** 等后台那次注定失败的发送落定，别让它跑到下一个用例里去。等不到也不算这条用例的事 */
    private suspend fun settle(id: String) {
        withTimeoutOrNull(5.seconds) { waitUntil { graph.messages.find(id, MessageDirection.SENT)?.state == MessageState.FAILED } }
    }
}
