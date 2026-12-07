package dev.local.remotesync

import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import dev.local.remotesync.net.QrDecode
import dev.local.remotesync.net.YPlane
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class QrDecodeTest {

    private val content =
        """{"app":"remotesync","kind":"pair","protocol":1,"host":"100.119.43.15","port":57290}"""

    /** 黑模块 0、白模块 255 的亮度平面，模拟相机给的 Y 平面。一个模块画 4 像素，贴近真实帧的密度 */
    private fun planeOf(text: String, stridePadding: Int = 0): YPlane {
        val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.MARGIN to 4))
        val modules = matrix.width
        val width = modules * 4
        val height = matrix.height * 4
        val stride = width + stridePadding
        val data = ByteArray(stride * height) { 255.toByte() }
        for (y in 0 until height) {
            for (x in 0 until width) {
                if (matrix.get(x / 4, y / 4)) data[y * stride + x] = 0
            }
        }
        return YPlane(data, width, height, stride)
    }

    /** 测试自己实现的顺时针 90 度旋转，不依赖 QrDecode.rotateCw */
    private fun rotCwOnce(plane: YPlane): YPlane {
        val out = ByteArray(plane.width * plane.height)
        for (y in 0 until plane.height) {
            for (x in 0 until plane.width) {
                out[x * plane.height + (plane.height - 1 - y)] = plane.data[y * plane.stride + x]
            }
        }
        return YPlane(out, plane.height, plane.width, plane.height)
    }

    @Test
    fun decodesUprightPlane() {
        assertEquals(content, QrDecode.decode(planeOf(content)))
    }

    @Test
    fun decodesRotatedPhotosAfterStraightening() {
        val flat = planeOf(content)
        // 歪掉的照片是原平面顺时针转出来的，rotateCw 用同一角度转回正
        mapOf(90 to 3, 180 to 2, 270 to 1).forEach { (degrees, turns) ->
            var photo = flat
            repeat(turns) { photo = rotCwOnce(photo) }
            assertEquals("degrees=$degrees", content, QrDecode.decode(QrDecode.rotateCw(photo, degrees)))
        }
    }

    @Test
    fun decodesPlaneWithRowPadding() {
        assertEquals(content, QrDecode.decode(planeOf(content, stridePadding = 8)))
    }

    @Test
    fun blankPlaneYieldsNull() {
        val data = ByteArray(160 * 120) { 255.toByte() }
        assertNull(QrDecode.decode(YPlane(data, 160, 120, 160)))
    }
}
