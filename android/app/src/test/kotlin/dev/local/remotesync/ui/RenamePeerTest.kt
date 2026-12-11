package dev.local.remotesync.ui

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import androidx.activity.ComponentActivity
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import dev.local.remotesync.Graph
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.newId
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.rules.TestRule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.annotation.LooperMode
import java.io.File
import java.net.ServerSocket

/** 从长按设备行到别名落盘，改名的整条路。单栏，设备列表是起始页。宽度限定 320：更宽的窗口里带输入框的对话框在 Robolectric 下不收敛（robolectric#8460） */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w320dp-h800dp-mdpi")
@LooperMode(LooperMode.Mode.PAUSED)
class RenamePeerTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    private fun addDevice(): Peer =
        testGraph().peers.upsert(Peer("rename-peer", "平板", "100.64.1.8", 57290, "rename-token-0123456789-abcdefghij"))

    private fun receiveText(graph: Graph, peerId: String, text: String) {
        runBlocking {
            graph.messages.append(
                Message(
                    id = newId(), peerId = peerId, direction = MessageDirection.RECEIVED,
                    kind = MessageKind.TEXT, text = text, createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
                )
            )
        }
    }

    private fun show(): Unit = compose.show { MainScreen(testViewModel(), openRequest = null) }

    private fun receiveFile(graph: Graph, peerId: String, name: String): File {
        val directory = File(graph.paths.receivedDirectory, newId()).apply { mkdirs() }
        val file = File(directory, name).apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
        runBlocking {
            graph.messages.append(
                Message(
                    id = newId(), peerId = peerId, direction = MessageDirection.RECEIVED, kind = MessageKind.FILE,
                    fileName = name, filePath = file.path, mimeType = "image/png", fileSize = 4,
                    createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
                )
            )
        }
        return directory
    }

    /** 等一句文字出现，等它消失 */
    private fun awaitText(text: String) = compose.waitUntil(5_000) {
        compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()
    }

    private fun awaitTextGone(text: String) = compose.waitUntil(5_000) {
        compose.onAllNodesWithText(text).fetchSemanticsNodes().isEmpty()
    }

    /** 长按设备行、点一项，等到那一项后面该出来的那句话 */
    private fun pickFromMenu(rowName: String, action: String, thenText: String) {
        longPressRow(rowName)
        compose.waitUntil(5_000) { menuIsUp() }
        compose.onNodeWithText(action).performClick()
        awaitText(thenText)
        awaitTextGone(action)
    }

    /** 长按设备行、点「移除设备」、点确认框里的「移除」，等到移除设备的结果提示框出来 */
    private fun removeDevice(rowName: String) {
        pickFromMenu(rowName, "移除设备", "移除「$rowName」？")
        compose.onNodeWithText("移除").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("好").fetchSemanticsNodes().isNotEmpty() }
    }

    private fun longPressRow(name: String) {
        compose.waitUntil(5_000) { compose.onAllNodesWithText(name).fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithText(name).onFirst().performTouchInput { longClick() }
    }

    private fun menuIsUp(): Boolean = compose.onAllNodesWithText("改名").fetchSemanticsNodes().isNotEmpty()

    /** 长按设备行、点「改名」，返回时输入框的提示框已经开在前 */
    private fun openRenameDialog(rowName: String) {
        longPressRow(rowName)
        compose.waitUntil(5_000) { menuIsUp() }
        compose.onNodeWithText("改名").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("给「", substring = true).fetchSemanticsNodes().isNotEmpty() }
    }

    /** 在开着的提示框里把输入框换成 [input] 点「好」 */
    private fun confirmRename(input: String) {
        compose.onNode(hasSetTextAction()).performTextReplacement(input)
        compose.onNodeWithText("好").performClick()
    }

    private fun fieldText(): String =
        compose.onNode(hasSetTextAction()).fetchSemanticsNode().config[SemanticsProperties.EditableText].toString()

    @Test
    fun `长按设备行清单第一行是改名`() {
        val graph = testGraph()
        val peer = addDevice()
        receiveText(graph, peer.id, "晚上一起看球吗？我把回放的链接整理好了。")
        show()

        longPressRow("平板")
        compose.waitUntil(5_000) { menuIsUp() }

        val rename = compose.onAllNodesWithText("改名").fetchSemanticsNodes().single().positionInRoot.y
        val clear = compose.onAllNodesWithText("清空会话").fetchSemanticsNodes().single().positionInRoot.y
        val remove = compose.onAllNodesWithText("移除设备").fetchSemanticsNodes().single().positionInRoot.y
        assertTrue(rename < clear && clear < remove)
    }

    @Test
    fun `点改名弹出的提示框预填当前名字`() {
        addDevice()
        show()

        openRenameDialog("平板")

        compose.onNodeWithText("给「平板」起个名字").assertExists()
        compose.onNodeWithText("名字").assertExists()
        compose.onNodeWithText("取消").assertExists()
        assertEquals("平板", fieldText())
    }

    @Test
    fun `输入前后带空白的新名字点好后行显示新名字，别名落盘`() {
        val graph = testGraph()
        addDevice()
        val viewModel = testViewModel()
        compose.show { MainScreen(viewModel, openRequest = null) }

        openRenameDialog("平板")
        confirmRename("  平板二号  ")

        compose.waitUntil(5_000) { compose.onAllNodesWithText("平板二号").fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithText("给「平板」起个名字").assertCountEquals(0)
        assertNull(viewModel.renameNotice.value)
        assertEquals("平板二号", PeerStore(graph.paths.peersFile).peers.value.single().alias)
    }

    @Test
    fun `清空输入点好后恢复对方报的名字`() {
        val graph = testGraph()
        addDevice()
        show()

        openRenameDialog("平板")
        confirmRename("  平板二号  ")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("平板二号").fetchSemanticsNodes().isNotEmpty() }

        openRenameDialog("平板二号")
        assertEquals("平板二号", fieldText())
        confirmRename("")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("平板").fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithText("平板二号").assertCountEquals(0)
        assertNull(PeerStore(graph.paths.peersFile).peers.value.single().alias)
    }

    @Test
    fun `存不下来时弹改名提示，名字不变`() {
        val graph = testGraph()
        addDevice()
        show()
        // 把 peers.json 换成一个目录，写盘必失败
        assertTrue(graph.paths.peersFile.delete())
        assertTrue(graph.paths.peersFile.mkdirs())

        openRenameDialog("平板")
        confirmRename("  平板三号  ")

        compose.waitUntil(5_000) { menuIsUp() }
        compose.onNodeWithText("名字没能保存下来：无法保存对端列表：${graph.paths.peersFile.path}。可以稍后再试一次。").assertExists()
        compose.onAllNodesWithText("给「平板」起个名字").assertCountEquals(0)
        compose.onNodeWithText("平板").assertExists()
        compose.onAllNodesWithText("平板三号").assertCountEquals(0)
        compose.onNodeWithText("好").performClick()
    }

    @Test
    fun `改名后长按设备行清单的标题是别名`() {
        addDevice()
        show()

        openRenameDialog("平板")
        confirmRename("  平板二号  ")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("平板二号").fetchSemanticsNodes().isNotEmpty() }
        longPressRow("平板二号")
        compose.waitUntil(5_000) { menuIsUp() }

        compose.onAllNodesWithText("平板二号").assertCountEquals(2)
    }

    @Test
    fun `改名后移除和清空的确认框里写的是别名`() {
        val graph = testGraph()
        val peer = addDevice()
        receiveText(graph, peer.id, "晚上一起看球吗？")
        show()
        openRenameDialog("平板")
        confirmRename("平板二号")
        awaitText("平板二号")

        pickFromMenu("平板二号", "移除设备", "移除「平板二号」？")
        compose.onNodeWithText("取消").performClick()
        awaitTextGone("移除「平板二号」？")

        pickFromMenu("平板二号", "清空会话", "清空与「平板二号」的会话？")
    }

    @Test
    fun `设备移走了但文件没删掉时，提示里写的是别名`() {
        val graph = testGraph()
        val peer = addDevice()
        graph.peers.rename(peer.id, "平板二号")
        val directory = receiveFile(graph, peer.id, "截图.png").apply {
            setReadable(false, false)
            setWritable(false, false)
        }
        try {
            show()

            removeDevice("平板二号")

            compose.onNodeWithText("已移除「平板二号」，但有 1 个收到的文件没删掉，仍占着一点存储空间，不影响使用。").assertExists()
            assertTrue(graph.peers.peers.value.none { it.id == peer.id })
            assertTrue(directory.exists())
            compose.onNodeWithText("好").performClick()
        } finally {
            directory.setWritable(true, true)
            directory.setReadable(true, true)
        }
    }

    @Test
    fun `对端列表存不下来时，提示里写的是别名，设备还在`() {
        val graph = testGraph()
        val peer = addDevice()
        graph.peers.rename(peer.id, "平板二号")
        // 把 peers.json 换成一个目录，写盘必失败
        assertTrue(graph.paths.peersFile.delete())
        assertTrue(graph.paths.peersFile.mkdirs())
        show()

        removeDevice("平板二号")

        compose.onNodeWithText("没能移除「平板二号」：无法保存对端列表：${graph.paths.peersFile.path}。这台设备还留在列表里，可以稍后再试一次。").assertExists()
        compose.onNodeWithText("平板二号").assertExists()
    }

    @Test
    fun `新消息通知的标题用别名`() {
        val graph = testGraph()
        // 默认端口被真机上的 RemoteSync 占着，换个空端口再起服务
        assertTrue(graph.settings.update { it.copy(port = ServerSocket(0).use { it.localPort }) })
        Shadows.shadowOf(RuntimeEnvironment.getApplication()).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        val peer = addDevice()
        show()

        openRenameDialog("平板")
        confirmRename("  平板二号  ")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("平板二号").fetchSemanticsNodes().isNotEmpty() }

        graph.start()
        try {
            val message = Message(
                id = newId(), peerId = peer.id, direction = MessageDirection.RECEIVED,
                kind = MessageKind.TEXT, text = "收到吗", createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
            )
            receiveText(graph, peer.id, "收到吗")
            graph.receiver.onReceived?.invoke(message)
            val manager = Shadows.shadowOf(graph.app.getSystemService(NotificationManager::class.java))
            compose.waitUntil(5_000) { manager.getNotification(message.id.hashCode()) != null }
            val posted = requireNotNull(manager.getNotification(message.id.hashCode()))
            assertEquals("平板二号", posted.extras.getString(Notification.EXTRA_TITLE))
        } finally {
            graph.stop()
        }
    }

    @Test
    @Config(qualifiers = "w768dp-h800dp-mdpi")
    fun `宽屏下改名后会话头显示别名`() {
        val graph = testGraph()
        val peer = addDevice()
        val viewModel = testViewModel()
        compose.show { MainScreen(viewModel, openRequest = null) }

        // 这个宽度下开输入框的对话框会踩 Robolectric 的对话框冻结坑，改名从界面模型进
        viewModel.renamePeer(peer, "  平板二号  ")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("平板二号").fetchSemanticsNodes().size >= 2 }
        compose.onAllNodesWithText("平板二号").assertCountEquals(2)
        compose.onNodeWithText("100.64.1.8:57290").assertExists()
    }
}
