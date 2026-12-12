package dev.local.remotesync.ui

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.PairingCoordinator
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.rules.TestRule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import android.os.Looper

/** 配对的确认框（SPEC §5.5「配对的确认框」）：换过地址的设备要把新旧地址都说出来 */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w400dp-h800dp-mdpi")
class PairingConfirmTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    private fun awaitDialog() {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithText("同意").fetchSemanticsNodes().isNotEmpty()
        }
    }

    @Test
    fun `没配对过的设备只说名字和来源地址`() {
        compose.show { MainScreen(testViewModel(), openRequest = null) }
        setPendingPairing(testGraph(), pendingPairing)
        awaitDialog()

        compose.onNodeWithText("「陌生设备」请求配对").assertExists()
        compose.onNodeWithText("来自 100.64.0.7。同意后双方可以互发文字和文件。").assertExists()
        setPendingPairing(testGraph(), null)
    }

    @Test
    fun `换过地址的设备把新旧地址都说明白`() {
        compose.show { MainScreen(testViewModel(), openRequest = null) }
        val known = Peer(newId(), "甲", "100.64.0.6", 57290, "known-token-0123456789-abcdefgh")
        setPendingPairing(
            testGraph(),
            PairingCoordinator.Pending(PairRequest("甲", 57290, "known-token-0123456789-abcdefgh"), "100.64.0.7", known),
        )
        awaitDialog()

        compose.onNodeWithText("「甲」请求配对").assertExists()
        compose.onNodeWithText(
            "来自 100.64.0.7。它之前和这台设备配对过，" +
                "地址从 100.64.0.6 变成了 100.64.0.7。同意后按新的地址更新它，会话记录和别名都留着。",
        ).assertExists()
        setPendingPairing(testGraph(), null)
    }

    /** 双栈监听下 IPv4 来源带着 ::ffff: 前缀，确认框里给用户看的是规范形式（SPEC §5.5） */
    @Test
    fun `来源地址显示规范形式，不带 ffff 前缀`() {
        compose.show { MainScreen(testViewModel(), openRequest = null) }
        setPendingPairing(
            testGraph(),
            PairingCoordinator.Pending(PairRequest("平板", 57290, "x"), "::ffff:192.168.58.151"),
        )
        awaitDialog()

        compose.onNodeWithText("来自 192.168.58.151。同意后双方可以互发文字和文件。").assertExists()
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithText("::ffff", substring = true).fetchSemanticsNodes().isEmpty()
        }
        setPendingPairing(testGraph(), null)
    }
}
