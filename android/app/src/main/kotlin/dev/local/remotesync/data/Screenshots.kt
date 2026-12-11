package dev.local.remotesync.data

import android.provider.MediaStore
import java.io.File

/** 这台设备上的截图从哪里来。实现碰安卓的类，单测里换成假的 */
interface ScreenshotSource {
    suspend fun recent(): List<Screenshot>
    suspend fun thumbnail(id: String): ByteArray?
    suspend fun find(id: String): Screenshot?
    /** 把原图原样写到 [destination]。这一张不在了返回 false */
    suspend fun copyOriginal(id: String, destination: File): Boolean
}

/** {id} 只认十进制数字串，别的写法按找不到处理 */
object ScreenshotIds {
    fun isValid(raw: String): Boolean = raw.isNotEmpty() && raw.all { it in '0'..'9' }
}

/** 两个截图目录的查询条件。LIKE 前缀匹配，带不带结尾的斜杠、下面有没有子目录都认 */
object ScreenshotQuery {
    val selection: String =
        "${MediaStore.MediaColumns.RELATIVE_PATH} LIKE ? OR ${MediaStore.MediaColumns.RELATIVE_PATH} LIKE ?"
    val arguments: List<String> = listOf("DCIM/Screenshots%", "Pictures/Screenshots%")
    val sortOrder: String = "${MediaStore.Images.Media.DATE_TAKEN} DESC, ${MediaStore.MediaColumns._ID} DESC"
    const val limit = 20
}

object ScreenshotThumbnail {
    const val maxEdge = 512

    /** 2 的整数次幂里「采完最长边还不小于 [maxEdge]」的最大的那个，最小是 1。解码后宽高按整除算 */
    fun sampleSize(width: Int, height: Int, maxEdge: Int = ScreenshotThumbnail.maxEdge): Int {
        val longest = maxOf(width, height)
        var size = 1
        while (longest / (size * 2) >= maxEdge) size *= 2
        return size
    }
}
