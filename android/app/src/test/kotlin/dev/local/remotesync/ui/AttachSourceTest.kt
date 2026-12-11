package dev.local.remotesync.ui

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Looper
import android.provider.MediaStore
import androidx.activity.ComponentActivity
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.ActivityResultRegistryOwner
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.core.app.ActivityOptionsCompat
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

/** 从点回形针，到照片选择器、文档选择器、取消和没有照片选择器时的退路，在界面上的整条路 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w768dp-h800dp-mdpi")
class AttachSourceTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    private val app get() = RuntimeEnvironment.getApplication() as Context
    private val photos get() = File(app.cacheDir, "attach-source-照片").apply { mkdirs() }
    private lateinit var viewModel: AppViewModel
    private lateinit var mac: Peer

    @After
    fun tearDown() {
        photos.deleteRecursively()
    }

    /** 结果登记处里照片选择器一启动就抛异常，模拟这台机器没有系统照片选择器 */
    private class NoPhotoPicker(private val activity: ComponentActivity) : ActivityResultRegistryOwner {
        override val activityResultRegistry: ActivityResultRegistry = object : ActivityResultRegistry() {
            override fun <I, O> onLaunch(requestCode: Int, contract: ActivityResultContract<I, O>, input: I, options: ActivityOptionsCompat?) {
                if (contract is ActivityResultContracts.PickMultipleVisualMedia) throw ActivityNotFoundException("没有照片选择器")
                activity.startActivityForResult(contract.createIntent(activity, input), requestCode)
            }
        }
    }

    private lateinit var store: PhotoStore
    private var photoId = 42

    private fun installStore() {
        store = PhotoStore(app)
        store.attach()
    }

    /** 在登记过的提供方后面挂一张真的躺在 cacheDir 里的照片，返回照片选择器会给出的地址 */
    private fun photo(name: String, mime: String, bytes: ByteArray): Uri {
        val file = File(photos, name).apply { writeBytes(bytes) }
        val uri = Uri.parse("content://media/picker/0/com.android.providers.media.photopicker/media/$photoId")
        photoId++
        store.install(uri, file, name, mime)
        return uri
    }

    private fun chat() {
        mac = seedGraph()
        viewModel = testViewModel()
        compose.show { ChatPane(mac, viewModel, onBack = null) }
    }

    private fun tapPaperclip() {
        compose.onNodeWithContentDescription("添加文件").performClick()
    }

    private fun started(): Intent = requireNotNull(Shadows.shadowOf(compose.activity).nextStartedActivity) { "什么都没有交给系统" }

    /** 模拟系统照片选择器选好返回：多选结果走 clipData，单张也带 data */
    private fun pickedFromSystem(vararg uris: Uri) {
        val clip = ClipData.newRawUri("图片", uris.first())
        uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
        val back = Intent().apply {
            data = uris.first()
            clipData = clip
        }
        Shadows.shadowOf(compose.activity).receiveResult(Intent(MediaStore.ACTION_PICK_IMAGES), Activity.RESULT_OK, back)
    }

    /** 等后台的事做完：主线程上没有积压，再给它一点时间 */
    private fun settle() {
        repeat(3) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            Thread.sleep(100)
        }
    }

    @Test
    fun `点回形针弹出添加到消息清单，还不交给系统`() {
        chat()

        tapPaperclip()

        compose.onNodeWithText("添加到消息").assertExists()
        compose.onNodeWithText("照片和截图").assertExists()
        compose.onNodeWithText("文件").assertExists()
        assertNull(Shadows.shadowOf(compose.activity).nextStartedActivity)
    }

    @Test
    fun `点照片和截图交给系统照片选择器`() {
        chat()

        tapPaperclip()
        compose.onNodeWithText("照片和截图").performClick()

        compose.onNodeWithText("照片和截图").assertDoesNotExist()
        assertEquals(MediaStore.ACTION_PICK_IMAGES, started().action)
    }

    @Test
    fun `点文件交给系统文档选择器`() {
        chat()

        tapPaperclip()
        compose.onNodeWithText("文件").performClick()

        compose.onNodeWithText("照片和截图").assertDoesNotExist()
        val picked = started()
        assertEquals(Intent.ACTION_OPEN_DOCUMENT, picked.action)
        assertEquals("*/*", picked.type)
        assertTrue(picked.getBooleanExtra(Intent.EXTRA_ALLOW_MULTIPLE, false))
    }

    @Test
    fun `点取消只关掉清单`() {
        chat()

        tapPaperclip()
        compose.onNodeWithText("取消").performClick()

        compose.onNodeWithText("照片和截图").assertDoesNotExist()
        assertNull(Shadows.shadowOf(compose.activity).nextStartedActivity)
    }

    @Test
    fun `照片选择器选出的两张都进了待发送，名字和字节与原文件一致`() {
        chat()
        installStore()
        val firstBytes = ByteArray(24) { (it * 7).toByte() }
        val secondBytes = ByteArray(512) { (it % 251).toByte() }
        val first = photo("山顶的全景.png", "image/png", firstBytes)
        val second = photo("山下的合影.jpg", "image/jpeg", secondBytes)

        tapPaperclip()
        compose.onNodeWithText("照片和截图").performClick()
        pickedFromSystem(first, second)

        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            viewModel.attachments.value[mac.id]?.size == 2
        }
        val pending = requireNotNull(viewModel.attachments.value[mac.id])
        assertEquals("山顶的全景.png", pending[0].name)
        assertEquals("山下的合影.jpg", pending[1].name)
        assertEquals("image/png", pending[0].mimeType)
        assertEquals("image/jpeg", pending[1].mimeType)
        assertArrayEquals(firstBytes, pending[0].file.readBytes())
        assertArrayEquals(secondBytes, pending[1].file.readBytes())
    }

    @Test
    fun `在照片选择器直接返回，待发送还是空的，也不说出错说明`() {
        chat()

        tapPaperclip()
        compose.onNodeWithText("照片和截图").performClick()
        Shadows.shadowOf(compose.activity).receiveResult(Intent(MediaStore.ACTION_PICK_IMAGES), Activity.RESULT_CANCELED, null)
        settle()

        assertTrue(viewModel.attachments.value[mac.id].isNullOrEmpty())
        assertNull(viewModel.composerError.value[mac.id])
    }

    @Test
    fun `机器上没有照片选择器时退回文档选择器`() {
        mac = seedGraph()
        viewModel = testViewModel()
        compose.show {
            CompositionLocalProvider(LocalActivityResultRegistryOwner provides remember { NoPhotoPicker(compose.activity) }) {
                ChatPane(mac, viewModel, onBack = null)
            }
        }

        tapPaperclip()
        compose.onNodeWithText("照片和截图").performClick()

        val picked = started()
        assertEquals(Intent.ACTION_OPEN_DOCUMENT, picked.action)
        assertEquals("*/*", picked.type)
    }
}
