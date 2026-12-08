package dev.local.remotesync.ui

import androidx.activity.ComponentActivity
import androidx.compose.runtime.Composable
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import com.github.takahirom.roborazzi.captureRoboImage
import dev.local.remotesync.net.ServerState
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.rules.TestRule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * 不接真机时把界面在 JVM 上渲成 PNG，看版式用。平时随全量单测跳过，加了 -PrenderScreens=true 才渲染：
 *   ./gradlew :app:testDebugUnitTest --tests "*.RenderScreenTest" -PrenderScreens=true
 * 图在 app/build/outputs/roborazzi/。数据是造出来的，Graph 落在 Robolectric 的临时目录里，不开网络服务。
 * 系统栏不经过 Compose，图标是深是浅在截图里看不出来。
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33])
class RenderScreenTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    @Before
    fun onlyWhenAsked() {
        assumeTrue(System.getProperty("remotesync.renderScreens") == "true")
    }

    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `主界面宽屏双栏`() {
        seedGraph()
        render("main_wide") { MainScreen(testViewModel(), openRequest = null) }
    }

    @Config(qualifiers = "w400dp-h800dp-mdpi")
    @Test
    fun `主界面窄屏设备列表`() {
        seedGraph()
        render("main_narrow") { MainScreen(testViewModel(), openRequest = null) }
    }

    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `一台设备都没配对`() {
        render("empty_wide") { MainScreen(testViewModel(), openRequest = null) }
    }

    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `接收失败`() {
        setServerState(testGraph(), ServerState.Failed("端口 57290 已被占用"))
        seedGraph()
        render("failed_wide") { MainScreen(testViewModel(), openRequest = null) }
    }

    /** 会话页单独渲，覆盖收发文字、文件、排队、发送中、发送失败几种状态 */
    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `会话页宽屏`() {
        chat("chat_wide", onBack = null)
    }

    @Config(qualifiers = "w400dp-h800dp-mdpi")
    @Test
    fun `会话页窄屏`() {
        chat("chat_narrow", onBack = {})
    }

    @Config(qualifiers = "w768dp-h800dp-mdpi")
    @Test
    fun `会话页长历史停在最新一条`() {
        chat("chat_long", onBack = null, extra = 40)
    }

    @Config(qualifiers = "w768dp-h800dp-mdpi")
    @Test
    fun `设置页`() {
        setServerState(testGraph(), ServerState.Failed("端口 57290 已被其他程序占用，请在设置里换一个端口。"))
        seedGraph()
        render("settings_pane") { SettingsScreen(testViewModel(), onBack = {}) }
    }

    @Config(qualifiers = "w400dp-h800dp-mdpi")
    @Test
    fun `添加设备页`() {
        seedGraph()
        render("addpeer_narrow") { AddPeerScreen(testViewModel(), onBack = {}, onScan = {}, scannedHost = null, scannedPort = null, scannedName = null) }
    }

    /** Robolectric 默认不给相机权限，渲的是被拒后的空态 */
    @Config(qualifiers = "w400dp-h800dp-mdpi")
    @Test
    fun `扫码页没有相机权限`() {
        render("scan_blocked_narrow") { ScanPairScreen(onBack = {}, onScanned = {}) }
    }

    /** 对话框开在自己的窗口里，要单独截它的那一层 */
    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `配对确认框`() {
        seedGraph()
        setPendingPairing(testGraph(), pendingPairing)
        compose.show { MainScreen(testViewModel(), openRequest = null) }
        compose.waitForIdle()
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/pair_dialog.png")
    }

    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `移除设备的确认框`() {
        seedGraph()
        compose.show { MainScreen(testViewModel(), openRequest = null) }
        compose.onNodeWithContentDescription("移除「Mac mini」？").assertDoesNotExist()
        compose.onNodeWithText("Mac mini").performTouchInput { longClick() }
        compose.waitForIdle()
        compose.onNodeWithText("移除「Mac mini」？").assertExists()
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/remove_dialog.png")
    }

    /** 移除后弹的提示框。渲的是存不下来的那一种，它带着原因，文字最长 */
    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `移除设备的提示框`() {
        val graph = testGraph()
        seedGraph()
        // 把 peers.json 换成一个目录，对端列表写不进去
        assertTrue(graph.paths.peersFile.delete())
        assertTrue(graph.paths.peersFile.mkdirs())
        compose.show { MainScreen(testViewModel(), openRequest = null) }
        compose.onNodeWithText("Mac mini").performTouchInput { longClick() }
        compose.onNodeWithText("移除").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("移除设备").fetchSemanticsNodes().isNotEmpty() }
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/remove_notice_dialog.png")
    }

    private fun chat(name: String, onBack: (() -> Unit)?, extra: Int = 0) {
        val mac = seedGraph(extra)
        render(name) { ChatPane(mac, testViewModel(), onBack) }
    }

    private fun render(name: String, content: @Composable () -> Unit) {
        compose.show(content)
        compose.shoot(name)
    }
}
