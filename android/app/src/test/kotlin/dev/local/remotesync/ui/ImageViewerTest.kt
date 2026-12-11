package dev.local.remotesync.ui

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.printToString
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.performTouchInput
import androidx.core.content.FileProvider
import androidx.test.espresso.Espresso
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.newId
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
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
import org.robolectric.shadows.ShadowToast
import java.io.File
import java.io.FileOutputStream
import java.io.OutputStream

/** 点会话里的图片气泡：看图层开，点一下或按返回键关，别的文件气泡和长按清单照旧 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w400dp-h800dp-mdpi")
class ImageViewerTest {
    private val compose = createAndroidComposeRule<RecreatingActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule(RecreatingActivity::class.java))
        .around(compose)

    private val app get() = RuntimeEnvironment.getApplication() as Context

    @Before
    fun setUp() {
        clearFileProviderCache()
    }

    @After
    fun tearDown() {
        clearFileProviderCache()
    }

    /** FileProvider 把根目录记在静态变量里，Robolectric 每个用例换一个数据目录；用完清掉，不把本类的目录留给后面的类 */
    private fun clearFileProviderCache() {
        @Suppress("UNCHECKED_CAST")
        val roots = FileProvider::class.java.getDeclaredField("sCache").apply { isAccessible = true }.get(null) as MutableMap<Any?, Any?>
        roots.clear()
    }

    /** 造一张真的图片写进盘上，入库一条已送达的文件消息，打开会话。[broken] 时写进盘上的不是图，[deleted] 时入库前把文件删掉 */
    private fun chatWith(name: String, direction: MessageDirection = MessageDirection.RECEIVED, mime: String = "image/png", broken: Boolean = false, deleted: Boolean = false): File {
        val mac = seedGraph()
        val home = when (direction) {
            MessageDirection.RECEIVED -> File(testGraph().paths.receivedDirectory, newId()).apply { mkdirs() }
            else -> File(testGraph().paths.outgoingDirectory, "sent-image").apply { mkdirs() }
        }
        val file = File(home, name)
        if (broken) {
            file.writeBytes("这不是一张图片".toByteArray())
        } else {
            FileOutputStream(file).use { writePng(it) }
        }
        val message = Message(
            id = newId(), peerId = mac.id, direction = direction, kind = MessageKind.FILE,
            fileName = name, filePath = file.path, mimeType = mime, fileSize = file.length(),
            createdAt = 1, receivedAt = if (direction == MessageDirection.RECEIVED) 1L else null, state = MessageState.DELIVERED,
        )
        if (deleted) assertTrue(file.delete())
        runBlocking { testGraph().messages.append(message) }
        compose.showSurvivingRecreation { ChatPane(mac, testViewModel(), onBack = null) }
        return file
    }

    /** 气泡上点一下这件事的无障碍标签 */
    private fun tapLabelOf(name: String): String? = compose.onNodeWithText(name).fetchSemanticsNode().config[SemanticsActions.OnClick].label

    private fun nextToast(seen: Int): String {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            ShadowToast.shownToastCount() > seen
        }
        return requireNotNull(ShadowToast.getTextOfLatestToast())
    }

    private fun writePng(output: OutputStream) {
        val bitmap = Bitmap.createBitmap(480, 320, Bitmap.Config.ARGB_8888)
        bitmap.eraseColor(android.graphics.Color.RED)
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
        bitmap.recycle()
    }

    private fun tap(name: String) {
        compose.waitUntil(5_000) { compose.onAllNodesWithText(name).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(name).performScrollTo().performClick()
        compose.waitForIdle()
    }

    private fun longPress(name: String) {
        compose.waitUntil(5_000) { compose.onAllNodesWithText(name).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(name).performScrollTo().performTouchInput { longClick() }
        compose.waitForIdle()
    }

    /** 点开看图层，先等那一层挂上（解出来以前是纯黑），再等后台解完图。缩略图没有无障碍描述，按文件名找到的就是看图层里的那一张 */
    private fun openViewer(name: String) {
        tap(name)
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodes(isDialog()).fetchSemanticsNodes().isNotEmpty()
        }
        // 解码在后台、回写隔了一道主线程，等它的时间放宽一倍
        compose.waitUntil(10_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithContentDescription(name).fetchSemanticsNodes().isNotEmpty()
        }
    }

    /** 等后台的事做完：主线程上没有积压，再给它一点时间 */
    private fun settle() {
        repeat(5) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            Thread.sleep(100)
        }
    }

    private fun started(): Intent = requireNotNull(Shadows.shadowOf(compose.activity).nextStartedActivity) { "什么都没有交给系统" }

    @Test
    fun `点收到的图片气泡，看图层出来，图的无障碍描述是这个文件的名字`() {
        val name = "周末爬山.png"
        chatWith(name)

        assertEquals("看大图", tapLabelOf(name))

        openViewer(name)

        compose.onNodeWithContentDescription(name).assertExists()
    }

    @Test
    fun `界面重建以后看图层还开着`() {
        val name = "周末爬山.png"
        chatWith(name)
        openViewer(name)

        compose.activityRule.scenario.recreate()
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithContentDescription(name).fetchSemanticsNodes().isNotEmpty()
        }

        compose.onNodeWithContentDescription(name).assertExists()
    }

    @Test
    fun `点看图层，它关掉，会话还在`() {
        val name = "周末爬山.png"
        chatWith(name)
        openViewer(name)

        compose.onNode(isDialog()).performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithContentDescription(name).fetchSemanticsNodes().isEmpty() }

        compose.onNodeWithText(name).assertExists()
    }

    @Test
    fun `按返回键，看图层关掉`() {
        val name = "周末爬山.png"
        chatWith(name)
        openViewer(name)

        Espresso.pressBack()
        compose.waitUntil(5_000) { compose.onAllNodesWithContentDescription(name).fetchSemanticsNodes().isEmpty() }

        compose.onNodeWithText(name).assertExists()
    }

    @Test
    fun `点自己发的图片气泡，也开看图层`() {
        val name = "出门拍照.jpg"
        chatWith(name, MessageDirection.SENT, mime = "image/jpeg")

        openViewer(name)

        compose.onNodeWithContentDescription(name).assertExists()
    }

    @Test
    fun `点不是图片的文件气泡，不开看图层，照旧交给系统挑应用`() {
        val name = "季度报表.pdf"
        chatWith(name, mime = "application/pdf")

        assertEquals("打开", tapLabelOf(name))
        tap(name)

        assertEquals(Intent.ACTION_CHOOSER, started().action)
        compose.onAllNodesWithContentDescription(name).assertCountEquals(0)
    }

    @Test
    fun `长按图片气泡，操作清单照旧出来`() {
        val name = "周末爬山.png"
        chatWith(name)

        longPress(name)

        compose.onNodeWithText("打开").assertExists()
        compose.onNodeWithText("分享").assertExists()
        compose.onNodeWithText("存进相册").assertExists()
        compose.onNodeWithText("取消").performClick()
        compose.onAllNodesWithContentDescription(name).assertCountEquals(0)
    }

    /** 文件已经不在了就没有图片气泡，按普通文件处理（SPEC §5.5）：只提示，不开看图层 */
    @Test
    fun `图片文件已经不在了，点气泡只提示，不开看图层`() {
        val name = "被清掉的截图.png"
        chatWith(name, deleted = true)
        val seen = ShadowToast.shownToastCount()
        assertEquals("打开", tapLabelOf(name))

        tap(name)
        assertEquals("文件已经不在了", nextToast(seen))

        compose.onAllNodes(isDialog()).assertCountEquals(0)
        assertNull(Shadows.shadowOf(compose.activity).nextStartedActivity)
    }

    /** 图层开过又自己关了，所以点完以后什么都不剩。它自己关掉那一步由下一台用例直接对着组件验 */
    @Test
    fun `图片解不出来时，点气泡最后什么都不剩，也不交给系统`() {
        val name = "坏掉的图.png"
        chatWith(name, broken = true)

        tap(name)
        settle()

        // 图层开过又自己关了：盘上没留下那一层黑
        compose.onAllNodes(isDialog()).assertCountEquals(0)
        compose.onAllNodesWithContentDescription(name).assertCountEquals(0)
        compose.onNodeWithText(name).assertExists()
        assertNull(Shadows.shadowOf(compose.activity).nextStartedActivity)
    }

    @Test
    fun `图解不出来时看图层自己关掉`() {
        val broken = File(app.cacheDir, "坏图-${newId()}.png").apply { writeBytes("这不是一张图片".toByteArray()) }
        var showing by mutableStateOf(true)
        compose.showSurvivingRecreation { if (showing) ImageViewerDialog(broken.path, onDismiss = { showing = false }) }

        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            !showing
        }
        compose.onAllNodes(isDialog()).assertCountEquals(0)
    }
}
