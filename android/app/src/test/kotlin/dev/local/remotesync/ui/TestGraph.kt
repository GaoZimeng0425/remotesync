package dev.local.remotesync.ui

import android.content.ComponentName
import android.content.Intent
import android.content.IntentFilter
import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.compose.ui.test.onNodeWithTag
import com.github.takahirom.roborazzi.captureRoboImage
import dev.local.remotesync.Graph
import dev.local.remotesync.RemoteSyncApp
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.Peer
import dev.local.remotesync.net.PairingCoordinator
import dev.local.remotesync.net.ReceiveServer
import dev.local.remotesync.net.Sender
import dev.local.remotesync.net.ServerState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.rules.TestRule
import org.junit.runners.model.Statement
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows

/** 测试用的图：取 Robolectric 临时目录里那一份 */
internal fun testGraph(): Graph = (RuntimeEnvironment.getApplication() as RemoteSyncApp).graph

internal fun testViewModel(): AppViewModel = AppViewModel(testGraph())

/**
 * 造一套假环境：三台设备，第一台 [extra] + 7 条各种状态的消息，跨三天。
 * 后补的 [extra] 条都是对方发来的文字，最后一条的正文是 [LAST_MESSAGE]。
 */
internal const val LAST_MESSAGE = "最后一条消息"

internal fun seedGraph(extra: Int = 0): Peer {
    val graph = testGraph()
    val mac = graph.peers.upsert(
        Peer(
            id = "render-peer-mac",
            name = "麦Book Pro 16",
            host = "mbp-abc123.tail-net.ts.net.",
            port = 57290,
            token = "render-token-mac",
            platform = "macOS",
        )
    )
    graph.peers.upsert(
        Peer(
            id = "render-peer-pad",
            name = "小米 Pad 9 Pro Max",
            host = "100.101.102.103",
            port = 57290,
            token = "render-token-pad",
            platform = "Android",
            addresses = listOf("100.101.102.103"),
        )
    )
    graph.peers.upsert(
        Peer(
            id = "render-peer-mini",
            name = "Mac mini",
            host = "mini-abc123.tail-net.ts.net.",
            port = 57290,
            token = "render-token-mini",
            platform = "macOS",
        )
    )
    val yesterday = System.currentTimeMillis() - 26 * 60 * 60 * 1000L
    val today = System.currentTimeMillis() - 2 * 60 * 60 * 1000L
    val minute = 60 * 1000L
    runBlocking {
        graph.messages.append(
            Message(
                id = "render-m1", peerId = mac.id, direction = MessageDirection.RECEIVED,
                kind = MessageKind.TEXT, text = "晚上一起看球吗？我把回放的链接整理好了。",
                createdAt = yesterday, receivedAt = yesterday, state = MessageState.DELIVERED,
            )
        )
        graph.messages.append(
            Message(
                id = "render-m1b", peerId = mac.id, direction = MessageDirection.RECEIVED,
                kind = MessageKind.TEXT, text = "回放在这：https://example.com/replay/42?t=90，看完告诉我。",
                createdAt = yesterday + minute, receivedAt = yesterday + minute, state = MessageState.DELIVERED,
            )
        )
        graph.messages.append(
            Message(
                id = "render-m2", peerId = mac.id, direction = MessageDirection.SENT,
                kind = MessageKind.TEXT, text = "好，老时间见。场地在 www.example-court.com/pitch-7，顺便把上一场的比分截个图给我。",
                createdAt = yesterday + 2 * minute, state = MessageState.DELIVERED,
            )
        )
        graph.messages.append(
            Message(
                id = "render-m3", peerId = mac.id, direction = MessageDirection.RECEIVED,
                kind = MessageKind.FILE, fileName = "季度报表-第四季度.pdf",
                mimeType = "application/pdf", fileSize = 2_396_160,
                createdAt = today, receivedAt = today, state = MessageState.DELIVERED,
            )
        )
        graph.messages.append(
            Message(
                id = "render-m4", peerId = mac.id, direction = MessageDirection.SENT,
                kind = MessageKind.FILE, fileName = "放映会-开场视频.mov",
                mimeType = "video/quicktime", fileSize = 18_874_368,
                createdAt = today + minute, state = MessageState.QUEUED,
            )
        )
        graph.messages.append(
            Message(
                id = "render-m5", peerId = mac.id, direction = MessageDirection.SENT,
                kind = MessageKind.FILE, fileName = "剪辑工程-打包.zip",
                mimeType = "application/zip", fileSize = 1_207_959_552,
                createdAt = today + 2 * minute, state = MessageState.SENDING,
            )
        )
        graph.messages.append(
            Message(
                id = "render-m6", peerId = mac.id, direction = MessageDirection.SENT,
                kind = MessageKind.TEXT, text = "这条先发过去，你看看格式和排版有没有问题。",
                createdAt = today + 3 * minute, state = MessageState.FAILED,
                error = "对方设备不在线，消息保存在本机，可以点重试。",
            )
        )
        // 每 7 小时一条，凑满一天就多一条日期分隔线：它也占列表一格，滚到最后一条时要把它们算进去
        repeat(extra) { index ->
            val text = if (index == extra - 1) LAST_MESSAGE else "第 ${index + 1} 条：这是一段用来把列表撑过一屏的对话。"
            val createdAt = today + 4 * minute + (index + 1) * 7 * 60 * minute
            graph.messages.append(
                Message(
                    id = "render-x$index", peerId = mac.id, direction = MessageDirection.RECEIVED,
                    kind = MessageKind.TEXT, text = text,
                    createdAt = createdAt, receivedAt = createdAt, state = MessageState.DELIVERED,
                )
            )
        }
    }
    setProgress(graph, "render-m5", 0.42f)
    return mac
}

