package dev.local.remotesync.ui

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.text.TextLayoutResult
import dev.local.remotesync.Graph
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.TransferSample
import kotlin.math.abs
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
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

/** 发送中的文件气泡那一行：进度条铺满，状态文字连成一段，传完只剩大小 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w768dp-h800dp-mdpi")
@LooperMode(LooperMode.Mode.PAUSED)
class TransferLineTest {
    private companion object {
        const val SENDING_LINE = "42% · 2.4 MB/s · 还要约 1 分 20 秒"
        val RE_STAMP = Regex("\\d{1,2}:\\d{2}")
    }

    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    private fun showChat(): Pair<Graph, Peer> {
        val mac = seedGraph()
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }
        return testGraph() to mac
    }

    /** 消息是异步从库里读的，先等它出现 */
    private fun waitFor(name: String) {
        compose.waitUntil(5_000) { compose.onAllNodesWithText(name).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(name).performScrollTo()
        compose.waitForIdle()
    }

    private fun waitUntil(condition: () -> Boolean) {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            condition()
        }
    }

    /** 和那一行文字在同一行上的时间戳 */
    private fun stampBeside(text: Rect): Rect {
        val stamps = SemanticsMatcher("时间戳") { RE_STAMP.containsMatchIn(it.config.getOrNull(SemanticsProperties.Text)?.joinToString { it.text }.orEmpty()) }
        return compose.onAllNodes(stamps).fetchSemanticsNodes().single {
            abs(it.boundsInRoot.center.y - text.center.y) < text.height
        }.boundsInRoot
    }

    /** 文字没被截短也没放不下，时间戳没被挤到重叠或折行，也没出气泡。气泡贴着消息列的右缘，比根的右缘少 12 的会话内边距 */
    private fun assertLineFits() {
        val node = compose.onNodeWithText(SENDING_LINE).fetchSemanticsNode()
        val text = node.boundsInRoot
        val layouts = mutableListOf<TextLayoutResult>()
        node.config[SemanticsActions.GetTextLayoutResult].action!!.invoke(layouts)
        val layout = layouts.single()
        assertEquals(SENDING_LINE.length, layout.getLineEnd(0))
        assertTrue("文字宽 ${layout.getLineRight(0)}，格子宽 ${text.width}", layout.getLineRight(0) <= text.width + 0.5f)
        val stamp = stampBeside(text)
        assertTrue("那一行右 ${text.right}，时间戳左 ${stamp.left}", stamp.left >= text.right)
        assertTrue("时间戳高 ${stamp.height}，那一行高 ${text.height}，时间戳折行了", stamp.height <= text.height)
        val bubbleRight = compose.onNodeWithTag("root").fetchSemanticsNode().boundsInRoot.right - 12f
        assertTrue("时间戳右 ${stamp.right}，气泡右缘 $bubbleRight", stamp.right <= bubbleRight + 0.5f)
    }

    @Test
    fun `发送中的文件气泡把百分比速度和剩余时间连成一段，文字完整，不出气泡`() {
        showChat()
        waitFor("剪辑工程-打包.zip")

        assertLineFits()
    }

    /** 窄屏下气泡只有 300 出头，那一行连时间戳最容易放不下 */
    @Test
    @Config(sdk = [33], qualifiers = "w400dp-h800dp-mdpi")
    fun `窄屏上那一行也完整，时间戳不折行`() {
        showChat()
        waitFor("剪辑工程-打包.zip")

        assertLineFits()
    }

    /** 三种长短的文字都落在同一个宽度的格子里，速度一跳气泡才不跟着抖 */
    @Test
    fun `文字变了那一格的宽度不变`() {
        val (graph, _) = showChat()
        waitFor("剪辑工程-打包.zip")

        val widths = listOf(
            TransferSample(0.42f, null, null) to "42%",
            TransferSample(0.42f, 2_400_000.0, 80.0) to SENDING_LINE,
            TransferSample(1f, 998_000.0, 3599.0) to "100% · 998 KB/s · 还要约 59 分 59 秒",
        ).map { (sample, text) ->
            setProgress(graph, "render-m5", sample)
            waitUntil { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText(text).fetchSemanticsNode().boundsInRoot.width
        }
        assertEquals(widths[0], widths[1], 0.5f)
        assertEquals(widths[0], widths[2], 0.5f)
    }

    @Test
    fun `样本里只有比例时那一行只有百分比`() {
        val mac = seedGraph()
        setProgress(testGraph(), "render-m5", TransferSample(0.42f, null, null))
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }
        waitFor("剪辑工程-打包.zip")

        compose.onNodeWithText("42%").assertExists()
    }

    @Test
    fun `传完以后这一行只剩文件大小，速度和剩余时间都不见了`() {
        val (graph, _) = showChat()
        waitFor("剪辑工程-打包.zip")

        setProgress(graph, "render-m5", null)
        runBlocking {
            val sending = requireNotNull(graph.messages.find("render-m5", MessageDirection.SENT))
            graph.messages.update(sending.copy(state = MessageState.DELIVERED))
        }
        waitUntil { compose.onAllNodesWithText("1.2 GB").fetchSemanticsNodes().isNotEmpty() }

        compose.onNodeWithText("1.2 GB").assertExists()
        compose.onAllNodesWithText("MB/s", substring = true).assertCountEquals(0)
    }
}
