package dev.local.remotesync.ui

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import dev.local.remotesync.Graph
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.newId
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.rules.TestRule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.annotation.LooperMode
import java.io.File

/** 从长按设备行到弹出结果，移除设备在界面上的整条路。单栏，设备列表是起始页 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w400dp-h800dp-mdpi")
@LooperMode(LooperMode.Mode.PAUSED)
class RemovePeerTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    private fun receive(graph: Graph, peerId: String, name: String): File {
        val directory = File(graph.paths.receivedDirectory, newId()).apply { mkdirs() }
        val file = File(directory, name).apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
        runBlocking {
            graph.messages.append(
                Message(
                    id = newId(), peerId = peerId, direction = MessageDirection.RECEIVED,
                    kind = MessageKind.FILE, fileName = name, filePath = file.path,
                    mimeType = "image/png", fileSize = 4, createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
                )
            )
        }
        return directory
    }

    private fun addDevice(graph: Graph): Peer =
        graph.peers.upsert(Peer("remove-peer", "平板", "100.64.1.8", 57290, "remove-token-0123456789-abcdefghij"))

    /** 长按设备行、点「移除设备」，再点确认框里的「移除」 */
    private fun confirmRemoval() {
        compose.waitUntil(5_000) { compose.onAllNodesWithText("平板").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("平板").performTouchInput { longClick() }
        compose.waitUntil(5_000) { compose.onAllNodesWithText("移除设备").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("移除设备").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("移除「平板」？").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("移除").performClick()
    }

    private fun waitUntilGone(graph: Graph, peer: Peer) {
        compose.waitUntil(5_000) { graph.peers.peers.value.none { it.id == peer.id } }
        compose.waitForIdle()
    }

    private fun dialogIsUp(): Boolean = compose.onAllNodesWithText("移除设备").fetchSemanticsNodes().isNotEmpty()

    @Test
    fun `移除后设备从列表消失，不弹提示`() {
        val graph = testGraph()
        val peer = addDevice(graph)
        val directory = receive(graph, peer.id, "截图.png")
        val viewModel = testViewModel()
        viewModel.select(peer.id)
        compose.show { MainScreen(viewModel, openRequest = null) }

        confirmRemoval()
        waitUntilGone(graph, peer)

        assertNull(viewModel.removalNotice.value)
        compose.onAllNodesWithText("移除设备").assertCountEquals(0)
        compose.onAllNodesWithText("平板").assertCountEquals(0)
        assertFalse(directory.exists())
        assertNull(viewModel.selected.value)
    }

    @Test
    fun `文件删不掉时设备照样移除，弹提示说出没删掉的文件`() {
        val graph = testGraph()
        val peer = addDevice(graph)
        val directory = receive(graph, peer.id, "截图.png").apply {
            setReadable(false, false)
            setWritable(false, false)
        }
        try {
            val viewModel = testViewModel()
            compose.show { MainScreen(viewModel, openRequest = null) }

            confirmRemoval()
            compose.waitUntil(5_000) { dialogIsUp() }

            compose.onNodeWithText("已移除「平板」，但有 1 个收到的文件没删掉，仍占着一点存储空间，不影响使用。").assertExists()
            assertTrue(graph.peers.peers.value.none { it.id == peer.id })
            assertTrue(directory.exists())
            compose.onNodeWithText("好").performClick()
            compose.onAllNodesWithText("移除设备").assertCountEquals(0)
        } finally {
            directory.setWritable(true, true)
            directory.setReadable(true, true)
        }
    }

    @Test
    fun `对端列表存不下来时设备留着，弹提示，再移一次能做完`() {
        val graph = testGraph()
        val peer = addDevice(graph)
        val directory = receive(graph, peer.id, "截图.png")
        // 把 peers.json 换成一个目录，写盘必失败
        assertTrue(graph.paths.peersFile.delete())
        assertTrue(graph.paths.peersFile.mkdirs())
        val viewModel = testViewModel()
        compose.show { MainScreen(viewModel, openRequest = null) }

        confirmRemoval()
        compose.waitUntil(5_000) { dialogIsUp() }

        compose.onNodeWithText("没能移除「平板」：无法保存对端列表：${graph.paths.peersFile.path}。这台设备还留在列表里，可以稍后再试一次。").assertExists()
        compose.onNodeWithText("平板").assertExists()
        assertFalse(directory.exists())
        compose.onNodeWithText("好").performClick()

        assertTrue(graph.paths.peersFile.delete())
        confirmRemoval()
        waitUntilGone(graph, peer)

        assertNull(viewModel.removalNotice.value)
        compose.onAllNodesWithText("移除设备").assertCountEquals(0)
    }
}
