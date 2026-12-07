package dev.local.remotesync.data

import java.security.SecureRandom
import java.util.Base64

object Tokens {
    private const val byteCount = 32
    private val random = SecureRandom()

    /** 32 字节随机数，base64url 无填充，共 43 个字符 */
    fun generate(): String {
        val bytes = ByteArray(byteCount)
        random.nextBytes(bytes)
        return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }

    /** 粘贴来的令牌常带首尾空白或换行 */
    fun normalize(raw: String): String = raw.trim()

    /** 长度与字符集都对得上才算合法，用来在配对时挡掉明显损坏的令牌 */
    fun looksValid(token: String): Boolean = token.length in 20..200 && token.all {
        it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' || it == '_'
    }

    /** 不因内容不同而提前返回，避免用响应时间反推令牌 */
    fun constantTimeEquals(lhs: String, rhs: String): Boolean {
        val left = lhs.toByteArray(Charsets.UTF_8)
        val right = rhs.toByteArray(Charsets.UTF_8)
        var difference = left.size xor right.size
        for (index in 0 until maxOf(left.size, right.size)) {
            val a = if (index < left.size) left[index].toInt() else 0
            val b = if (index < right.size) right[index].toInt() else 0
            difference = difference or (a xor b)
        }
        return difference == 0
    }
}
