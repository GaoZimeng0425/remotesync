package dev.local.remotesync

import android.content.Context
import dev.local.remotesync.data.SendKey
import dev.local.remotesync.data.SettingsStore
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** 回车发不发送的判断（SPEC §5.5「发送键」），和 Mac 端是同一组输入与期望值 */
class SendKeyTest {

    @Test
    fun `回车发不发送按两端同一张表来判`() {
        assertFalse(SendKey.sends(enterToSend = false, command = false, shift = false, composing = false))
        assertFalse(SendKey.sends(enterToSend = false, command = false, shift = true, composing = false))
        assertTrue(SendKey.sends(enterToSend = true, command = false, shift = false, composing = false))
        assertFalse(SendKey.sends(enterToSend = true, command = false, shift = true, composing = false))
        assertFalse(SendKey.sends(enterToSend = true, command = false, shift = false, composing = true))
        assertFalse(SendKey.sends(enterToSend = true, command = false, shift = true, composing = true))
        assertTrue(SendKey.sends(enterToSend = false, command = true, shift = false, composing = false))
        assertTrue(SendKey.sends(enterToSend = true, command = true, shift = false, composing = false))
        assertTrue(SendKey.sends(enterToSend = true, command = true, shift = true, composing = false))
        assertFalse(SendKey.sends(enterToSend = true, command = true, shift = false, composing = true))
    }

    @Test
    fun `只有开关开着的 Shift 加回车才是换行`() {
        assertTrue(SendKey.breaksLine(enterToSend = true, command = false, shift = true, composing = false))
        assertFalse(SendKey.breaksLine(enterToSend = false, command = false, shift = true, composing = false))
        assertFalse(SendKey.breaksLine(enterToSend = true, command = false, shift = false, composing = false))
        assertFalse(SendKey.breaksLine(enterToSend = true, command = false, shift = true, composing = true))
        assertFalse(SendKey.breaksLine(enterToSend = true, command = true, shift = true, composing = false))
    }
}

/** SettingsStore 不依赖图形，Robolectric 只为拿到能存取的 SharedPreferences */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class SettingsStoreEnterToSendTest {

    @Test
    fun `回车发送的开关默认是关的，设成开以后新建的 SettingsStore 读出来还是开`() {
        val app = RuntimeEnvironment.getApplication() as Context
        val store = SettingsStore(app)
        assertFalse(store.enterToSend.value)
        store.setEnterToSend(true)
        assertTrue(SettingsStore(app).enterToSend.value)
    }
}
