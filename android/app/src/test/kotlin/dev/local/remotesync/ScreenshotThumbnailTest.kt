package dev.local.remotesync

import android.content.Context
import dev.local.remotesync.data.SettingsStore
import dev.local.remotesync.data.ScreenshotIds
import dev.local.remotesync.data.ScreenshotThumbnail
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** 缩略图的采样倍数与编号的认法，纯 JVM */
class ScreenshotThumbnailTest {

    @Test
    fun `sampleSize 是 2 的幂里采完最长边还不小于 512 的最大的那个`() {
        assertEquals(4, ScreenshotThumbnail.sampleSize(3408, 2272))
        assertEquals(2, ScreenshotThumbnail.sampleSize(1024, 768))
        assertEquals(1, ScreenshotThumbnail.sampleSize(512, 512))
        assertEquals(1, ScreenshotThumbnail.sampleSize(100, 50))
    }

    @Test
    fun `编号只认十进制数字串，至少一位`() {
        for (raw in listOf("7", "07", "1234567890123")) assertTrue("「$raw」应该认", ScreenshotIds.isValid(raw))
        for (raw in listOf("", "a", "7a", "-1", " 7")) assertFalse("「$raw」不应该认", ScreenshotIds.isValid(raw))
    }
}

/** SettingsStore 不依赖图形，Robolectric 只为拿到能存取的 SharedPreferences */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class SettingsStoreScreenshotsTest {

    @Test
    fun `截图开关默认是关的，设成开以后新建的 SettingsStore 读出来还是开`() {
        val app = RuntimeEnvironment.getApplication() as Context
        val store = SettingsStore(app)
        assertFalse(store.screenshotsAllowed.value)
        store.setScreenshotsAllowed(true)
        assertTrue(SettingsStore(app).screenshotsAllowed.value)
    }
}
