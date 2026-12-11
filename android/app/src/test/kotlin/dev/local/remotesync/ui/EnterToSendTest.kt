package dev.local.remotesync.ui

import android.net.Uri
import android.os.Looper
import android.view.View
import android.view.inputmethod.EditorInfo
import androidx.activity.ComponentActivity
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.test.ComposeTimeoutException
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.withKeyDown
import androidx.compose.ui.text.TextRange
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.Peer
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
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
import java.io.File

/** 回车发送的开关接在输入框上，草稿按会话各留各的（SPEC §5.5「发送键」） */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w768dp-h800dp-mdpi")
class EnterToSendTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    private lateinit var viewModel: AppViewModel
    private lateinit var mac: Peer
    private lateinit var pad: Peer

    /** 输入框聚焦以后，组字经输入法连接送进来 */
    private var heldView: View? = null

    /** 宽屏双栏挂上主界面，甲是列表里第一台的会话 */
    private fun setUpChat(enterToSend: Boolean = false) {
        mac = seedGraph()
        pad = testGraph().peers.peers.value.first { it.id == "render-peer-pad" }
        viewModel = testViewModel()
        viewModel.setEnterToSend(enterToSend)
        compose.show {
            val view = LocalView.current
            SideEffect { heldView = view }
            MainScreen(viewModel, openRequest = null)
        }
    }

    private fun fieldText(): String =
        compose.onNode(hasSetTextAction()).fetchSemanticsNode().config[SemanticsProperties.EditableText].toString()

    private fun assertFieldText(expected: String) {
        assertEquals(expected, fieldText())
    }

    private fun focusField() {
        compose.onNode(hasSetTextAction()).performClick()
    }

    private fun type(text: String) {
        compose.onNode(hasSetTextAction()).performTextInput(text)
        compose.waitForIdle()
    }

    /** 发出去的文字从库里的记录看，不数界面。种子里本来就有几条，按正文挑 */
    private fun hasSentText(peerId: String, text: String): Boolean = runBlocking {
        testGraph().messages.messages(peerId).any {
            it.kind == MessageKind.TEXT && it.direction == MessageDirection.SENT && it.text == text
        }
    }

    private fun awaitSentText(peerId: String, text: String) {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            hasSentText(peerId, text)
        }
    }

    private fun awaitFieldCleared() {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            fieldText().isEmpty()
        }
    }

    /** 等一秒，这条文字始终没进库。发送是异步落库的，只看一眼的话发了也还没写进去 */
    private fun assertNothingSent(peerId: String, text: String) {
        assertThrows(ComposeTimeoutException::class.java) {
            compose.waitUntil(1_000) {
                Shadows.shadowOf(Looper.getMainLooper()).idle()
                compose.waitForIdle()
                hasSentText(peerId, text)
            }
        }
    }

    @Test
    fun `开关关着按硬件回车不发送，回车照旧换行`() {
        setUpChat()
        focusField()
        type("你好")
        compose.onNode(hasSetTextAction()).performKeyInput { pressKey(Key.Enter) }
        compose.waitForIdle()

        assertNothingSent(mac.id, "你好")
        assertFieldText("你好\n")
    }

    @Test
    fun `开关关着按 Ctrl 加回车照旧发送，输入框清空`() {
        setUpChat()
        focusField()
        type("你好")
        compose.onNode(hasSetTextAction()).performKeyInput { withKeyDown(Key.CtrlLeft) { pressKey(Key.Enter) } }
        awaitSentText(mac.id, "你好")
        awaitFieldCleared()

        assertFieldText("")
    }

    @Test
    fun `开关关着按 Meta 加回车照旧发送`() {
        setUpChat()
        focusField()
        type("你好")
        compose.onNode(hasSetTextAction()).performKeyInput { withKeyDown(Key.MetaLeft) { pressKey(Key.Enter) } }
        awaitSentText(mac.id, "你好")
        awaitFieldCleared()

        assertFieldText("")
    }

    @Test
    fun `开关关着按小键盘的 Enter 照旧换行`() {
        setUpChat()
        focusField()
        type("你好")
        compose.onNode(hasSetTextAction()).performKeyInput { pressKey(Key.NumPadEnter) }
        compose.waitForIdle()

        assertNothingSent(mac.id, "你好")
        assertFieldText("你好\n")
    }

    @Test
    fun `开关开着按回车就发送，输入框清空`() {
        setUpChat(enterToSend = true)
        focusField()
        type("你好")
        compose.onNode(hasSetTextAction()).performKeyInput { pressKey(Key.Enter) }
        awaitSentText(mac.id, "你好")
        awaitFieldCleared()

        assertFieldText("")
    }

    @Test
    fun `开关开着按小键盘的 Enter 也发送`() {
        setUpChat(enterToSend = true)
        focusField()
        type("你好")
        compose.onNode(hasSetTextAction()).performKeyInput { pressKey(Key.NumPadEnter) }
        awaitSentText(mac.id, "你好")
        awaitFieldCleared()
    }

    @Test
    fun `开关开着按 Shift 加回车换行，不发送`() {
        setUpChat(enterToSend = true)
        focusField()
        type("你好")
        compose.onNode(hasSetTextAction()).performKeyInput { withKeyDown(Key.ShiftLeft) { pressKey(Key.Enter) } }
        compose.waitForIdle()

        assertNothingSent(mac.id, "你好")
        assertFieldText("你好\n")
    }

    @Test
    fun `开关开着按 Shift 加回车，换行插在光标处，选中的字被换掉`() {
        setUpChat(enterToSend = true)
        focusField()
        type("一二三")
        viewModel.draft(mac.id).edit { selection = TextRange(1, 2) }
        compose.onNode(hasSetTextAction()).performKeyInput { withKeyDown(Key.ShiftLeft) { pressKey(Key.Enter) } }
        compose.waitForIdle()

        val field = viewModel.draft(mac.id)
        assertEquals("一\n三", field.text.toString())
        assertEquals(TextRange(2), field.selection)
    }

    @Test
    fun `开关开着按 Meta 加回车照旧发送`() {
        setUpChat(enterToSend = true)
        focusField()
        type("你好")
        compose.onNode(hasSetTextAction()).performKeyInput { withKeyDown(Key.MetaLeft) { pressKey(Key.Enter) } }
        awaitSentText(mac.id, "你好")
    }

    @Test
    fun `开关开着只有附件时按回车把附件发出去`() {
        setUpChat(enterToSend = true)
        focusField()
        val file = File.createTempFile("回车发送", ".txt").also { it.writeText("附件") }
        viewModel.addAttachments(mac.id, listOf(Uri.fromFile(file)))
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            viewModel.attachments.value[mac.id].orEmpty().isNotEmpty()
        }

        compose.onNode(hasSetTextAction()).performKeyInput { pressKey(Key.Enter) }

        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            runBlocking { testGraph().messages.messages(mac.id).any { it.kind == MessageKind.FILE && it.direction == MessageDirection.SENT } }
        }
        assertTrue(viewModel.attachments.value[mac.id].orEmpty().isEmpty())
    }

    @Test
    fun `开关开着组字中按回车不发送`() {
        setUpChat(enterToSend = true)
        focusField()
        val connection = requireNotNull(heldView).onCreateInputConnection(EditorInfo())
        requireNotNull(connection).setComposingText("pin", 1)
        compose.waitForIdle()
        compose.onNode(hasSetTextAction()).performKeyInput { pressKey(Key.Enter) }
        compose.waitForIdle()

        assertNothingSent(mac.id, "pin")
        assertFieldText("pin\n")
    }

    @Test
    fun `开关开着软键盘的发送动作发送，输入框清空`() {
        setUpChat(enterToSend = true)
        focusField()
        type("你好")
        compose.onNode(hasSetTextAction()).performImeAction()
        awaitSentText(mac.id, "你好")
        awaitFieldCleared()

        assertFieldText("")
    }

    @Test
    fun `开关开着组字中按软键盘的发送键不发送`() {
        setUpChat(enterToSend = true)
        focusField()
        val connection = requireNotNull(heldView).onCreateInputConnection(EditorInfo())
        requireNotNull(connection).setComposingText("pin", 1)
        compose.waitForIdle()

        compose.onNode(hasSetTextAction()).performImeAction()
        compose.waitForIdle()

        assertNothingSent(mac.id, "pin")
    }

    @Test
    fun `开关关着软键盘没有发送动作，输入的字原地不动`() {
        setUpChat()
        focusField()
        type("你好")
        assertThrows(AssertionError::class.java) {
            compose.onNode(hasSetTextAction()).performImeAction()
        }
        compose.waitForIdle()

        assertNothingSent(mac.id, "你好")
        assertFieldText("你好")
    }

    @Test
    fun `开关开着输入框只有空格时按回车不发送，也不换行`() {
        setUpChat(enterToSend = true)
        focusField()
        type("   ")
        compose.onNode(hasSetTextAction()).performKeyInput { pressKey(Key.Enter) }
        compose.waitForIdle()

        assertNothingSent(mac.id, "   ")
        assertFieldText("   ")
    }

    @Test
    fun `设置页的「回车发送」拨一下库里跟着变，开关的位置也对，说明一字不差`() {
        viewModel = testViewModel()
        val settings = testGraph().settings
        compose.show { SettingsScreen(viewModel, onBack = {}) }
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithText("回车发送").fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("打开以后，回车就是发送，换行用 Shift+回车。外接键盘上 ⌘↵ 和 Ctrl+↵ 不用打开也能发送。").assertExists()
        assertEquals(ToggleableState.Off, toggleState())

        compose.onNodeWithText("回车发送").performScrollTo().performClick()
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            settings.enterToSend.value
        }
        assertEquals(ToggleableState.On, toggleState())

        compose.onNodeWithText("回车发送").performClick()
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            !settings.enterToSend.value
        }
        assertEquals(ToggleableState.Off, toggleState())
    }

    private fun toggleState(): ToggleableState =
        compose.onNodeWithText("回车发送").fetchSemanticsNode().config[SemanticsProperties.ToggleableState]

    @Test
    fun `草稿按会话各留各的，切走再切回来还在`() {
        setUpChat()
        focusField()
        type("给甲的")

        compose.onAllNodesWithText(pad.name).onFirst().performClick()
        compose.waitForIdle()
        assertFieldText("")

        compose.onAllNodesWithText(mac.name).onFirst().performClick()
        compose.waitForIdle()
        assertFieldText("给甲的")
    }

    @Test
    fun `移除设备时它的草稿一起删掉，别的会话的还在`() {
        setUpChat()
        assertEquals(mac.id, viewModel.selected.value)
        viewModel.draft(mac.id).edit { replace(0, length, "给甲的") }
        viewModel.draft(pad.id).edit { replace(0, length, "给乙的") }

        viewModel.removePeer(mac)
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            viewModel.selected.value != mac.id
        }

        assertNull(viewModel.removalNotice.value)
        assertEquals("", viewModel.draft(mac.id).text.toString())
        assertEquals("给乙的", viewModel.draft(pad.id).text.toString())
    }
}
