package dev.local.remotesync

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.SettingsStore
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** 设置存进真实的 SharedPreferences，写完再读一遍才算落盘 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class SettingsStoreTest {
    private val context: Context get() = ApplicationProvider.getApplicationContext()

    private val preferences
        get() = context.getSharedPreferences("settings", Context.MODE_PRIVATE)

    @Test
    fun `连接方式缺省是 Tailscale`() {
        assertEquals(ConnectionMode.Tailscale, SettingsStore(context).connectionMode.value)
    }

    @Test
    fun `设成飞连以后读出来还是飞连，落盘的是原始值`() {
        SettingsStore(context).setConnectionMode(ConnectionMode.Feilian)
        assertEquals("feilian", preferences.getString("connection_mode", null))
        assertEquals(ConnectionMode.Feilian, SettingsStore(context).connectionMode.value)
    }

    @Test
    fun `原始值不认识的时候还原成 Tailscale`() {
        preferences.edit().putString("connection_mode", "weird-mode").commit()
        assertEquals(ConnectionMode.Tailscale, SettingsStore(context).connectionMode.value)
    }
}
