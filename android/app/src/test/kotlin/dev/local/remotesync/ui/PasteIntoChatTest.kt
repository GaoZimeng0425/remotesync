package dev.local.remotesync.ui

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.os.Looper
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputContentInfo
import androidx.activity.ComponentActivity
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import dev.local.remotesync.data.Peer
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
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

/** 会话输入框接收粘贴和键盘送来的图，文字照旧进输入框，发送的回归不动 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w768dp-h800dp-mdpi")
class PasteIntoChatTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    private val app get() = RuntimeEnvironment.getApplication() as Context
    private val photos get() = File(app.cacheDir, "paste-into-chat-照片").apply { mkdirs() }
    private lateinit var viewModel: AppViewModel
    private lateinit var mac: Peer

    /** 输入框聚焦以后，键盘经它送内容进来 */
    private var heldView: View? = null

    private var photoId = 100

    @After
    fun tearDown() {
        photos.deleteRecursively()
    }

    private fun chat() {
        mac = seedGraph()
        viewModel = testViewModel()
        showChat()
    }

    /** 把会话页挂上，顺带留下它的根视图，键盘送内容要经过它 */
    private fun showChat() {
        compose.show {
            val view = LocalView.current
            SideEffect { heldView = view }
            ChatPane(mac, viewModel, onBack = null)
        }
    }

    /** 在登记过的提供方后面挂一张真的躺在 cacheDir 里的照片，返回剪贴板会给出的地址 */
    private fun photo(name: String, mime: String, bytes: ByteArray): Uri {
        val store = PhotoStore(app).apply { attach() }
        val file = File(photos, name).apply { writeBytes(bytes) }
        val uri = Uri.parse("content://media/picker/0/com.android.providers.media.photopicker/media/$photoId")
        photoId++
        store.install(uri, file, name, mime)
        return uri
    }

    private fun clipboard(): ClipboardManager = app.getSystemService(ClipboardManager::class.java)

    private fun focusField() {
        compose.onNode(hasSetTextAction()).performClick()
    }

    /** 触发文本框的「粘贴」语义动作，和长按菜单里的粘贴走同一条路 */
    private fun paste() {
        compose.onNode(hasSetTextAction()).performSemanticsAction(SemanticsActions.PasteText)
    }

    /** 断言输入框里的文字。占位文字会被并进字段的语义 Text，只认可编辑的文字 */
    private fun assertFieldText(expected: String) {
        val editable = compose.onNode(hasSetTextAction()).fetchSemanticsNode().config[SemanticsProperties.EditableText]
        assertEquals(expected, editable.toString())
    }

    /** 模拟键盘 commitContent 送图进来 */
    private fun commitImage(uri: Uri): Boolean {
        val connection = requireNotNull(heldView).onCreateInputConnection(EditorInfo())
        return requireNotNull(connection).commitContent(
            InputContentInfo(uri, ClipDescription("图片", arrayOf("image/png")), null),
            0,
            null,
        )
    }

    /** 等后台的事做完：主线程上没有积压，再给它一点时间 */
    private fun settle() {
        repeat(3) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            Thread.sleep(50)
        }
    }

    private fun awaitAttachments(count: Int) {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            viewModel.attachments.value[mac.id]?.size == count
        }
    }

    @Test
    fun `剪贴板里是一张图，粘贴进输入框就进了待发送，输入框没有多出文字`() {
        chat()
        val bytes = ByteArray(64) { (it * 3).toByte() }
        val image = photo("贴进去的截图.png", "image/png", bytes)

        clipboard().setPrimaryClip(ClipData.newRawUri("图片", image))
        settle()
        focusField()
        paste()
        awaitAttachments(1)

        val pending = requireNotNull(viewModel.attachments.value[mac.id])
        assertEquals(1, pending.size)
        assertEquals("贴进去的截图.png", pending[0].name)
        assertEquals("image/png", pending[0].mimeType)
        assertArrayEquals(bytes, pending[0].file.readBytes())
        assertFieldText("")
    }

    @Test
    fun `剪贴板里是一段文字，粘贴进了输入框，待发送不动`() {
        chat()

        clipboard().setPrimaryClip(ClipData.newPlainText("文字", "剪贴板带来的那句话"))
        settle()
        focusField()
        paste()
        settle()

        assertFieldText("剪贴板带来的那句话")
        assertTrue(viewModel.attachments.value[mac.id].isNullOrEmpty())
    }

    @Test
    fun `输入框里已有文字时粘贴一张图，文字还在，图进待发送`() {
        chat()
        val image = photo("先打字再贴的图.jpg", "image/jpeg", ByteArray(16) { it.toByte() })

        focusField()
        compose.onNode(hasSetTextAction()).performTextInput("先打的一行字")
        clipboard().setPrimaryClip(ClipData.newRawUri("图片", image))
        settle()
        paste()
        awaitAttachments(1)

        assertFieldText("先打的一行字")
        assertEquals("image/jpeg", requireNotNull(viewModel.attachments.value[mac.id])[0].mimeType)
    }

    @Test
    fun `键盘送来一张图也进待发送，输入框没有多出文字`() {
        chat()
        val image = photo("键盘送来的图.png", "image/png", ByteArray(32) { (it + 9).toByte() })

        focusField()
        val committed = commitImage(image)
        awaitAttachments(1)

        assertTrue(committed)
        assertEquals("键盘送来的图.png", requireNotNull(viewModel.attachments.value[mac.id])[0].name)
        assertFieldText("")
    }

    @Test
    fun `剪贴板是空的，粘贴什么也不发生`() {
        chat()

        clipboard().clearPrimaryClip()
        settle()
        focusField()
        paste()
        settle()

        assertTrue(viewModel.attachments.value[mac.id].isNullOrEmpty())
        assertFieldText("")
        assertNull(viewModel.composerError.value[mac.id])
    }

    @Test
    fun `打一段文字点发送，输入框清空，会话里出现这条消息`() {
        chat()

        focusField()
        compose.onNode(hasSetTextAction()).performTextInput("自己打出的一行字")
        compose.waitForIdle()
        compose.onNodeWithContentDescription("发送").performClick()
        // 消息异步入库，等输入框清空这个用户看得到的结果
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onNode(hasSetTextAction()).fetchSemanticsNode().config[SemanticsProperties.EditableText].isEmpty()
        }
        settle()

        assertFieldText("")
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithText("自己打出的一行字").fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("自己打出的一行字").assertExists()
    }

    @Test
    fun `输入框只有空白时发送键不可用，打了字才可用`() {
        chat()

        compose.onNodeWithContentDescription("发送").assertIsNotEnabled()

        focusField()
        compose.onNode(hasSetTextAction()).performTextInput("   ")
        compose.waitForIdle()
        compose.onNodeWithContentDescription("发送").assertIsNotEnabled()

        compose.onNode(hasSetTextAction()).performTextInput("有了字")
        compose.waitForIdle()

        compose.onNodeWithContentDescription("发送").assertIsEnabled()
    }

    @Test
    fun `从系统分享进来一段文字，打开会话就出现在输入框里`() {
        mac = seedGraph()
        viewModel = testViewModel()
        assertEquals(mac.id, viewModel.share(emptyList(), "分享来的那句话"))
        showChat()
        settle()

        assertFieldText("分享来的那句话")
    }
}
