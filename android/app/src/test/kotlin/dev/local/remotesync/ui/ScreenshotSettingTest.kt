package dev.local.remotesync.ui

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.ActivityResultRegistryOwner
import androidx.activity.result.contract.ActivityResultContract
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.core.app.ActivityOptionsCompat
import androidx.lifecycle.Lifecycle
import dev.local.remotesync.media.PhotoPermission
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
import org.robolectric.annotation.LooperMode

/** 设置页「截图」开关的整条路：拨开关、系统问权限、批与拒、权限被收走后回来 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w768dp-h800dp-mdpi")
@LooperMode(LooperMode.Mode.PAUSED)
class ScreenshotSettingTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    private val app get() = RuntimeEnvironment.getApplication()
    private val graph get() = testGraph()
    private val permission = PhotoPermission.required

    /** 不给 [answers] 时走真的申请，回的是测试用的替身登记处（null）。给了就换掉结果登记处，每申请一次按顺序派发一个结果，模拟系统对话框回了话 */
    private fun show(vararg answers: Boolean): PermissionAnswer? {
        val answer = if (answers.isEmpty()) null else PermissionAnswer(*answers)
        compose.show {
            if (answer == null) {
                SettingsScreen(testViewModel(), onBack = {})
            } else {
                CompositionLocalProvider(LocalActivityResultRegistryOwner provides answer) {
                    SettingsScreen(testViewModel(), onBack = {})
                }
            }
        }
        return answer
    }

    /** 去了一趟系统设置再回到这一页 */
    private fun returnToPage() {
        compose.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
        compose.activityRule.scenario.moveToState(Lifecycle.State.RESUMED)
    }

    private fun tapSwitch() {
        compose.onNodeWithText(TITLE).performScrollTo().performClick()
        compose.waitForIdle()
    }

    /** 操作是异步落库或回来的，等它做完再断言 */
    private fun waitUntil(condition: () -> Boolean) {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            condition()
        }
    }

    private fun toggleState(): ToggleableState =
        compose.onNodeWithText(TITLE).fetchSemanticsNode().config.getOrNull(SemanticsProperties.ToggleableState)
            ?: error("界面上找不到开关")

    @Test
    fun `开关默认是关的，拨到开时系统被要求读照片`() {
        show()
        assertFalse(graph.settings.screenshotsAllowed.value)
        assertEquals(ToggleableState.Off, toggleState())

        tapSwitch()

        waitUntil { Shadows.shadowOf(compose.activity).lastRequestedPermission != null }
        val asked = requireNotNull(Shadows.shadowOf(compose.activity).lastRequestedPermission)
        assertTrue(asked.requestedPermissions.contains(permission))
        assertFalse(graph.settings.screenshotsAllowed.value)
    }

    @Test
    fun `批了以后开关是开的，库里存的是开`() {
        show(true)

        tapSwitch()

        waitUntil { graph.settings.screenshotsAllowed.value }
        assertTrue(graph.settings.screenshotsAllowed.value)
        assertEquals(ToggleableState.On, toggleState())
        compose.onNodeWithText(DENIED_HINT).assertDoesNotExist()
        compose.onNodeWithText(REVOKED_HINT).assertDoesNotExist()
    }

    @Test
    fun `已经有读照片的权限时，拨到开不问系统，直接存成开`() {
        Shadows.shadowOf(app).grantPermissions(permission)
        // 替身一回话就是拒：真的去问了，开关就开不了
        val answer = show(false)!!

        tapSwitch()

        waitUntil { graph.settings.screenshotsAllowed.value }
        assertEquals(0, answer.launches)
        assertTrue(graph.settings.screenshotsAllowed.value)
        assertEquals(ToggleableState.On, toggleState())
    }

    @Test
    fun `点开关本身也算拨，批了以后库里是开`() {
        show(true)
        compose.onNodeWithText(TITLE).performScrollTo().performClick()
        compose.waitForIdle()

        waitUntil { graph.settings.screenshotsAllowed.value }
        assertTrue(graph.settings.screenshotsAllowed.value)
        assertEquals(ToggleableState.On, toggleState())
        compose.onNodeWithText(DENIED_HINT).assertDoesNotExist()
        compose.onNodeWithText(REVOKED_HINT).assertDoesNotExist()
    }

    @Test
    fun `拒了以后开关还是关的，提示写在开关下面`() {
        show(false)

        tapSwitch()

        waitUntil { compose.onAllNodesWithText(DENIED_HINT).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(DENIED_HINT).assertExists()
        assertFalse(graph.settings.screenshotsAllowed.value)
        assertEquals(ToggleableState.Off, toggleState())
    }

    @Test
    fun `拒了以后去系统设置里给了权限，回到这一页那句提示消失`() {
        show(false)
        tapSwitch()
        waitUntil { compose.onAllNodesWithText(DENIED_HINT).fetchSemanticsNodes().isNotEmpty() }

        Shadows.shadowOf(app).grantPermissions(permission)
        returnToPage()

        waitUntil { compose.onAllNodesWithText(DENIED_HINT).fetchSemanticsNodes().isEmpty() }
        assertFalse(graph.settings.screenshotsAllowed.value)
    }

    @Test
    fun `拒过一次，后来批了，权限又被收走，再拨到关，两句话都不显示`() {
        show(false, true)
        tapSwitch()
        waitUntil { compose.onAllNodesWithText(DENIED_HINT).fetchSemanticsNodes().isNotEmpty() }
        tapSwitch()
        waitUntil { graph.settings.screenshotsAllowed.value }

        Shadows.shadowOf(app).denyPermissions(permission)
        returnToPage()
        waitUntil { compose.onAllNodesWithText(REVOKED_HINT).fetchSemanticsNodes().isNotEmpty() }

        tapSwitch()

        waitUntil { !graph.settings.screenshotsAllowed.value }
        compose.onNodeWithText(DENIED_HINT).assertDoesNotExist()
        compose.onNodeWithText(REVOKED_HINT).assertDoesNotExist()
    }

    @Test
    fun `开关开着、权限被收走时，从设置页回来提示出现，开关照旧开着`() {
        Shadows.shadowOf(app).grantPermissions(permission)
        graph.settings.setScreenshotsAllowed(true)
        show()
        compose.onNodeWithText(TITLE).performScrollTo()
        compose.onNodeWithText(REVOKED_HINT).assertDoesNotExist()

        // 在系统设置里收走权限，回到这一页时重新读
        Shadows.shadowOf(app).denyPermissions(permission)
        returnToPage()

        waitUntil { compose.onAllNodesWithText(REVOKED_HINT).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(REVOKED_HINT).assertExists()
        assertTrue(graph.settings.screenshotsAllowed.value)
        assertEquals(ToggleableState.On, toggleState())
    }

    @Test
    fun `拨到关以后库里存的是关，提示不见了`() {
        graph.settings.setScreenshotsAllowed(true)
        show()
        compose.onNodeWithText(REVOKED_HINT).performScrollTo().assertExists()

        tapSwitch()

        waitUntil { !graph.settings.screenshotsAllowed.value }
        assertFalse(graph.settings.screenshotsAllowed.value)
        compose.onNodeWithText(REVOKED_HINT).assertDoesNotExist()
    }

    companion object {
        private const val TITLE = "允许已配对的设备取这台设备的截图"
        private const val DENIED_HINT = "没有读照片的权限，取截图用不了。请允许 RemoteSync 读取照片。"
        private const val REVOKED_HINT = "读照片的权限没有了，对方取不到截图。关掉再打开可以重新申请。"
    }
}

/** 结果登记处里权限一申请就直接派发结果，模拟系统对话框回了允许或拒绝。回话按申请的先后一个个给，用完以后一直回最后一个 */
private class PermissionAnswer(vararg answers: Boolean) : ActivityResultRegistryOwner {
    private val pending = ArrayDeque(answers.toList())

    /** 被要求申请了几次 */
    var launches = 0
        private set

    override val activityResultRegistry: ActivityResultRegistry = object : ActivityResultRegistry() {
        override fun <I, O> onLaunch(requestCode: Int, contract: ActivityResultContract<I, O>, input: I, options: ActivityOptionsCompat?) {
            launches += 1
            dispatchResult(requestCode, pending.removeFirstOrNull() ?: answers.last())
        }
    }
}
