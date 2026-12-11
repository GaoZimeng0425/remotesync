package dev.local.remotesync.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.net.Uri
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.runtime.Composable
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import com.github.takahirom.roborazzi.captureRoboImage
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.ServerState
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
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
import java.io.File
import java.io.FileOutputStream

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
        compose.onNodeWithText("移除设备").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("移除「Mac mini」？").assertExists()
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/remove_dialog.png")
    }

    /** 改名的输入框。宽度限定写 320：更宽的窗口里带输入框的对话框在 Robolectric 下不收敛（robolectric#8460） */
    @Config(qualifiers = "w320dp-h800dp-mdpi")
    @Test
    fun `改名的输入框`() {
        seedGraph()
        compose.show { MainScreen(testViewModel(), openRequest = null) }
        compose.onAllNodesWithText("Mac mini").onFirst().performTouchInput { longClick() }
        compose.waitForIdle()
        compose.onNodeWithText("改名").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("给「Mac mini」起个名字").assertExists()
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/rename_dialog.png")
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
        compose.onNodeWithText("移除设备").performClick()
        compose.onNodeWithText("移除").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("移除设备").fetchSemanticsNodes().isNotEmpty() }
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/remove_notice_dialog.png")
    }

    /** 收到的图片长按出来的操作清单，五行最全。文件名取得长，看标题怎么收 */
    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `收到的文件的操作清单`() {
        val mac = seedGraph()
        val name = "周末爬山-在山顶拍的全景照片-2026年12月6日-发给家里看看.jpg"
        receivedFile(mac, name, 16, "image/jpeg")
        openMessageMenu(mac, name)
        compose.onNodeWithText("存进相册").assertExists()
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/file_actions_dialog.png")
    }

    /** 长按收到的文字出的操作清单，只有复制和删除两行 */
    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `文字消息的操作清单`() {
        val mac = seedGraph()
        openMessageMenu(mac, "晚上一起看球吗？我把回放的链接整理好了。")
        compose.onNodeWithText("复制").assertExists()
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/text_actions_dialog.png")
    }

    /** 长按设备行出的清单，清空会话在移除设备上面 */
    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `设备操作的清单`() {
        seedGraph()
        openDeviceMenu("麦Book Pro 16")
        compose.onNodeWithText("移除设备").assertExists()
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/device_actions_dialog.png")
    }

    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `清空会话的确认框`() {
        seedGraph()
        openDeviceMenu("麦Book Pro 16")
        compose.onNodeWithText("清空会话").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("本机上这个会话的消息和收到的文件会删除，正在发送的消息会留下。对方那边的记录不受影响。").assertExists()
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/clear_conversation_dialog.png")
    }

    /** 删了一条消息、它的文件没删掉时弹的提示框。目录不可写时里面的文件删不掉，渲完要解开，不然临时目录清不掉 */
    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `删除消息的提示框`() {
        val mac = seedGraph()
        val name = "卡住的文件.pdf"
        val directory = receivedFile(mac, name, 16, "application/pdf")
        assertTrue(directory.setWritable(false, false))
        try {
            compose.show { MainScreen(testViewModel(), openRequest = null) }
            compose.waitUntil(5_000) { compose.onAllNodesWithText(name).fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText(name).performTouchInput { longClick() }
            compose.waitForIdle()
            compose.onNodeWithText("删除").performClick()
            compose.waitUntil(5_000) { compose.onAllNodesWithText("删除消息").fetchSemanticsNodes().isNotEmpty() }
            compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/delete_notice_dialog.png")
        } finally {
            directory.setWritable(true, true)
        }
    }

    /** 回形针点开的「添加到消息」清单，照片和文件两行 */
    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `添加到消息的清单`() {
        val mac = seedGraph()
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }
        compose.onNodeWithContentDescription("添加文件").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("照片和截图").assertExists()
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/attach_source_dialog.png")
    }

    /** 待发送的附件条：图片那一格的左边是小缩略图，文字文件那一格照旧是回形针。图里画的是渐变的天空加一轮圆月，看 16dp 够不够认出是什么 */
    @Config(qualifiers = "w400dp-h800dp-mdpi")
    @Test
    fun `待发送的附件条`() {
        val mac = seedGraph()
        val app = RuntimeEnvironment.getApplication() as Context
        val store = PhotoStore(app).apply { attach() }
        val directory = File(app.cacheDir, "render-attachments").apply { mkdirs() }
        val image = File(directory, "夜空.png")
        FileOutputStream(image).use { output ->
            val bitmap = Bitmap.createBitmap(1600, 1000, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            canvas.drawRect(
                0f,
                0f,
                1600f,
                1000f,
                Paint().apply {
                    shader = LinearGradient(0f, 0f, 1600f, 1000f, android.graphics.Color.rgb(24, 36, 96), android.graphics.Color.rgb(232, 150, 86), Shader.TileMode.CLAMP)
                },
            )
            canvas.drawCircle(1180f, 300f, 150f, Paint().apply { color = android.graphics.Color.rgb(255, 244, 214) })
            val mountain = Paint().apply { color = android.graphics.Color.rgb(18, 22, 40) }
            canvas.drawPath(android.graphics.Path().apply { moveTo(0f, 1000f); lineTo(520f, 420f); lineTo(1040f, 1000f); close() }, mountain)
            canvas.drawPath(android.graphics.Path().apply { moveTo(620f, 1000f); lineTo(1180f, 560f); lineTo(1600f, 1000f); close() }, mountain)
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
        }
        val note = File(directory, "笔记.txt").apply { writeText("不是图") }
        fun install(file: File, mime: String): Uri {
            val uri = Uri.parse("content://media/picker/0/com.android.providers.media.photopicker/media/${file.name.hashCode() and 0xffff}")
            store.install(uri, file, file.name, mime)
            return uri
        }
        val model = testViewModel()
        compose.show { ChatPane(mac, model, onBack = null) }
        model.addAttachments(mac.id, listOf(install(image, "image/png"), install(note, "text/plain")))
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithText("笔记.txt").fetchSemanticsNodes().isNotEmpty()
        }
        Thread.sleep(300)
        compose.waitForIdle()
        compose.shoot("composer_attachments")
        directory.deleteRecursively()
    }

    /** 看大图的那一层：黑底，一张横向的图按屏幕等比放大到放得下，上下留黑边，四条颜色看得出没裁切 */
    @Config(qualifiers = "w1200dp-h800dp-mdpi")
    @Test
    fun `看大图的图层`() {
        val mac = seedGraph()
        val name = "四色图.png"
        val directory = File(testGraph().paths.receivedDirectory, newId()).apply { mkdirs() }
        val file = File(directory, name)
        FileOutputStream(file).use { output ->
            val bitmap = Bitmap.createBitmap(1600, 600, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            val paint = Paint()
            for ((index, color) in listOf(android.graphics.Color.RED, android.graphics.Color.GREEN, android.graphics.Color.BLUE, android.graphics.Color.YELLOW).withIndex()) {
                paint.color = color
                canvas.drawRect(0f, index * 150f, 1600f, (index + 1) * 150f, paint)
            }
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
            bitmap.recycle()
        }
        val now = System.currentTimeMillis()
        runBlocking {
            testGraph().messages.append(
                Message(
                    id = newId(), peerId = mac.id, direction = MessageDirection.RECEIVED, kind = MessageKind.FILE,
                    fileName = name, filePath = file.path, mimeType = "image/png", fileSize = file.length(),
                    createdAt = now, receivedAt = now, state = MessageState.DELIVERED,
                )
            )
        }
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }
        compose.waitUntil(5_000) { compose.onAllNodesWithText(name).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(name).performScrollTo().performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithContentDescription(name).fetchSemanticsNodes().isNotEmpty() }
        compose.onNode(isDialog()).captureRoboImage("build/outputs/roborazzi/image_viewer.png")
    }

    private fun chat(name: String, onBack: (() -> Unit)?, extra: Int = 0) {
        val mac = seedGraph(extra)
        render(name) { ChatPane(mac, testViewModel(), onBack) }
    }

    /** 往会话末尾放一条收到的文件消息，文件真的在盘上。返回它所在的目录 */
    private fun receivedFile(mac: Peer, name: String, bytes: Int, mime: String): File {
        val graph = testGraph()
        val directory = File(graph.paths.receivedDirectory, newId()).apply { mkdirs() }
        File(directory, name).writeBytes(ByteArray(bytes))
        val now = System.currentTimeMillis()
        runBlocking {
            graph.messages.append(
                Message(
                    id = newId(), peerId = mac.id, direction = MessageDirection.RECEIVED, kind = MessageKind.FILE,
                    fileName = name, filePath = File(directory, name).path, mimeType = mime, fileSize = bytes.toLong(),
                    createdAt = now, receivedAt = now, state = MessageState.DELIVERED,
                )
            )
        }
        return directory
    }

    /** 打开会话，长按一条消息，等它的操作清单出来 */
    private fun openMessageMenu(mac: Peer, text: String) {
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }
        compose.waitUntil(5_000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(text).performScrollTo().performTouchInput { longClick() }
        compose.waitForIdle()
    }

    /** 宽屏下右边会话的顶栏也写着设备名，长按的是左边列表里的那一个 */
    private fun openDeviceMenu(name: String) {
        compose.show { MainScreen(testViewModel(), openRequest = null) }
        compose.waitUntil(5_000) { compose.onAllNodesWithText(name).fetchSemanticsNodes().size == 2 }
        compose.onAllNodesWithText(name).onFirst().performTouchInput { longClick() }
        compose.waitForIdle()
    }

    private fun render(name: String, content: @Composable () -> Unit) {
        compose.show(content)
        compose.shoot(name)
    }
}
