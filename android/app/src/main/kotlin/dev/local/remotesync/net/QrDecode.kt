package dev.local.remotesync.net

import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer

/** 相机亮度平面，data 每行 stride 字节，有效宽度 width */
data class YPlane(val data: ByteArray, val width: Int, val height: Int, val stride: Int)

object QrDecode {

    /** 顺时针旋转 90/180/270 度（0 原样返回）。语义对齐 CameraX 的 rotationDegrees：转这么多才正。 */
    fun rotateCw(plane: YPlane, degrees: Int): YPlane {
        val (data, w, h, stride) = plane
        return when (((degrees % 360) + 360) % 360) {
            90 -> {
                val out = ByteArray(w * h)
                for (y in 0 until h) {
                    for (x in 0 until w) {
                        out[x * h + (h - 1 - y)] = data[y * stride + x]
                    }
                }
                YPlane(out, h, w, h)
            }
            180 -> {
                // 尺寸不变，行尾填充原样保留
                val out = ByteArray(data.size)
                for (y in 0 until h) {
                    for (x in 0 until w) {
                        out[(h - 1 - y) * stride + (w - 1 - x)] = data[y * stride + x]
                    }
                }
                YPlane(out, w, h, stride)
            }
            270 -> {
                val out = ByteArray(w * h)
                for (y in 0 until h) {
                    for (x in 0 until w) {
                        out[(w - 1 - x) * h + y] = data[y * stride + x]
                    }
                }
                YPlane(out, h, w, h)
            }
            else -> plane
        }
    }

    /** 没对准码是常态，解不出来就返回 null：相机帧是外部输入，解码器抛什么都不能让相机页崩掉 */
    fun decode(plane: YPlane): String? {
        val source = PlanarYUVLuminanceSource(
            plane.data,
            plane.stride,
            plane.height,
            0,
            0,
            plane.width,
            plane.height,
            false,
        )
        return try {
            reader.decodeWithState(BinaryBitmap(HybridBinarizer(source))).text
        } catch (_: Exception) {
            null
        } finally {
            reader.reset()
        }
    }

    private val reader = MultiFormatReader().apply {
        setHints(
            mapOf(
                DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
                DecodeHintType.TRY_HARDER to true,
            ),
        )
    }
}
