package dev.local.remotesync.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.net.Uri
import android.os.Looper
import android.view.View
import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AttachFile
import androidx.compose.material3.Icon
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.test.hasAnySibling
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.dp
import dev.local.remotesync.data.Peer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * 待发送的图片在附件条里用缩略图替掉文件图标，这一格的高矮不变（SPEC §5.5）。
 * 缩略图和图标都没有文字说明，语义树里找不到它们，所以把根视图画进一张位图数像素：
 * 造一张纯红的图，红像素占到多大，缩略图就有多大；回形针另画一个一样的当参照，比笔画。
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33], qualifiers = "w400dp-h800dp-mdpi")
class PendingThumbnailTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val rules: TestRule = RuleChain
        .outerRule(hostActivityRule())
        .around(compose)

    private val app get() = RuntimeEnvironment.getApplication() as Context
    private val sources get() = File(app.cacheDir, "pending-thumbnail").apply { mkdirs() }
    private lateinit var viewModel: AppViewModel
    private lateinit var mac: Peer

    /** Compose 的根视图，位图就是把它画出来的 */
    private var heldView: View? = null

    private var nextPhoto = 700

    @After
    fun tearDown() {
        sources.deleteRecursively()
    }

    /** 挂上一个没有消息的会话。消息和缩略图没有关系，空会话的右上角还给得出放参照图标的地方 */
    private fun chat() {
        mac = testGraph().peers.upsert(
            Peer(id = "thumbnail-peer", name = "麦Book", host = "mbp-abc123.tail-net.ts.net.", port = 57290, token = "thumbnail-token-mac", platform = "macOS"),
        )
        viewModel = testViewModel()
        compose.show {
            val view = LocalView.current
            SideEffect { heldView = view }
            Box(Modifier.fillMaxSize()) {
                ChatPane(mac, viewModel, onBack = null)
                Icon(Icons.Outlined.AttachFile, contentDescription = null, tint = Palette.textSecondary, modifier = Modifier.size(16.dp).offset(REFERENCE_LEFT.dp, REFERENCE_TOP.dp))
            }
        }
    }

    /** 把图片、名字是 png 但内容不是图的文件、文字文件依次加进待发送。同一次调用加进去，先后才是定的 */
    private fun addThreeAttachments() {
        val store = PhotoStore(app).apply { attach() }
        val red = Bitmap.createBitmap(40, 24, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.RED) }
        val png = ByteArrayOutputStream().also { red.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        fun install(name: String, mime: String, bytes: ByteArray): Uri {
            val uri = Uri.parse("content://media/picker/0/com.android.providers.media.photopicker/media/$nextPhoto")
            nextPhoto++
            store.install(uri, File(sources, name).apply { writeBytes(bytes) }, name, mime)
            return uri
        }
        viewModel.addAttachments(
            mac.id,
            listOf(
                install("红图.png", "image/png", png),
                install("坏的图.png", "image/png", "根本不是图".toByteArray()),
                install("笔记.txt", "text/plain", "不是图".toByteArray()),
            ),
        )
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            viewModel.attachments.value[mac.id]?.size == 3
        }
    }

    /** 把根视图画进位图。Robolectric 下 Compose 测试库的 captureToImage 等不到系统的重绘回调，Roborazzi 又只在截图开关打开时才出图，所以自己画 */
    private fun screen(): Bitmap {
        val view = checkNotNull(heldView)
        val image = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        compose.runOnIdle { view.draw(Canvas(image)) }
        return image
    }

    private fun isRed(pixel: Int) = Color.red(pixel) > 200 && Color.green(pixel) < 80 && Color.blue(pixel) < 80

    /** 整屏上红像素的外接矩形。整个配色里只有造出来的那张图是红的，所以它就是缩略图 */
    private fun thumbnailBounds(image: Bitmap): Rect? {
        var left = image.width
        var top = image.height
        var right = -1
        var bottom = -1
        for (y in 0 until image.height) {
            for (x in 0 until image.width) {
                if (isRed(image.getPixel(x, y))) {
                    left = minOf(left, x)
                    top = minOf(top, y)
                    right = maxOf(right, x)
                    bottom = maxOf(bottom, y)
                }
            }
        }
        return if (right < 0) null else Rect(left.toFloat(), top.toFloat(), (right + 1).toFloat(), (bottom + 1).toFloat())
    }

    /** 等缩略图解出来画上。解码在后台，回主线程才画，所以每一轮都让主线程空下来 */
    private fun awaitThumbnail(): Rect {
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            thumbnailBounds(screen()) != null
        }
        return checkNotNull(thumbnailBounds(screen())) { "缩略图没有出现" }
    }

    private fun nameBounds(name: String): Rect = compose.onNodeWithText(name).fetchSemanticsNode().boundsInRoot

    /** 这一格里「移除」键的位置。它在这一格里上下居中，图标和缩略图也是 */
    private fun removeBounds(name: String): Rect =
        compose.onNode(hasContentDescription("移除") and hasAnySibling(hasText(name))).fetchSemanticsNode().boundsInRoot

    /** 一块 16dp 见方区域里的颜色，按行排开 */
    private fun patch(image: Bitmap, left: Int, top: Int): List<Int> =
        (top until top + 16).flatMap { y -> (left until left + 16).map { x -> image.getPixel(x, y) } }

    /** 这一格最前面那块 16dp 见方的区域：名字左边 6dp 再往左 16dp，和「移除」键的顶隔 4dp */
    private fun leadingPatch(image: Bitmap, name: String): List<Int> =
        patch(image, (nameBounds(name).left - 6 - 16).roundToInt(), (removeBounds(name).top + 4).roundToInt())

    /** 哪些像素是图标的笔画。先取这一块里出现最多的颜色当底色，和它差得多的才算笔画。底色随位置变，所以比形状不比颜色 */
    private fun ink(colors: List<Int>): List<Boolean> {
        val fill = colors.groupingBy { it }.eachCount().maxBy { it.value }.key
        return colors.map {
            abs(Color.red(it) - Color.red(fill)) + abs(Color.green(it) - Color.green(fill)) + abs(Color.blue(it) - Color.blue(fill)) > 40
        }
    }

    /** 附件条的高，就是最高的那一格的高。从一格的名字往上找，第一个能滚动的是它 */
    private fun stripHeight(name: String): Float {
        var node: SemanticsNode? = compose.onNodeWithText(name).fetchSemanticsNode()
        while (node != null && !node.config.contains(SemanticsActions.ScrollBy)) node = node.parent
        return checkNotNull(node).boundsInRoot.height
    }

    /**
     * 这一格胶囊的高。在名字左边那条 6dp 的空隙里找上下边框：空隙里只有胶囊的底色和边框。
     * 亮度是量出来的：底色 20，上边框 101，下边框 50，自己画的位图里胶囊外面是 0
     */
    private fun chipHeight(image: Bitmap, name: String): Int {
        val text = nameBounds(name)
        val x = (text.left - 3).roundToInt()
        fun brightness(y: Int) = Color.red(image.getPixel(x, y))
        val top = (text.top.toInt() downTo 0).first { brightness(it) > 60 }
        val bottom = (text.bottom.toInt() until image.height).first { brightness(it) >= 40 }
        return bottom - top + 1
    }

    /** 等后台的事做完：主线程上没有积压，再给它一点时间 */
    private fun settle() {
        repeat(3) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            Thread.sleep(50)
        }
    }

    @Test
    fun `图片附件最前面是 16dp 见方的圆角缩略图，占的正是文件图标的地方`() {
        chat()
        addThreeAttachments()
        val thumbnail = awaitThumbnail()
        val name = nameBounds("红图.png")
        val remove = removeBounds("红图.png")

        assertEquals(16f, thumbnail.width)
        assertEquals(16f, thumbnail.height)
        assertEquals((name.left - 6 - 16).roundToInt().toFloat(), thumbnail.left)
        assertEquals((name.left - 6).roundToInt().toFloat(), thumbnail.right)
        assertEquals(remove.center.y, thumbnail.center.y, 0.01f)

        val image = screen()
        val left = thumbnail.left.roundToInt()
        val top = thumbnail.top.roundToInt()
        fun redish(x: Int, y: Int, least: Int) = Color.red(image.getPixel(x, y)) > least && Color.green(image.getPixel(x, y)) < 60
        // 四个角是圆的：角上那一格还是底色，离角两格就是红，角往里一格也是红
        for ((x, y) in listOf(0 to 0, 15 to 0, 0 to 15, 15 to 15)) {
            assertFalse("($x, $y) 在角上，不该是红的", isRed(image.getPixel(left + x, top + y)))
        }
        for ((x, y) in listOf(8 to 0, 8 to 15, 0 to 8, 15 to 8)) {
            assertTrue("($x, $y) 在边上，该是红的", isRed(image.getPixel(left + x, top + y)))
        }
        assertTrue("(2, 0) 离角两格，该是红的", redish(left + 2, top, 150))
        assertTrue("(0, 2) 离角两格，该是红的", redish(left, top + 2, 150))
        assertTrue("(1, 1) 该是红的", isRed(image.getPixel(left + 1, top + 1)))
        assertTrue("(1, 14) 该是红的", isRed(image.getPixel(left + 1, top + 14)))
    }

    @Test
    fun `换了缩略图，这一格还是 28dp 高，和别的附件一样高`() {
        chat()
        addThreeAttachments()
        awaitThumbnail()

        // 28 是换成缩略图以前量出来的：24dp 的移除键，上下各 2dp
        val image = screen()
        assertEquals(28, chipHeight(image, "红图.png"))
        assertEquals(28, chipHeight(image, "笔记.txt"))
        assertEquals(28f, stripHeight("红图.png"))
    }

    @Test
    fun `文字附件和名字是 png 内容不是图的附件还是文件图标，没有缩略图`() {
        chat()
        addThreeAttachments()
        val thumbnail = awaitThumbnail()
        settle()

        val image = screen()
        // 整屏只有这一块红：缩略图恰好一个
        assertEquals(thumbnail, thumbnailBounds(image))
        val reference = ink(patch(image, REFERENCE_LEFT, REFERENCE_TOP))
        assertTrue("参照的回形针没画出来", reference.count { it } >= 10)
        for (name in listOf("坏的图.png", "笔记.txt")) {
            assertEquals("$name 最前面的不是回形针", reference, ink(leadingPatch(image, name)))
        }
    }

    @Test
    fun `点图片那一格的移除，这一格和缩略图一起没了，别的格还在`() {
        chat()
        addThreeAttachments()
        awaitThumbnail()

        compose.onNode(hasContentDescription("移除") and hasAnySibling(hasText("红图.png"))).performClick()
        compose.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            compose.onAllNodesWithText("红图.png").fetchSemanticsNodes().isEmpty()
        }
        settle()

        assertNull(thumbnailBounds(screen()))
        compose.onNodeWithText("坏的图.png").assertExists()
        compose.onNodeWithText("笔记.txt").assertExists()
        assertEquals(listOf("坏的图.png", "笔记.txt"), viewModel.attachments.value[mac.id]?.map { it.name })
    }

    private companion object {
        /** 参照的回形针画在空会话右上角的位置（像素，密度是 1） */
        const val REFERENCE_LEFT = 372
        const val REFERENCE_TOP = 200
    }
}
