package dev.local.remotesync.ui

import android.Manifest
import android.content.Intent
import android.os.Looper
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performClick
import dev.local.remotesync.MainActivity
import dev.local.remotesync.TimeoutError
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.net.ServerState
import dev.local.remotesync.waitUntil
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.rules.TestRule
import org.junit.runner.RunWith
import org.junit.runners.model.Statement
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import java.net.ServerSocket
import kotlin.time.Duration.Companion.seconds

/** 单栏下从通知的「打开」冷启动进会话。用完的请求要清掉，退出会话再进来不能再弹一次打开方式 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w400dp-h800dp-mdpi")
class NoticeButtonNarrowTest {
    // 这一版的 Compose 测试规则不能带意图启动，所以用不启动界面的那条规则，界面在用例里自己拉起来
    private val compose = createEmptyComposeRule()
    private var scenario: ActivityScenario<MainActivity>? = null

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(seedRule())
        .around(compose)

    @After
    fun tearDown() {
        scenario?.close()
        // 主界面把前台服务拉起来了，等服务端起来才停得住
        val graph = testGraph()
        runBlocking {
            try {
                waitUntil("接收服务端起来或报失败", 5.seconds) { graph.server.state.value != ServerState.Stopped }
            } catch (_: TimeoutError) {
            }
            graph.stop()
            try {
                waitUntil("接收服务端停下", 15.seconds) { graph.server.state.value == ServerState.Stopped }
            } catch (_: TimeoutError) {
            }
        }
    }

    /** 默认端口本机真在跑的 RemoteSync 占着，主界面一启动就拉起前台服务，端口要在那之前换掉 */
    private fun seedRule(): TestRule = TestRule { base, _ ->
        object : Statement() {
            override fun evaluate() {
                // 不先放行通知权限，主界面一启动就去申请，系统弹出来的授权框也算一个启动的界面
                Shadows.shadowOf(RuntimeEnvironment.getApplication()).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
                val port = ServerSocket(0).use { it.localPort }
                val graph = testGraph()
                graph.settings.update { it.copy(port = port) }
                graph.peers.upsert(Peer(id = PEER_ID, name = PEER_NAME, host = "mbp.tail.ts.net.", port = 57290, token = "token-n"))
                val file = File(File(graph.paths.receivedDirectory, MESSAGE_ID).apply { mkdirs() }, "季度报表.pdf").apply { writeBytes(ByteArray(16)) }
                runBlocking {
                    graph.messages.append(
                        Message(
                            id = MESSAGE_ID, peerId = PEER_ID, direction = MessageDirection.RECEIVED, kind = MessageKind.FILE,
                            fileName = "季度报表.pdf", filePath = file.path, mimeType = "application/pdf", fileSize = 16,
                            createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
                        )
                    )
                }
                base.evaluate()
            }
        }
    }

    /** 等选择器交出来。正向情形用不了一秒 */
    private fun awaitStarted(activity: MainActivity): Intent {
        val deadline = System.currentTimeMillis() + 5_000
        while (System.currentTimeMillis() < deadline) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            Shadows.shadowOf(activity).nextStartedActivity?.let { return it }
            Thread.sleep(20)
        }
        error("等了 5 秒没有启动任何界面")
    }

    /** 等满一秒回头看有没有交出去过界面。正向情形走完用不了一秒 */
    private fun startedAfterRunOut(activity: MainActivity): Intent? {
        repeat(50) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            Shadows.shadowOf(activity).nextStartedActivity?.let { return it }
            Thread.sleep(20)
        }
        return null
    }

    @Test
    fun `退出会话再进来不再弹一次打开方式`() {
        // 这里照 Notifications.kt 的写法拼一份和通知按钮上相同的意图；按钮上真实的那一份在 NoticeButtonTest 里验
        val launched = ActivityScenario.launch<MainActivity>(openIntent())
        scenario = launched
        lateinit var activity: MainActivity
        launched.onActivity { activity = it }

        assertEquals(Intent.ACTION_CHOOSER, awaitStarted(activity).action)
        assertNull(startedAfterRunOut(activity))

        compose.onNodeWithContentDescription("返回").performClick()
        compose.waitForIdle()
        compose.onAllNodesWithText(PEER_NAME).onFirst().performClick()

        assertNull(startedAfterRunOut(activity))
    }

    private companion object {
        const val PEER_ID = "notice-narrow"
        const val PEER_NAME = "麦Book Pro"
        const val MESSAGE_ID = "notice-n1"

        fun openIntent(): Intent = Intent(MainActivity.ACTION_OPEN_FILE)
            .setClassName("dev.local.remotesync", "dev.local.remotesync.MainActivity")
            .putExtra(MainActivity.EXTRA_PEER_ID, PEER_ID)
            .putExtra(MainActivity.EXTRA_MESSAGE_ID, MESSAGE_ID)
            .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
    }
}
