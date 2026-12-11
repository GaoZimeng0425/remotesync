package dev.local.remotesync.ui

import android.content.ContentProvider
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import android.os.Looper
import android.provider.MediaStore
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.core.content.FileProvider
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.newId
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
import org.robolectric.shadows.ShadowContentResolver
import org.robolectric.shadows.ShadowToast
import java.io.File
import java.io.IOException
import java.io.FileOutputStream
import java.io.OutputStream

/** 从长按收到的文件，到打开、分享、另存、存进相册，在界面上的整条路 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w768dp-h800dp-mdpi")
class FileActionsTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    private val payload = ByteArray(200_000) { (it % 241).toByte() }

    /** 假相册登记新文件时给出的那一行 */
    private val galleryRow = Uri.withAppendedPath(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, "1")
    private val scratch = File(System.getProperty("java.io.tmpdir"), "remotesync-file-actions-${newId()}").apply { mkdirs() }
    private val app get() = RuntimeEnvironment.getApplication() as Context
    private val resolver get() = app.contentResolver
    private val apkMime = "application/vnd.android.package-archive"
    private lateinit var viewModel: AppViewModel

    /**
     * 顶替系统的相册或者保存框。Robolectric 自带的实现对没登记的地址一律照收不报错，字节却全丢，
     * 验不出「真的写进去了」。这一个登记成提供方，再把往 [row] 写的流换成真写进 scratch 的那一条，每一步都记下来。
     */
    private class FakeStore(
        private val resolver: ContentResolver,
        private val authority: String,
        private val row: Uri,
        private val home: File,
        private val shape: Shape = Shape.WRITABLE,
        private val remembers: Boolean = true,
    ) : ContentProvider() {
        /** 这个位置坏在哪一步 */
        enum class Shape { WRITABLE, FULL }

        val calls = mutableListOf<String>()
        val written = File(home, "存进去的文件")
        var inserted: ContentValues? = null

        fun install() {
            ShadowContentResolver.registerProviderInternal(authority, this)
            Shadows.shadowOf(resolver).registerOutputStreamSupplier(row) { open() }
        }

        // 不能在打开时抛异常：影子类会把它吞掉，照样给一条黑洞流
        private fun open(): OutputStream? {
            calls += "open"
            return when (shape) {
                Shape.WRITABLE -> FileOutputStream(written)
                Shape.FULL -> object : OutputStream() {
                    override fun write(value: Int) = throw IOException("所选的位置写不进去了")
                }
            }
        }

        override fun onCreate() = true

        override fun getType(uri: Uri): String? = null

        override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null

        override fun insert(uri: Uri, values: ContentValues?): Uri {
            calls += "insert"
            inserted = ContentValues(values)
            return row
        }

        override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int {
            calls += "update ${values?.keySet()?.joinToString()}"
            return if (remembers) 1 else 0
        }

        override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int {
            calls += "delete"
            return 1
        }
    }

    @Before
    fun setUp() {
        scratch.mkdirs()
        // FileProvider 把根目录记在静态变量里。Robolectric 每个用例换一个数据目录，先跑的用例会把旧目录留给后面的
        @Suppress("UNCHECKED_CAST")
        val roots = FileProvider::class.java.getDeclaredField("sCache").apply { isAccessible = true }.get(null) as MutableMap<Any?, Any?>
        roots.clear()
    }

    @After
    fun tearDown() {
        scratch.deleteRecursively()
    }

    /** 打开会话，里面有一条收到的文件，文件真的躺在接收目录里 */
    private fun chatWith(name: String, mime: String): Message {
        val mac = seedGraph()
        val file = File(File(testGraph().paths.receivedDirectory, newId()).apply { mkdirs() }, name).apply { writeBytes(payload) }
        val message = Message(
            id = newId(), peerId = mac.id, direction = MessageDirection.RECEIVED,
            kind = MessageKind.FILE, fileName = name, filePath = file.path,
            mimeType = mime, fileSize = payload.size.toLong(), createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
        )
        runBlocking { testGraph().messages.append(message) }
        viewModel = testViewModel()
        compose.show { ChatPane(mac, viewModel, onBack = null) }
        return message
    }

    private fun longPress(name: String) {
        compose.waitUntil(5_000) { compose.onAllNodesWithText(name).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(name).performScrollTo().performTouchInput { longClick() }
        compose.waitForIdle()
    }

    private fun tap(name: String) {
        compose.waitUntil(5_000) { compose.onAllNodesWithText(name).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(name).performScrollTo().performClick()
        compose.waitForIdle()
    }

    /** 等第 [seen] 条之后的那句提示。写文件跑在 IO 线程，说完话回到主线程，先放掉主线程积压的消息 */
    private fun nextToast(seen: Int = ShadowToast.shownToastCount()): String {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            ShadowToast.shownToastCount() > seen
        }
        return requireNotNull(ShadowToast.getTextOfLatestToast())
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
    fun `长按收到的文件弹出操作清单，点取消关掉`() {
        chatWith("季度报表.pdf", "application/pdf")

        longPress("季度报表.pdf")

        for (label in listOf("打开", "分享", "保存到…", "取消")) compose.onNodeWithText(label).assertExists()
        compose.onAllNodesWithText("存进相册").assertCountEquals(0)
        compose.onNodeWithText("取消").performClick()
        compose.onAllNodesWithText("分享").assertCountEquals(0)
    }

    @Test
    fun `图片的清单里多一条存进相册`() {
        chatWith("周末爬山.png", "image/png")

        longPress("周末爬山.png")

        compose.onNodeWithText("存进相册").assertExists()
    }

    /** 自己发的文件在磁盘上留着的只是发送用的副本，不给人从这里拿出去，见 SPEC §5.5 */
    @Test
    fun `自己发的文件长按出的清单只有删除，文件还在也没有打开分享另存`() {
        val mac = seedGraph()
        val copy = File(File(testGraph().paths.outgoingDirectory, "sent-file").apply { mkdirs() }, "已经发出去.zip").apply { writeBytes(payload) }
        runBlocking {
            testGraph().messages.append(
                Message(
                    id = "sent-file", peerId = mac.id, direction = MessageDirection.SENT, kind = MessageKind.FILE,
                    fileName = "已经发出去.zip", filePath = copy.path, mimeType = "application/zip",
                    fileSize = payload.size.toLong(), createdAt = 1, state = MessageState.DELIVERED,
                )
            )
        }
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }

        longPress("已经发出去.zip")

        compose.onNodeWithText("删除").assertExists()
        for (label in listOf("打开", "分享", "保存到…")) compose.onAllNodesWithText(label).assertCountEquals(0)
    }

    @Test
    fun `点打开，交给系统挑应用`() {
        chatWith("季度报表.pdf", "application/pdf")

        longPress("季度报表.pdf")
        compose.onNodeWithText("打开").performClick()

        val chooser = started()
        assertEquals(Intent.ACTION_CHOOSER, chooser.action)
        assertEquals("打开方式", chooser.getStringExtra(Intent.EXTRA_TITLE))
        compose.onAllNodesWithText("分享").assertCountEquals(0)
    }

    @Test
    fun `点分享，系统分享面板里的是这个文件`() {
        chatWith("季度报表.pdf", "application/pdf")

        longPress("季度报表.pdf")
        compose.onNodeWithText("分享").performClick()

        val send = started().getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
        assertEquals(Intent.ACTION_SEND, send?.action)
        assertEquals("application/pdf", send?.type)
        val uri = requireNotNull(send?.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java))
        assertArrayEquals(payload, requireNotNull(resolver.openInputStream(uri)).use { it.readBytes() })
        // 收到分享的应用靠这一位才读得到 content:// 地址。JVM 上验不出系统认不认，只能钉住它带上了
        assertTrue("分享没带上读权限", requireNotNull(send).flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
        compose.onAllNodesWithText("分享").assertCountEquals(0)
    }

    @Test
    fun `点保存到，系统问位置，选好以后文件出现在那里并说一声`() {
        chatWith("季度报表.pdf", "application/pdf")
        val chosen = File(scratch, "我选的位置.pdf")

        longPress("季度报表.pdf")
        compose.onNodeWithText("保存到…").performClick()

        val picker = started()
        assertEquals(Intent.ACTION_CREATE_DOCUMENT, picker.action)
        assertEquals("application/pdf", picker.type)
        assertEquals("季度报表.pdf", picker.getStringExtra(Intent.EXTRA_TITLE))

        viewModel.finishExport(Uri.fromFile(chosen))
        assertEquals("已保存「季度报表.pdf」", nextToast())
        assertArrayEquals(payload, chosen.readBytes())
    }

    @Test
    fun `在保存框里取消，什么都不写`() {
        val message = chatWith("季度报表.pdf", "application/pdf")
        val never = File(scratch, "不该出现的.pdf")

        assertEquals(Intent.ACTION_CREATE_DOCUMENT, requireNotNull(viewModel.startExport(message)).action)
        // 取消以后迟来的结果也不算数
        viewModel.finishExport(null)
        viewModel.finishExport(Uri.fromFile(never))
        settle()

        assertFalse(never.exists())
        assertNull(ShadowToast.getTextOfLatestToast())
    }

    @Test
    fun `保存的位置写不进去时说出文件名和原因，撤掉那里，原文件还在`() {
        val message = chatWith("季度报表.pdf", "application/pdf")
        val place = FakeStore(resolver, "saved", Uri.parse("content://saved/document/7"), scratch, shape = FakeStore.Shape.FULL)
        place.install()

        assertEquals(Intent.ACTION_CREATE_DOCUMENT, requireNotNull(viewModel.startExport(message)).action)
        viewModel.finishExport(Uri.parse("content://saved/document/7"))
        val toast = nextToast()

        assertEquals("没能保存「季度报表.pdf」：所选的位置写不进去了。可以换一个位置再试。", toast)
        assertEquals(listOf("open", "delete"), place.calls)
        assertArrayEquals(payload, File(requireNotNull(message.filePath)).readBytes())
    }

    @Test
    fun `点存进相册，相册里多出这张图，收尾以后才看得见`() {
        chatWith("周末爬山.png", "image/png")
        val gallery = FakeStore(resolver, "media", galleryRow, File(scratch, "gallery").apply { mkdirs() })
        gallery.install()

        longPress("周末爬山.png")
        compose.onNodeWithText("存进相册").performClick()

        assertEquals("已存进相册", nextToast())
        assertArrayEquals(payload, gallery.written.readBytes())
        assertEquals(listOf("insert", "open", "update is_pending"), gallery.calls)
        val row = requireNotNull(gallery.inserted)
        assertEquals("周末爬山.png", row.getAsString(MediaStore.MediaColumns.DISPLAY_NAME))
        assertEquals("image/png", row.getAsString(MediaStore.MediaColumns.MIME_TYPE))
        assertEquals("Pictures/RemoteSync", row.getAsString(MediaStore.MediaColumns.RELATIVE_PATH))
        assertEquals(1, row.getAsInteger(MediaStore.MediaColumns.IS_PENDING))
    }

    @Test
    fun `相册没记下这个文件时说出来，并撤掉那一行`() {
        val message = chatWith("周末爬山.png", "image/png")
        val gallery = FakeStore(resolver, "media", galleryRow, File(scratch, "gallery").apply { mkdirs() }, remembers = false)
        gallery.install()

        viewModel.saveToGallery(message)
        val toast = nextToast()

        assertEquals("没能存进相册：相册没有记下这个文件。可以再试一次。", toast)
        assertEquals(listOf("insert", "open", "update is_pending", "delete"), gallery.calls)
    }

    /** 长按出只有「删除」的清单那条路在 DeleteMessageTest 里 */
    @Test
    fun `文件已经不在了，点气泡只提示，什么都不交给系统`() {
        val message = chatWith("被删掉的.pdf", "application/pdf")
        assertTrue(File(requireNotNull(message.filePath)).delete())
        val seen = ShadowToast.shownToastCount()

        tap("被删掉的.pdf")
        assertEquals("文件已经不在了", nextToast(seen))

        assertNull(Shadows.shadowOf(compose.activity).nextStartedActivity)
    }

    /** 安装包点一下直接交给系统安装器，由它问用户装不装，不经过「打开方式」 */
    @Test
    fun `点收到的安装包，直接交给系统安装器`() {
        Shadows.shadowOf(app.packageManager).setCanRequestPackageInstalls(true)
        chatWith("RemoteSync-新版.apk", apkMime)

        tap("RemoteSync-新版.apk")

        val install = started()
        assertEquals(Intent.ACTION_VIEW, install.action)
        assertEquals(apkMime, install.type)
        val uri = requireNotNull(install.data)
        assertArrayEquals(payload, requireNotNull(resolver.openInputStream(uri)).use { it.readBytes() })
        assertTrue(install.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
        compose.onAllNodesWithText("安装应用").assertCountEquals(0)
    }

    /** 对方报的类型不一定是安装包的类型，名字对得上也照样安装 */
    @Test
    fun `类型没报对、名字是点 apk 的也当安装包`() {
        Shadows.shadowOf(app.packageManager).setCanRequestPackageInstalls(true)
        chatWith("工具.APK", "application/octet-stream")

        tap("工具.APK")

        assertEquals(apkMime, started().type)
    }

    @Test
    fun `系统还没放行安装时先说一声，点了去设置跳到设置页`() {
        chatWith("RemoteSync-新版.apk", apkMime)

        tap("RemoteSync-新版.apk")

        compose.onNodeWithText("系统还不允许 RemoteSync 安装应用。在设置里允许以后，回来再点一次安装包。").assertExists()
        assertNull(Shadows.shadowOf(compose.activity).nextStartedActivity)

        compose.onNodeWithText("去设置").performClick()

        val settings = started()
        assertEquals(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, settings.action)
        assertEquals("package:dev.local.remotesync", settings.data.toString())
        compose.onAllNodesWithText("安装应用").assertCountEquals(0)
    }

    @Test
    fun `安装包的长按清单里多一条安装`() {
        chatWith("RemoteSync-新版.apk", apkMime)

        longPress("RemoteSync-新版.apk")

        compose.onNodeWithText("安装").assertExists()
        compose.onNodeWithText("分享").assertExists()
    }

    /** 没有这一条声明，系统安装器会拒收 */
    @Test
    fun `清单里声明了请求安装应用`() {
        val info = app.packageManager.getPackageInfo(app.packageName, PackageManager.GET_PERMISSIONS)
        assertTrue(requireNotNull(info.requestedPermissions).contains("android.permission.REQUEST_INSTALL_PACKAGES"))
    }

    @Test
    fun `自己发出去的安装包点了还是挑应用打开`() {
        val mac = seedGraph()
        val copy = File(File(testGraph().paths.outgoingDirectory, "sent-apk").apply { mkdirs() }, "发出去的更新.apk").apply { writeBytes(payload) }
        runBlocking {
            testGraph().messages.append(
                Message(
                    id = "sent-apk", peerId = mac.id, direction = MessageDirection.SENT, kind = MessageKind.FILE,
                    fileName = "发出去的更新.apk", filePath = copy.path, mimeType = apkMime,
                    fileSize = payload.size.toLong(), createdAt = 1, state = MessageState.DELIVERED,
                )
            )
        }
        compose.show { ChatPane(mac, testViewModel(), onBack = null) }

        tap("发出去的更新.apk")

        assertEquals(Intent.ACTION_CHOOSER, started().action)
    }
}
