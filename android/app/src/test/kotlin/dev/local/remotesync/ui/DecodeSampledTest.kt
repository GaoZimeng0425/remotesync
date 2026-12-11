package dev.local.remotesync.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.media.ExifInterface
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import java.io.FileOutputStream

/**
 * 解码图片的那一个函数，气泡里的缩略图、看大图层和待发送附件条里的小缩略图都用它（SPEC §5.5）。
 * 造的图是 160×96：蓝底，左上角一块红，右下角一块绿，看四个角就知道图转没转、转得对不对
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [33])
class DecodeSampledTest {
    private val app get() = RuntimeEnvironment.getApplication() as Context
    private val home get() = File(app.cacheDir, "decode-sampled").apply { mkdirs() }
    private val made = mutableListOf<Bitmap>()

    /** 方向标记是 EXIF 的 Orientation。5 到 8 是转 90 度或者 270 度，宽高互换 */
    private val upright = listOf(
        Shaped(1, 160, 96, "红蓝蓝绿"),
        Shaped(2, 160, 96, "蓝红绿蓝"),
        Shaped(3, 160, 96, "绿蓝蓝红"),
        Shaped(4, 160, 96, "蓝绿红蓝"),
        Shaped(5, 96, 160, "红蓝蓝绿"),
        Shaped(6, 96, 160, "蓝红绿蓝"),
        Shaped(7, 96, 160, "绿蓝蓝红"),
        Shaped(8, 96, 160, "蓝绿红蓝"),
    )

    private data class Shaped(val tag: Int, val width: Int, val height: Int, val corners: String)

    @After
    fun tearDown() {
        made.forEach { it.recycle() }
        home.deleteRecursively()
    }

    @Test
    fun `按照片自带的方向转正，八种方向各转各的`() {
        for (want in upright) {
            val bitmap = requireNotNull(decode(photo(want.tag).path, 64)) { "方向 ${want.tag} 解不出来" }

            assertEquals("方向 ${want.tag} 的宽", want.width, bitmap.width)
            assertEquals("方向 ${want.tag} 的高", want.height, bitmap.height)
            assertEquals("方向 ${want.tag} 的四个角", want.corners, cornerColors(bitmap))
        }
    }

    @Test
    fun `没有方向标记的图照原样`() {
        val screenshot = File(home, "截图.png").also { encode(it, Bitmap.CompressFormat.PNG) }
        val untitled = photo(0)

        for (file in listOf(screenshot, untitled)) {
            val bitmap = requireNotNull(decode(file.path, 64)) { "${file.name} 解不出来" }

            assertEquals(file.name, 160, bitmap.width)
            assertEquals(file.name, 96, bitmap.height)
            assertEquals(file.name, "红蓝蓝绿", cornerColors(bitmap))
        }
    }

    /** 采样是 2 的幂，两边除以 2 以后都还够大才降一半 */
    @Test
    fun `采样，4000 乘 3000 按 800 采样，解出 2000 乘 1500`() {
        val file = File(home, "大图.png").also { plain(it, 4000, 3000) }

        val bitmap = requireNotNull(decode(file.path, 800))

        assertEquals(2000, bitmap.width)
        assertEquals(1500, bitmap.height)
    }

    /** 采样按两边里够大的那一侧降，一边降到不够就不降了，不然窄的一边会被削成看不清 */
    @Test
    fun `采样，8000 乘 1000 按 800 采样，不再往下降`() {
        val file = File(home, "宽图.png").also { plain(it, 8000, 1000) }

        val bitmap = requireNotNull(decode(file.path, 800))

        assertEquals(8000, bitmap.width)
        assertEquals(1000, bitmap.height)
    }

    /** 两边除以 2 以后刚好都等于下限，也算够大，照样降一半 */
    @Test
    fun `采样，3200 乘 1600 按 800 采样，两边刚好够大也降一半，解出 1600 乘 800`() {
        val file = File(home, "正好的图.png").also { plain(it, 3200, 1600) }

        val bitmap = requireNotNull(decode(file.path, 800))

        assertEquals(1600, bitmap.width)
        assertEquals(800, bitmap.height)
    }

    /** 三处都靠它给空退回文件图标，或者把看图层关掉 */
    @Test
    fun `内容不是图、传到一半的图、文件不在，都解不出来`() {
        val notImage = File(home, "笔记.png").apply { writeBytes("根本不是图".toByteArray()) }
        val whole = photo(1).readBytes()
        val half = File(home, "半张.jpg").apply { writeBytes(whole.copyOf(whole.size / 2)) }
        val gone = File(home, "已经不在.png")

        assertNull("内容不是图", decode(notImage.path, 64))
        assertNull("传到一半的图", decode(half.path, 64))
        assertNull("文件不在", decode(gone.path, 64))
    }

    /** 离四个角往里 3 像素的地方各是什么颜色，顺序是左上、右上、左下、右下 */
    private fun cornerColors(bitmap: Bitmap): String {
        val right = bitmap.width - 4
        val bottom = bitmap.height - 4
        return listOf(3 to 3, right to 3, 3 to bottom, right to bottom).joinToString("") { (x, y) ->
            val pixel = bitmap.getPixel(x, y)
            val red = Color.red(pixel)
            val green = Color.green(pixel)
            val blue = Color.blue(pixel)
            when {
                red > 200 && green < 80 && blue < 80 -> "红"
                green > 200 && red < 80 && blue < 80 -> "绿"
                blue > 200 && red < 80 && green < 80 -> "蓝"
                else -> "?"
            }
        }
    }

    private fun decode(path: String, edge: Int): Bitmap? = decodeSampled(path, edge)?.also { made += it }

    /** 写一张 JPEG，带上「要转多少才正」的方向标记。[tag] 是 0 时不带 */
    private fun photo(tag: Int): File = File(home, "照片$tag.jpg").also { file ->
        encode(file, Bitmap.CompressFormat.JPEG)
        if (tag > 0) {
            ExifInterface(file.path).apply {
                setAttribute(ExifInterface.TAG_ORIENTATION, tag.toString())
                saveAttributes()
            }
        }
    }

    private fun encode(file: File, format: Bitmap.CompressFormat) {
        FileOutputStream(file).use { picture().compress(format, 100, it) }
    }

    /** 写一张 [width]×[height] 的纯红 PNG */
    private fun plain(file: File, width: Int, height: Int) {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        try {
            bitmap.eraseColor(Color.RED)
            FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        } finally {
            bitmap.recycle()
        }
    }

    private fun picture(): Bitmap = Bitmap.createBitmap(160, 96, Bitmap.Config.ARGB_8888).also { image ->
        made += image
        val canvas = Canvas(image)
        canvas.drawColor(Color.BLUE)
        val paint = Paint()
        paint.color = Color.RED
        canvas.drawRect(0f, 0f, 40f, 24f, paint)
        paint.color = Color.GREEN
        canvas.drawRect(120f, 72f, 160f, 96f, paint)
    }
}
