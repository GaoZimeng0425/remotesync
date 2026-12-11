package dev.local.remotesync.ui

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import dev.local.remotesync.Graph
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.newId
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.rules.TestRule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.annotation.LooperMode
import java.io.File

/** 长按消息删一条、长按设备行清空会话，从操作进来到库和文件的结果 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w400dp-h800dp-mdpi")
@LooperMode(LooperMode.Mode.PAUSED)
class DeleteMessageTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    /** [at] 是这条消息的时刻。会话页打开时停在最新一条，要在界面上点得到它就传当前时间 */
    private fun receive(graph: Graph, peerId: String, name: String, at: Long = 1): File {
        val directory = File(graph.paths.receivedDirectory, newId()).apply { mkdirs() }
        val file = File(directory, name).apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
        runBlocking {
            graph.messages.append(
                Message(
                    id = newId(), peerId = peerId, direction = MessageDirection.RECEIVED,
                    kind = MessageKind.FILE, fileName = name, filePath = file.path,
                    mimeType = "application/pdf", fileSize = 4, createdAt = at, receivedAt = at, state = MessageState.DELIVERED,
                )
            )
        }
        return directory
    }

    /** 造一条发送中的文件消息，发送副本真的在盘上，返回副本所在的目录。发送方落库就是这么放的 */
    private fun sending(graph: Graph, peerId: String, name: String, at: Long = 1): File {
        val id = newId()
        val directory = File(graph.paths.outgoingDirectory, id).apply { mkdirs() }
        val file = File(directory, name).apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
        runBlocking {
            graph.messages.append(
                Message(
                    id = id, peerId = peerId, direction = MessageDirection.SENT,
                    kind = MessageKind.FILE, fileName = name, filePath = file.path,
                    mimeType = "application/pdf", fileSize = 4, createdAt = at, state = MessageState.SENDING,
                )
            )
        }
        return directory
    }

    private fun showChat(): Pair<Graph, Peer> {
        val mac = seedGraph()
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }
        return testGraph() to mac
    }

    private fun longPress(name: String) {
        compose.waitUntil(5_000) { compose.onAllNodesWithText(name).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(name).performScrollTo().performTouchInput { longClick() }
        compose.waitForIdle()
    }

    /** 删除在后台做，等它做完再断言 */
    private fun waitUntil(condition: () -> Boolean) {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            condition()
        }
    }

    /** 清单里各行从上往下排，[above] 的文字要在 [below] 的上面 */
    private fun assertRowOrder(above: String, below: String) {
        val upper = compose.onAllNodesWithText(above).fetchSemanticsNodes().single().positionInRoot.y
        val lower = compose.onAllNodesWithText(below).fetchSemanticsNodes().single().positionInRoot.y
        assertTrue("「$above」应该在「$below」上面", upper < lower)
    }

    @Test
    fun `长按收到的文字出复制和删除，点删除气泡消失也不回来`() {
        val (graph, mac) = showChat()
        val text = "晚上一起看球吗？我把回放的链接整理好了。"

        longPress(text)
        compose.onNodeWithText("复制").assertExists()
        compose.onNodeWithText("删除").assertExists()
        compose.onNodeWithText("删除").performClick()
        waitUntil { compose.onAllNodesWithText(text).fetchSemanticsNodes().isEmpty() }

        runBlocking { assertNull(graph.messages.find("render-m1", MessageDirection.RECEIVED)) }

        // setContent 在一个用例里只能调一次，重建 Activity 才能再挂一遍
        compose.activityRule.scenario.recreate()
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }
        waitUntil { compose.onAllNodesWithText("回放在这：https://example.com/replay/42?t=90，看完告诉我。").fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithText(text).assertCountEquals(0)
    }

    @Test
    fun `长按自己发的文字也能删`() {
        val (graph, mac) = showChat()
        val text = "好，老时间见。场地在 www.example-court.com/pitch-7，顺便把上一场的比分截个图给我。"

        // 长按点在正文开头：节点中心落在网址上，网址把按下的事件吃掉，长按不出清单
        compose.waitUntil(5_000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(text).performScrollTo().performTouchInput { longClick(topLeft + Offset(10f, 10f)) }
        compose.waitForIdle()
        compose.onNodeWithText("删除").assertExists()
        compose.onNodeWithText("删除").performClick()
        waitUntil { compose.onAllNodesWithText(text).fetchSemanticsNodes().isEmpty() }

        runBlocking { assertNull(graph.messages.find("render-m2", MessageDirection.SENT)) }
    }

    @Test
    fun `收到的文件清单在原来的行下面多了删除，点删除文件也没了`() {
        val (graph, mac) = showChat()
        val directory = receive(graph, mac.id, "验收报告.pdf")

        longPress("验收报告.pdf")
        compose.onNodeWithText("打开").assertExists()
        compose.onNodeWithText("分享").assertExists()
        compose.onNodeWithText("保存到…").assertExists()
        compose.onNodeWithText("删除").assertExists()
        assertRowOrder("保存到…", "删除")
        compose.onNodeWithText("删除").performClick()
        waitUntil { compose.onAllNodesWithText("验收报告.pdf").fetchSemanticsNodes().isEmpty() }

        assertFalse(directory.exists())
        runBlocking {
            assertTrue(graph.messages.messages(mac.id).none { it.fileName == "验收报告.pdf" })
        }
    }

    @Test
    fun `在路上的文件长按只出取消发送，文字不出清单`() {
        val (graph, mac) = showChat()

        longPress("放映会-开场视频.mov")
        compose.onNodeWithText("取消发送").assertExists()
        compose.onAllNodesWithText("删除").assertCountEquals(0)
        compose.onNodeWithText("取消").performClick()

        longPress("剪辑工程-打包.zip")
        compose.onNodeWithText("取消发送").assertExists()
        compose.onAllNodesWithText("删除").assertCountEquals(0)
        compose.onNodeWithText("取消").performClick()

        val sendingText = Message(
            id = newId(), peerId = mac.id, direction = MessageDirection.SENT, kind = MessageKind.TEXT,
            text = "还在路上的文字", createdAt = System.currentTimeMillis(), state = MessageState.SENDING,
        )
        runBlocking { graph.messages.append(sendingText) }
        longPress("还在路上的文字")
        compose.onAllNodesWithText("取消发送").assertCountEquals(0)
        compose.onAllNodesWithText("删除").assertCountEquals(0)

        runBlocking {
            assertEquals(MessageState.QUEUED, graph.messages.find("render-m4", MessageDirection.SENT)?.state)
            assertEquals(MessageState.SENDING, graph.messages.find("render-m5", MessageDirection.SENT)?.state)
            assertEquals(MessageState.SENDING, graph.messages.find(sendingText.id, MessageDirection.SENT)?.state)
        }
    }

    @Test
    fun `长按设备行出清单，移除设备还是原来的确认框，清空会话弹新的`() {
        val graph = testGraph()
        val mac = seedGraph()
        val directory = receive(graph, mac.id, "验收报告.pdf")
        compose.show { MainScreen(testViewModel(), openRequest = null) }
        compose.waitUntil(5_000) { compose.onAllNodesWithText("麦Book Pro 16").fetchSemanticsNodes().isNotEmpty() }

        compose.onNodeWithText("麦Book Pro 16").performTouchInput { longClick() }
        compose.waitForIdle()
        compose.onNodeWithText("清空会话").assertExists()
        compose.onNodeWithText("移除设备").assertExists()
        compose.onNodeWithText("移除设备").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("移除「麦Book Pro 16」？").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("取消").performClick()

        compose.onNodeWithText("麦Book Pro 16").performTouchInput { longClick() }
        compose.waitUntil(5_000) { compose.onAllNodesWithText("清空会话").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("清空会话").performClick()
        compose.onNodeWithText("清空与「麦Book Pro 16」的会话？").assertExists()
        compose.onNodeWithText("本机上这个会话的消息和收到的文件会删除，正在发送的消息会留下。对方那边的记录不受影响。").assertExists()
        compose.onNodeWithText("清空").performClick()
        waitUntil {
            runBlocking { graph.messages.messages(mac.id).map { it.id }.toSet() } == setOf("render-m4", "render-m5")
        }

        assertFalse(directory.exists())
        assertTrue(graph.peers.peers.value.any { it.id == mac.id })
        compose.onNodeWithText("麦Book Pro 16").assertExists()
        waitUntil { compose.onAllNodesWithText("我：[文件] 剪辑工程-打包.zip").fetchSemanticsNodes().isNotEmpty() }
    }

    @Test
    fun `没有消息的设备清单里没有清空会话`() {
        seedGraph()
        compose.show { MainScreen(testViewModel(), openRequest = null) }

        compose.waitUntil(5_000) { compose.onAllNodesWithText("Mac mini").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Mac mini").performTouchInput { longClick() }
        compose.waitForIdle()
        compose.onAllNodesWithText("清空会话").assertCountEquals(0)
        compose.onNodeWithText("移除设备").assertExists()
        compose.onNodeWithText("取消").performClick()
    }

    @Test
    fun `点清单的取消什么都不发生`() {
        val (graph, mac) = showChat()
        val text = "晚上一起看球吗？我把回放的链接整理好了。"

        longPress(text)
        compose.onNodeWithText("取消").performClick()
        compose.waitForIdle()

        compose.onAllNodesWithText("删除").assertCountEquals(0)
        compose.onNodeWithText(text).assertExists()
        runBlocking { assertEquals(7, graph.messages.messages(mac.id).size) }
    }

    @Test
    fun `长按一个文件已经不在的收到的文件消息，清单里只有删除，点了记录就没了`() {
        val (graph, mac) = showChat()
        val directory = receive(graph, mac.id, "旧照片.png")
        directory.deleteRecursively()

        longPress("旧照片.png")
        compose.onAllNodesWithText("打开").assertCountEquals(0)
        compose.onAllNodesWithText("分享").assertCountEquals(0)
        compose.onNodeWithText("删除").performClick()
        waitUntil { compose.onAllNodesWithText("旧照片.png").fetchSemanticsNodes().isEmpty() }

        runBlocking { assertTrue(graph.messages.messages(mac.id).none { it.fileName == "旧照片.png" }) }
    }

    @Test
    fun `让界面模型删一条还在路上的消息，什么都不动`() {
        val (graph, mac) = showChat()
        val sending = runBlocking { graph.messages.find("render-m5", MessageDirection.SENT) }

        testViewModel().deleteMessage(requireNotNull(sending))

        runBlocking {
            assertEquals(MessageState.SENDING, graph.messages.find("render-m5", MessageDirection.SENT)?.state)
            assertEquals(7, graph.messages.messages(mac.id).size)
        }
    }

    @Test
    fun `点取消发送，气泡消失，发出文件的副本目录也没了`() {
        val (graph, mac) = showChat()
        val directory = sending(graph, mac.id, "没发完的.pdf")

        longPress("没发完的.pdf")
        compose.onNodeWithText("取消发送").performClick()
        waitUntil { compose.onAllNodesWithText("没发完的.pdf").fetchSemanticsNodes().isEmpty() }

        assertFalse(directory.exists())
        runBlocking { assertTrue(graph.messages.messages(mac.id).none { it.fileName == "没发完的.pdf" }) }
    }

    @Test
    fun `让界面模型取消一条在路上的文字，什么都不动`() {
        val (graph, mac) = showChat()
        val text = Message(
            id = newId(), peerId = mac.id, direction = MessageDirection.SENT, kind = MessageKind.TEXT,
            text = "还在路上的文字", createdAt = 1, state = MessageState.SENDING,
        )
        runBlocking { graph.messages.append(text) }

        testViewModel().cancelSend(text)

        runBlocking {
            assertEquals(MessageState.SENDING, graph.messages.find(text.id, MessageDirection.SENT)?.state)
            assertEquals(8, graph.messages.messages(mac.id).size)
        }
    }

    /** 目录不可写时里面的文件删不掉。用完要解开，不然临时目录清不掉 */
    private fun lock(directory: File) {
        directory.setWritable(false, false)
    }

    private fun unlock(directory: File) {
        directory.setWritable(true, true)
    }

    /** 等界面模型弹出一句提示，把它取出来 */
    private fun awaitNotice(viewModel: AppViewModel): ActionNotice {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            viewModel.deleteNotice.value != null
        }
        return requireNotNull(viewModel.deleteNotice.value)
    }

    @Test
    fun `删一条时它的文件删不掉，提示的话一字不差`() {
        val (graph, mac) = showChat()
        val directory = receive(graph, mac.id, "卡住的.pdf")
        val viewModel = testViewModel()
        lock(directory)
        try {
            val message = runBlocking { graph.messages.messages(mac.id).first { it.fileName == "卡住的.pdf" } }

            viewModel.deleteMessage(message)

            assertEquals(ActionNotice("删除消息", "消息已删除，但它的文件没删掉，仍占着一点存储空间，不影响使用。"), awaitNotice(viewModel))
            assertTrue(directory.exists())
            runBlocking { assertTrue(graph.messages.messages(mac.id).none { it.fileName == "卡住的.pdf" }) }
        } finally {
            unlock(directory)
        }
    }

    /** 提示框是主界面弹的，会话页自己不弹。从长按一路走到提示框，再点「好」关掉 */
    @Test
    fun `删一条时文件删不掉，主界面上弹出提示框，点好才关掉`() {
        val graph = testGraph()
        val mac = seedGraph()
        val directory = receive(graph, mac.id, "卡住的.pdf", at = System.currentTimeMillis())
        val viewModel = testViewModel()
        compose.show { MainScreen(viewModel, openRequest = null) }
        lock(directory)
        try {
            compose.waitUntil(5_000) { compose.onAllNodesWithText("麦Book Pro 16").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("麦Book Pro 16").performClick()
            longPress("卡住的.pdf")
            compose.onNodeWithText("删除").performClick()
            waitUntil { compose.onAllNodesWithText("删除消息").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("消息已删除，但它的文件没删掉，仍占着一点存储空间，不影响使用。").assertExists()

            compose.onNodeWithText("好").performClick()
            compose.waitForIdle()

            compose.onAllNodesWithText("删除消息").assertCountEquals(0)
            assertNull(viewModel.deleteNotice.value)
        } finally {
            unlock(directory)
        }
    }

    @Test
    fun `清空会话时有文件没删掉，提示的标题是清空会话，话一字不差`() {
        val (graph, mac) = showChat()
        val directory = receive(graph, mac.id, "卡住的.pdf")
        val viewModel = testViewModel()
        lock(directory)
        try {
            viewModel.clearConversation(mac.id)

            assertEquals(
                ActionNotice("清空会话", "已清空会话，但有 1 个文件没删掉，仍占着一点存储空间，不影响使用。"),
                awaitNotice(viewModel),
            )
            assertTrue(directory.exists())
            runBlocking { assertEquals(setOf("render-m4", "render-m5"), graph.messages.messages(mac.id).map { it.id }.toSet()) }
        } finally {
            unlock(directory)
        }
    }
}
