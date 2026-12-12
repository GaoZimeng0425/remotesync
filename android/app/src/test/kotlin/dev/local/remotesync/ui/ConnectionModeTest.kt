package dev.local.remotesync.ui

import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Looper
import android.view.View
import androidx.activity.ComponentActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.InterfaceAddress
import dev.local.remotesync.data.LinkAddresses
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
import kotlin.math.roundToInt

/** 连接方式的设置（SPEC §5.5「连接方式」）：选了立刻生效，「本机地址」跟着方式走 */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w768dp-h800dp-mdpi")
class ConnectionModeTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    /** 每颗胶囊自己是一个单选项，contentDescription 带着这一行的标题和选项的名字 */
    private fun pill(title: String, label: String): SemanticsMatcher =
        SemanticsMatcher("「$title」的选项「$label」") { node ->
            node.config.getOrNull(SemanticsProperties.Role) == Role.RadioButton &&
                node.config.getOrNull(SemanticsProperties.ContentDescription)
                    ?.contains("$title，$label") == true
        }

    private fun awaitPage() {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithText("连接方式").fetchSemanticsNodes().isNotEmpty()
        }
    }

    @Test
    fun `设置页选飞连以后连接方式是飞连`() {
        val settings = testGraph().settings
        val viewModel = testViewModel()
        compose.show { SettingsScreen(viewModel, onBack = {}) }
        awaitPage()

        compose.onNodeWithText("选飞连时，两台设备都连着飞连，或者在同一个局域网里，就能互发。换过来以后要重新扫码配对一次。").assertExists()
        compose.onNode(pill("连接方式", "飞连")).performScrollTo().performClick()
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            settings.connectionMode.value == ConnectionMode.Feilian
        }
        assertEquals(ConnectionMode.Feilian, viewModel.connectionMode.value)
    }

    @Test
    fun `飞连方式下本机地址列出的是 advertised 的地址`() {
        val viewModel = AppViewModel(
            testGraph(),
            links = { LinkAddresses.of(listOf(InterfaceAddress("tun0", "192.168.58.151"), InterfaceAddress("wlan0", "172.28.96.60"))) },
        )
        viewModel.setConnectionMode(ConnectionMode.Feilian)
        compose.show { SettingsScreen(viewModel, onBack = {}) }
        awaitPage()

        compose.onNodeWithText("192.168.58.151:57290").performScrollTo().assertExists()
        compose.onNodeWithText("没有找到可用于飞连的地址。请先连上飞连，或者连上一个局域网。").assertDoesNotExist()
    }

    @Test
    fun `没有可用于飞连的地址时写明该干什么`() {
        val viewModel = AppViewModel(testGraph(), links = { LinkAddresses.of(emptyList()) })
        viewModel.setConnectionMode(ConnectionMode.Feilian)
        compose.show { SettingsScreen(viewModel, onBack = {}) }
        awaitPage()

        compose.onNodeWithText("没有找到可用于飞连的地址。请先连上飞连，或者连上一个局域网。").performScrollTo().assertExists()
    }

    /** 「添加设备」页的说明跟着方式走（SPEC §5.5「连接方式」） */
    @Test
    fun `添加设备页的说明跟连接方式走`() {
        val viewModel = testViewModel()
        compose.show { AddPeerScreen(viewModel, onBack = {}, onScan = {}, scannedHost = null, scannedPort = null, scannedName = null) }
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithText("或手动输入").fetchSemanticsNodes().isNotEmpty()
        }

        compose.onNodeWithText("填对方 RemoteSync 设置里显示的「本机地址」，可以是 MagicDNS 名或 Tailscale IP。").performScrollTo().assertExists()

        viewModel.setConnectionMode(ConnectionMode.Feilian)
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithText("填对方 RemoteSync 设置里显示的「本机地址」，是对方在飞连里的地址。").fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("填对方 RemoteSync 设置里显示的「本机地址」，可以是 MagicDNS 名或 Tailscale IP。").assertDoesNotExist()
    }

    /** 每颗胶囊自己是一个单选项，读屏念得出这是哪一行的哪个选项；选中的有更亮的描边 */
    @Test
    fun `胶囊自己是单选项，念的是这一行的标题加选项名，选中的有描边`() {
        var held: View? = null
        compose.show {
            val view = LocalView.current
            SideEffect { held = view }
            // 玻璃是半透明白，量像素要合成到不透明的黑上，场景里垫一层纯黑
            Box(Modifier.fillMaxSize().background(Color.Black)) {
                ChoiceRow(
                    title = "连接方式",
                    caption = "两个选项",
                    options = listOf(ConnectionMode.Tailscale to "Tailscale", ConnectionMode.Feilian to "飞连"),
                    selected = ConnectionMode.Feilian,
                    onSelect = {},
                )
            }
        }

        // 整行不可点：标题那个节点上没有点击动作
        val title = compose.onNodeWithText("连接方式").fetchSemanticsNode()
        assertFalse("整行不该可点", title.config.contains(SemanticsActions.OnClick))

        // 两颗胶囊都是单选项；读屏聚焦时念的是 contentDescription：这一行的标题加选项的名字
        compose.onNode(pill("连接方式", "飞连")).assertIsSelected()
        compose.onNode(pill("连接方式", "Tailscale")).assertIsNotSelected()

        val image = screenshot(held)
        val selected = topBorderBrightness(image, pillBounds("飞连"))
        val plain = topBorderBrightness(image, pillBounds("Tailscale"))
        // 量出来的底：玻璃胶囊的上边框 101 上下，选中的描边（不透明白 55%）比它亮一截
        assertTrue("选中的上边框该是亮的，实际 $selected", selected in 120..190)
        assertTrue("没选中的上边框该是普通高光，实际 $plain", plain in 70..120)
        assertTrue("选中的要比没选中的亮：$selected 对 $plain", selected - plain > 30)
    }

    /** 胶囊是带单选语义的那一层 */
    private fun pillBounds(label: String) =
        compose.onNode(pill("连接方式", label)).fetchSemanticsNode().boundsInRoot

    /** 把根视图画进位图。Robolectric 下 captureToImage 等不到系统的重绘回调，自己画 */
    private fun screenshot(held: View?): Bitmap {
        val view = checkNotNull(held)
        val image = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        compose.runOnIdle { view.draw(Canvas(image)) }
        return image
    }

    /** 胶囊上边框正中间那颗像素的亮度（红通道）。圆的顶点在横向中点上，描边画在边界以内 */
    private fun topBorderBrightness(image: Bitmap, bounds: Rect): Int {
        val x = ((bounds.left + bounds.right) / 2).roundToInt()
        return image.getPixel(x, bounds.top.roundToInt()).let { android.graphics.Color.red(it) }
    }
}
