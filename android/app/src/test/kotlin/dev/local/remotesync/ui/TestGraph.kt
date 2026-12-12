package dev.local.remotesync.ui

import android.app.Activity
import android.content.ComponentName
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ProviderInfo
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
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
import dev.local.remotesync.data.TransferSample
import dev.local.remotesync.net.PairingCoordinator
import dev.local.remotesync.net.ReceiveServer
import dev.local.remotesync.net.Sender
import dev.local.remotesync.net.ServerState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.rules.TestRule
import org.junit.runners.model.Statement
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.shadows.ShadowContentResolver
import java.io.File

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
    setProgress(graph, "render-m5", TransferSample(fraction = 0.42f, bytesPerSecond = 2_400_000.0, remainingSeconds = 80.0))
    return mac
}

internal fun macOf(graph: Graph): Peer = graph.peers.peers.value.first { it.id == "render-peer-mac" }

/** 进度只有 Sender 自己在更，没有对外的写入口。字段改了名字这里会直接报错，跟着改即可。[sample] 为 null 表示这次传输结束、这一条从表里拿掉 */
internal fun setProgress(graph: Graph, messageId: String, sample: TransferSample?) {
    val field = Sender::class.java.getDeclaredField("_progress")
    field.isAccessible = true
    @Suppress("UNCHECKED_CAST")
    val flow = field.get(graph.sender) as MutableStateFlow<Map<String, TransferSample>>
    flow.value = if (sample == null) flow.value - messageId else flow.value + (messageId to sample)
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
    setContent { TestFrame(content) }
    waitForIdle()
}

/** 测试内容的壳：主题，加一个带 root 标签的满屏盒子。解码换到主线程上，用例里就不起真的后台线程 */
@Composable
private fun TestFrame(content: @Composable () -> Unit) {
    RemoteSyncTheme {
        CompositionLocalProvider(LocalDecodeDispatcher provides Dispatchers.Main.immediate) {
            Box(Modifier.fillMaxSize().testTag("root")) { content() }
        }
    }
}

/** 各个 [RecreatingActivity] 实例共用的内容，重建出来的那一个也照它挂 */
private val shownContent = mutableStateOf<(@Composable () -> Unit)>({})

/** 自己在 onCreate 里挂内容的测试宿主。测试规则的 setContent 只在第一次 onCreate 生效，界面重建（转屏、切深浅色）以后就没有内容了 */
internal class RecreatingActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { TestFrame(shownContent.value) }
    }
}

/** 把界面挂到 [RecreatingActivity] 上并等它稳定。规则要用 createAndroidComposeRule<RecreatingActivity>()，外面套 hostActivityRule(RecreatingActivity::class.java) */
internal fun AndroidComposeTestRule<*, *>.showSurvivingRecreation(content: @Composable () -> Unit) {
    shownContent.value = content
    waitForIdle()
}

/** 路径是相对测试进程的工作目录（模块目录）算的，写成相对路径会掉进源码目录 */
internal fun AndroidComposeTestRule<*, *>.shoot(name: String) {
    onNodeWithTag("root").captureRoboImage("build/outputs/roborazzi/$name.png")
}

/** Compose 测试规则要启动一个 Activity，Robolectric 的测试清单里没有，先手动注册 */
internal fun hostActivityRule(activity: Class<out Activity> = ComponentActivity::class.java): TestRule = TestRule { base, _ ->
    object : Statement() {
        override fun evaluate() {
            val app = RuntimeEnvironment.getApplication()
            val host = ComponentName(app, activity)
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

/**
 * Robolectric 对没登记的 content:// 地址一律给一条空的流，字节读不出来。
 * 登记一个提供方，照片选择器选出的地址才能真的读出名字和字节。
 * 只登记不够，openInputStream 会报 authority 对不上，还要 attachInfo 挂上清单信息。
 */
internal class PhotoStore(private val host: Context) : ContentProvider() {
    private class Row(val file: File, val name: String, val mime: String)

    private val rows = mutableMapOf<String, Row>()

    fun install(uri: Uri, file: File, name: String, mime: String) {
        rows[uri.toString()] = Row(file, name, mime)
    }

    fun attach() {
        ShadowContentResolver.registerProviderInternal("media", this)
        attachInfo(
            host,
            ProviderInfo().apply {
                authority = "media"
                packageName = host.packageName
                exported = true
                name = "media"
            },
        )
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor =
        ParcelFileDescriptor.open(requireNotNull(rows[uri.toString()]?.file) { "没有登记过 $uri" }, ParcelFileDescriptor.MODE_READ_ONLY)

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor {
        val cursor = MatrixCursor(arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE))
        rows[uri.toString()]?.let { cursor.addRow(arrayOf(it.name, it.file.length())) }
        return cursor
    }

    override fun getType(uri: Uri): String? = rows[uri.toString()]?.mime

    override fun onCreate() = true

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
}
