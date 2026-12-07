package dev.local.remotesync.ui

import android.content.ClipboardManager
import android.content.Context
import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.click
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performTouchInput
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.rules.TestRule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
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
}
