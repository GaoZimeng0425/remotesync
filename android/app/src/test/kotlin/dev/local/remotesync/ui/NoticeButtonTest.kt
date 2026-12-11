package dev.local.remotesync.ui

import android.Manifest
import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Looper
import androidx.core.content.FileProvider
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStoreOwner
import dev.local.remotesync.AppViewModelFactory
import dev.local.remotesync.MainActivity
import dev.local.remotesync.TimeoutError
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.net.ServerState
import dev.local.remotesync.service.NotificationActions
import dev.local.remotesync.waitUntil
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowToast
import java.io.File
import java.net.ServerSocket
import kotlin.time.Duration.Companion.seconds

/** 新消息通知上那一个按钮：文字复制、文件打开，从通知上的按钮一路验到剪贴板和界面 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], qualifiers = "w768dp-h800dp-mdpi")
class NoticeButtonTest {
    private val application get() = RuntimeEnvironment.getApplication() as Application
    private val app get() = application as Context
    private val graph get() = testGraph()
    private val manager get() = Shadows.shadowOf(app.getSystemService(NotificationManager::class.java))
    private val clipboard get() = app.getSystemService(ClipboardManager::class.java)
    private val payload = ByteArray(4096) { (it % 241).toByte() }

    /** 通知上截得到的一段。全文比它长得多，复制进来的是不是全文才验得出来 */
    private val longText = List(20) { index -> "第${index + 1}句，这一句有十几个字，用来凑足两百字验证复制的是全文。" }.joinToString("")

    private var activityLaunched = false
    private lateinit var peerA: Peer
    private lateinit var peerB: Peer

    @Before
    fun setUp() {
        // FileProvider 把根目录记在静态缓存里，Robolectric 每个用例换一个数据目录
        @Suppress("UNCHECKED_CAST")
        val roots = FileProvider::class.java.getDeclaredField("sCache").apply { isAccessible = true }.get(null) as MutableMap<Any?, Any?>
        roots.clear()
        Shadows.shadowOf(application).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        // 默认端口本机真在跑的 RemoteSync 占着
        graph.settings.update { it.copy(port = ServerSocket(0).use { it.localPort }) }
        peerA = graph.peers.upsert(Peer(id = "notice-peer-a", name = "麦Book Pro", host = "mbp.tail.ts.net.", port = 57290, token = "token-a"))
        peerB = graph.peers.upsert(Peer(id = "notice-peer-b", name = "Mac mini", host = "mini.tail.ts.net.", port = 57290, token = "token-b"))
    }

    @After
    fun tearDown() {
        if (!activityLaunched) return
        // 主界面会把前台服务拉起来，等服务端起来才停得住
        runBlocking {
            try {
                waitUntil("接收服务端起来或报失败", 5.seconds) { graph.server.state.value != ServerState.Stopped }
            } catch (_: TimeoutError) {
            }
            graph.stop()
            try {
                waitUntil("接收服务端停下", 15.seconds) { graph.server.state.value == ServerState.Stopped }
            } catch (_: TimeoutError) {
            }
        }
    }

    private fun receivedText(id: String, text: String, peer: Peer = peerA): Message =
        Message(
            id = id, peerId = peer.id, direction = MessageDirection.RECEIVED,
            kind = MessageKind.TEXT, text = text, createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
        )

    private fun receivedFile(id: String, name: String, mime: String): Message {
        val file = File(File(graph.paths.receivedDirectory, id).apply { mkdirs() }, name).apply { writeBytes(payload) }
        return Message(
            id = id, peerId = peerA.id, direction = MessageDirection.RECEIVED, kind = MessageKind.FILE,
            fileName = name, filePath = file.path, mimeType = mime, fileSize = payload.size.toLong(),
            createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
        )
    }

    private fun show(message: Message) {
        runBlocking { graph.messages.append(message) }
        graph.notifications.showMessage(peerA.name, message)
    }

    private fun postedNotification(message: Message): Notification =
        requireNotNull(manager.getNotification(message.id.hashCode())) { "通知没有挂上" }

    private fun copyActionOf(message: Message): Notification.Action = postedNotification(message).actions.single()

    /** 「打开」按钮带的意图，和系统会发出去的那一份相同 */
    private fun openIntentOf(message: Message): Intent =
        Shadows.shadowOf(postedNotification(message).actions.single().actionIntent).savedIntent ?: error("读不到按钮上的意图")

    /** 点通知本身的那份意图 */
    private fun contentIntentOf(message: Message): Intent =
        Shadows.shadowOf(postedNotification(message).contentIntent).savedIntent ?: error("读不到点通知本身的意图")

    private fun clipboardText(): String? = clipboard.primaryClip?.getItemAt(0)?.text?.toString()

    private fun presetClipboard(text: String) {
        clipboard.setPrimaryClip(ClipData.newPlainText("RemoteSync", text))
        repeat(3) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(20)
        }
    }

    /** 接收器读完库一定把通知收掉，复制了和没复制都是。所以等到通知没了，就是它做完了 */
    private fun sendCopy(message: Message) {
        copyActionOf(message).actionIntent.send()
        val deadline = System.currentTimeMillis() + 5_000
        while (manager.getNotification(message.id.hashCode()) != null) {
            check(System.currentTimeMillis() < deadline) { "等了 5 秒接收器没有做完" }
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(20)
        }
    }

    private fun nextToast(seen: Int): String {
        val deadline = System.currentTimeMillis() + 5_000
        while (System.currentTimeMillis() < deadline) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            if (ShadowToast.shownToastCount() > seen) return requireNotNull(ShadowToast.getTextOfLatestToast())
            Thread.sleep(20)
        }
        error("等了 5 秒没有等到提示")
    }

    private fun viewModelOf(activity: MainActivity): AppViewModel =
        ViewModelProvider(activity as ViewModelStoreOwner, AppViewModelFactory(graph))[AppViewModel::class.java]

    private fun launchMain(intent: Intent): MainActivity {
        activityLaunched = true
        return Robolectric.buildActivity(MainActivity::class.java, intent).setup().get()
    }

    private fun awaitSelected(activity: MainActivity, peerId: String) {
        val viewModel = viewModelOf(activity)
        val deadline = System.currentTimeMillis() + 5_000
        while (System.currentTimeMillis() < deadline) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            if (viewModel.selected.value == peerId) return
            Thread.sleep(20)
        }
        error("等了 5 秒没有打开会话")
    }

    /** 等选择器交出来。正向情形量过，读库到交出用不了一秒 */
    private fun awaitStarted(activity: MainActivity): Intent {
        val deadline = System.currentTimeMillis() + 5_000
        while (System.currentTimeMillis() < deadline) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            Shadows.shadowOf(activity).nextStartedActivity?.let { return it }
            Thread.sleep(20)
        }
        error("等了 5 秒没有启动任何界面")
    }

    /** 会话开完、读库的那口气也走完以后回头看交没交出去；正向情形走完用不了一秒，这里等满一秒 */
    private fun activityAfterRunOut(activity: MainActivity): Intent? {
        repeat(50) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            Shadows.shadowOf(activity).nextStartedActivity?.let { return it }
            Thread.sleep(20)
        }
        return Shadows.shadowOf(activity).nextStartedActivity
    }

    @Test
    fun `收到一条文字，通知上只有一个按钮，标题是复制`() {
        val message = receivedText("notice-b1", "一段文字")
        show(message)

        val actions = postedNotification(message).actions
        assertEquals(1, actions.size)
        assertEquals("复制", actions[0].title.toString())
    }

    @Test
    fun `收到一个文件，通知上只有一个按钮，标题是打开`() {
        val message = receivedFile("notice-b2", "季度报表.pdf", "application/pdf")
        show(message)

        val actions = postedNotification(message).actions
        assertEquals(1, actions.size)
        assertEquals("打开", actions[0].title.toString())
    }

    @Test
    fun `点复制，剪贴板里是这条文字的全文，通知收掉，不启动任何界面`() {
        assertTrue(longText.length >= 200)
        val message = receivedText("notice-b3", longText)
        show(message)

        sendCopy(message)

        assertEquals(longText, clipboardText())
        assertNull(manager.getNotification(message.id.hashCode()))
        assertNull(Shadows.shadowOf(application).nextStartedActivity)
    }

    @Test
    fun `点复制时这条消息已经删了，剪贴板不变，通知收掉`() {
        val message = receivedText("notice-b4", "会被删掉的全文")
        show(message)
        runBlocking { graph.messages.remove(listOf(message)) }
        presetClipboard("别的值")

        sendCopy(message)

        assertEquals("别的值", clipboardText())
        assertNull(manager.getNotification(message.id.hashCode()))
        assertNull(Shadows.shadowOf(application).nextStartedActivity)
    }

    @Test
    fun `复制按钮带的是各自的对端和编号，两条消息是两个按钮`() {
        val first = receivedText("notice-c5a", "第一条的全文")
        val second = receivedText("notice-c5b", "第二条的全文")
        show(first)
        show(second)
        val firstAction = copyActionOf(first)
        val secondAction = copyActionOf(second)
        val firstIntent = Shadows.shadowOf(firstAction.actionIntent).savedIntent ?: error("读不到意图")
        val secondIntent = Shadows.shadowOf(secondAction.actionIntent).savedIntent ?: error("读不到意图")

        // Robolectric 也按请求码和意图区分 PendingIntent，两条消息的按钮各是各的在 JVM 上就验得到
        assertNotEquals(firstAction.actionIntent, secondAction.actionIntent)
        assertEquals(peerA.id, firstIntent.getStringExtra(NotificationActions.EXTRA_PEER_ID))
        assertEquals("notice-c5a", firstIntent.getStringExtra(NotificationActions.EXTRA_MESSAGE_ID))
        assertEquals(peerA.id, secondIntent.getStringExtra(NotificationActions.EXTRA_PEER_ID))
        assertEquals("notice-c5b", secondIntent.getStringExtra(NotificationActions.EXTRA_MESSAGE_ID))
        // 各发各的，剪贴板里先后是各自的全文
        sendCopy(first)
        assertEquals("第一条的全文", clipboardText())
        sendCopy(second)
        assertEquals("第二条的全文", clipboardText())
    }

    @Test
    fun `对端和消息对不上，不复制，只收掉那一条通知`() {
        val mine = receivedText("notice-b6a", "甲会话里的文字")
        val other = receivedText("notice-b6b", "乙会话里的文字", peer = peerB)
        show(mine)
        show(other)
        presetClipboard("别的值")
        // 拿甲的对端 ID 配乙的消息 ID：两个对不上，什么都不复制
        val intent = Shadows.shadowOf(copyActionOf(other).actionIntent).savedIntent ?: error("读不到意图")
        intent.putExtra(NotificationActions.EXTRA_PEER_ID, peerA.id)

        sendCopy(other)

        assertEquals("别的值", clipboardText())
        assertNull(manager.getNotification(other.id.hashCode()))
        // 甲那一条不受牵连
        assertEquals("复制", postedNotification(mine).actions.single().title.toString())
    }

    @Test
    fun `点打开一个文件，进了会话并交给系统挑应用`() {
        val message = receivedFile("notice-f7", "季度报表.pdf", "application/pdf")
        show(message)
        val activity = launchMain(openIntentOf(message))

        val chooser = awaitStarted(activity)

        assertEquals(Intent.ACTION_CHOOSER, chooser.action)
        assertEquals("打开方式", chooser.getStringExtra(Intent.EXTRA_TITLE))
        val view = requireNotNull(chooser.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java))
        assertEquals(Intent.ACTION_VIEW, view.action)
        assertEquals("application/pdf", view.type)
        assertArrayEquals(
            payload,
            requireNotNull(app.contentResolver.openInputStream(requireNotNull(view.data))).use { it.readBytes() },
        )
        assertEquals(peerA.id, viewModelOf(activity).selected.value)
        assertNull(manager.getNotification(message.id.hashCode()))
    }

    @Test
    fun `编号和自己发过的消息撞上时，打开的仍是收到的那一条`() {
        val message = receivedFile("notice-f13", "收到的.pdf", "application/pdf")
        show(message)
        // 消息库的主键是编号加方向，同一个会话里可以有一条同编号、排在前面的自己发的消息
        runBlocking {
            graph.messages.append(
                Message(
                    id = message.id, peerId = peerA.id, direction = MessageDirection.SENT, kind = MessageKind.FILE,
                    fileName = "发出去的.pdf", filePath = File(graph.paths.outgoingDirectory, "notice-f13/发出去的.pdf").path,
                    mimeType = "application/pdf", fileSize = 16, createdAt = 0, state = MessageState.DELIVERED,
                )
            )
        }
        val activity = launchMain(openIntentOf(message))

        val chooser = awaitStarted(activity)
        val view = requireNotNull(chooser.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java))
        assertEquals("收到的.pdf", requireNotNull(view.data).lastPathSegment)
    }

    @Test
    fun `界面重建以后不再弹一次打开方式`() {
        val message = receivedFile("notice-f11", "季度报表.pdf", "application/pdf")
        show(message)
        activityLaunched = true
        val controller = Robolectric.buildActivity(MainActivity::class.java, openIntentOf(message)).setup()

        assertEquals(Intent.ACTION_CHOOSER, awaitStarted(controller.get()).action)
        assertNull(activityAfterRunOut(controller.get()))

        // 转屏或者切深浅色时系统照着当初那份意图重建界面，同一条消息不能再打开一次
        val recreated = controller.recreate()

        assertEquals(peerA.id, viewModelOf(recreated.get()).selected.value)
        assertNull(activityAfterRunOut(recreated.get()))
    }

    @Test
    fun `点打开时文件已经不在了，只提示，不启动任何界面`() {
        val message = receivedFile("notice-f8", "被删掉的.pdf", "application/pdf")
        show(message)
        File(requireNotNull(message.filePath)).delete()
        // 提示可能在启动 Activity 的那一口气里就弹完，计数要先记
        val seen = ShadowToast.shownToastCount()
        val activity = launchMain(openIntentOf(message))

        assertEquals("文件已经不在了", nextToast(seen))
        assertNull(activityAfterRunOut(activity))
    }

    @Test
    fun `点打开时消息已经删了，只打开会话，不启动别的界面`() {
        val message = receivedFile("notice-f9", "被删掉的消息.pdf", "application/pdf")
        show(message)
        runBlocking { graph.messages.remove(listOf(message)) }
        val activity = launchMain(openIntentOf(message))

        awaitSelected(activity, peerA.id)
        assertNull(activityAfterRunOut(activity))
    }

    @Test
    fun `点通知本身，只打开会话，照旧不触发打开文件`() {
        val message = receivedFile("notice-f10", "季度报表.pdf", "application/pdf")
        show(message)
        val activity = launchMain(contentIntentOf(message))

        awaitSelected(activity, peerA.id)
        assertNull(activityAfterRunOut(activity))
    }
}
