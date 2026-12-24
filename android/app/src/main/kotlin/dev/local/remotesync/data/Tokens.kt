package dev.local.remotesync.data

/** 线上令牌的格式。生成和比较在 remote-link 的 AccessToken 里 */
object Tokens {
    /** 粘贴来的令牌常带首尾空白或换行 */
    fun normalize(raw: String): String = raw.trim()

    /** 长度与字符集都对得上才算合法，用来在配对时挡掉明显损坏的令牌 */
    fun looksValid(token: String): Boolean = token.length in 20..200 && token.all {
        it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' || it == '_'
    }
}
