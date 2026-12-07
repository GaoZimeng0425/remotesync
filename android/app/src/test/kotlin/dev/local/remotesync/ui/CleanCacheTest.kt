package dev.local.remotesync.ui

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import dev.local.remotesync.data.newId
import org.junit.Assert.assertFalse
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.rules.TestRule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

/** 设置页「清理缓存」按钮到结果文案的接线。截图看不清这里，用语义树断言 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w768dp-h800dp-mdpi")
class CleanCacheTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    /** 清理跑在 IO 线程，收尾回主线程，先放掉主线程积压的消息再轮询等文案 */
    private fun cleanAndAwait(fragment: String) {
        compose.onNodeWithText("清理缓存").performScrollTo().performClick()
        Shadows.shadowOf(Looper.getMainLooper()).idle()
        compose.waitUntil(5_000) {
            compose.onAllNodesWithText(fragment, substring = true).fetchSemanticsNodes().isNotEmpty()
        }
    }

    /** 释放大小跟着 locale 走，断言只用数量的子串 */
    @Test
    fun `清理缓存删掉孤儿目录并报出数量`() {
        val graph = testGraph()
        val orphan = File(graph.paths.outgoingDirectory, newId()).apply { mkdirs() }
        File(orphan, "孤儿.bin").writeBytes(byteArrayOf(1, 2, 3, 4))
        compose.show { SettingsScreen(testViewModel(), onBack = {}) }
        cleanAndAwait("已清理 1 个文件")
        compose.onNodeWithText("已清理 1 个文件", substring = true).assertExists()
        compose.onNodeWithText("存储").assertExists()
        assertFalse(orphan.exists())
    }

    @Test
    fun `没有可清理的内容时如实提示`() {
        testGraph().paths.outgoingDirectory.listFiles()?.forEach { it.deleteRecursively() }
        compose.show { SettingsScreen(testViewModel(), onBack = {}) }
        cleanAndAwait("没有可清理的内容")
        compose.onNodeWithText("没有可清理的内容").assertExists()
    }
}
