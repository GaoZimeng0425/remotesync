package dev.local.remotesync

import android.content.Context
import androidx.test.core.app.ApplicationProvider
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

    /** 旧版本存过 connection_mode，值写成什么都忽略，令牌不能跟着换掉 */
    @Test
    fun aLeftoverConnectionModeIsIgnoredAndTheTokenKept() {
        val token = SettingsStore(context).config.token
        for (value in listOf("feilian", "weird-mode")) {
            preferences.edit().putString("connection_mode", value).commit()
            assertEquals(token, SettingsStore(context).config.token)
        }
    }
}
