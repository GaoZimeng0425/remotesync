package dev.local.remotesync.ui

import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.click
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.text.TextLayoutResult
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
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

/** 界面上光看截图看不出来的行为。在 JVM 上跑真实的 Compose 版式，不用真机 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w768dp-h800dp-mdpi")
class UiBehaviorTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    /** 日期分隔线也占列表一格。消息撑过一屏、又跨了好几天时，打开会话要落在最新一条上 */
    @Test
    fun `会话页打开时落在最新一条`() {
        val mac = seedGraph(extra = 40)
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }
        compose.waitUntil(5_000) { compose.onAllNodesWithText(LAST_MESSAGE).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(LAST_MESSAGE).assertIsDisplayed()
        compose.onAllNodesWithText("第 1 条：这是一段用来把列表撑过一屏的对话。").assertCountEquals(0)
    }

    /** 复制键在版式上只占 16，触达区要伸到图标外面，点它左侧 10 的空隙也算点到它 */
    @Test
    fun `复制键的触达区比图标大`() {
        val mac = seedGraph()
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }
        val clipboard = (RuntimeEnvironment.getApplication() as Context).getSystemService(ClipboardManager::class.java)
        val first = "晚上一起看球吗？我把回放的链接整理好了。"
        // 消息是异步从数据库里读出来的。界面空闲下来不等于消息已经到了，先等它出现再点
        compose.waitUntil(5_000) { compose.onAllNodesWithText(first).fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithContentDescription("复制")[0].performTouchInput { click(Offset(-10f, 12f)) }
        compose.waitUntil(5_000) { clipboard.primaryClip?.getItemAt(0)?.text?.toString() == first }
    }

    /** 文字里的网址点了交给系统打开。收到的文字外面还包着一层选中区，点击要能穿过去；点在正文上不开任何东西 */
    @Test
    fun `点文字里的网址用系统打开`() {
        val mac = seedGraph()
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }
        val activity = Shadows.shadowOf(compose.activity)
        val received = "回放在这：https://example.com/replay/42?t=90，看完告诉我。"
        compose.waitUntil(5_000) { compose.onAllNodesWithText(received).fetchSemanticsNodes().isNotEmpty() }
        val bubble = compose.onNodeWithText(received).performScrollTo()

        val plainText = bubble.characterCenter(2)
        bubble.performTouchInput { click(plainText) }
        compose.waitForIdle()
        assertNull(activity.nextStartedActivity)

        val onLink = bubble.characterCenter(received.indexOf("replay/42"))
        bubble.performTouchInput { click(onLink) }
        compose.waitForIdle()
        val opened = requireNotNull(activity.nextStartedActivity) { "点了网址，系统没有收到打开的请求" }
        assertEquals(Intent.ACTION_VIEW, opened.action)
        assertEquals("https://example.com/replay/42?t=90", opened.data.toString())

        // 自己发的那条里是 www. 开头的，打开时补上 https://
        val sent = "好，老时间见。场地在 www.example-court.com/pitch-7，顺便把上一场的比分截个图给我。"
        val sentBubble = compose.onNodeWithText(sent).performScrollTo()
        val onSentLink = sentBubble.characterCenter(sent.indexOf("pitch-7"))
        sentBubble.performTouchInput { click(onSentLink) }
        compose.waitForIdle()
        assertEquals("https://www.example-court.com/pitch-7", activity.nextStartedActivity.data.toString())
    }

    /** 这段文字里第 offset 个字在气泡里的位置，取自真实的版式 */
    private fun SemanticsNodeInteraction.characterCenter(offset: Int): Offset {
        val layouts = mutableListOf<TextLayoutResult>()
        fetchSemanticsNode().config[SemanticsActions.GetTextLayoutResult].action!!.invoke(layouts)
        return layouts.single().getBoundingBox(offset).center
    }
}