internal fun macOf(graph: Graph): Peer = graph.peers.peers.value.first { it.id == "render-peer-mac" }

/** 进度只有 Sender 自己在更，没有对外的写入口。字段改了名字这里会直接报错，跟着改即可 */
internal fun setProgress(graph: Graph, messageId: String, fraction: Float) {
    val field = Sender::class.java.getDeclaredField("_progress")
    field.isAccessible = true
    @Suppress("UNCHECKED_CAST")
    val flow = field.get(graph.sender) as MutableStateFlow<Map<String, Float>>
    flow.value = flow.value + (messageId to fraction)
}

internal fun setServerState(graph: Graph, state: ServerState) {
    val field = ReceiveServer::class.java.getDeclaredField("_state")
    field.isAccessible = true
    @Suppress("UNCHECKED_CAST")
    (field.get(graph.server) as MutableStateFlow<ServerState>).value = state
}

internal fun setPendingPairing(graph: Graph, pending: PairingCoordinator.Pending?) {
    val field = PairingCoordinator::class.java.getDeclaredField("state")
    field.isAccessible = true
    @Suppress("UNCHECKED_CAST")
    (field.get(graph.pairing) as MutableStateFlow<PairingCoordinator.Pending?>).value = pending
}

internal val pendingPairing = PairingCoordinator.Pending(PairRequest("陌生设备", 57290, "x"), "100.64.0.7")

/** 把界面挂到测试规则的内容区并等它稳定 */
internal fun AndroidComposeTestRule<*, *>.show(content: @Composable () -> Unit) {
    setContent {
        RemoteSyncTheme {
            Box(Modifier.fillMaxSize().testTag("root")) { content() }
        }
    }
    waitForIdle()
}

/** 路径是相对测试进程的工作目录（模块目录）算的，写成相对路径会掉进源码目录 */
internal fun AndroidComposeTestRule<*, *>.shoot(name: String) {
    onNodeWithTag("root").captureRoboImage("build/outputs/roborazzi/$name.png")
}

/** Compose 测试规则要启动 ComponentActivity，Robolectric 的测试清单里没有它，先手动注册 */
internal fun hostActivityRule(): TestRule = TestRule { base, _ ->
    object : Statement() {
        override fun evaluate() {
            val app = RuntimeEnvironment.getApplication()
            val host = ComponentName(app, ComponentActivity::class.java)
            val pm = Shadows.shadowOf(app.packageManager)
            pm.addActivityIfNotPresent(host)
            pm.addIntentFilterForActivity(
                host,
                IntentFilter(Intent.ACTION_MAIN).apply { addCategory(Intent.CATEGORY_LAUNCHER) },
            )
            base.evaluate()
        }
    }
}
