package dev.local.remotesync.data

/** 收到的文件名只当显示名用；落盘前去掉路径成分和控制字符 */
object FileName {
    private const val maxCodePoints = 240

    /** Linux 文件名上限是 255 字节。按字符截到 240 之后，汉字多的名字仍然会超，落盘前要再按字节截一次 */
    private const val maxBytes = 240
    private const val maxExtensionBytes = 64

    fun sanitized(raw: String): String {
        var name = lastPathComponent(raw)
        val replaced = StringBuilder(name.length)
        name.codePoints().forEach { scalar ->
            replaced.appendCodePoint(if (isForbidden(scalar)) '_'.code else scalar)
        }
        name = replaced.toString()
        if (name.isEmpty() || name == "." || name == "..") name = "file"
        var index = 0
        var count = 0
        while (index < name.length && count < maxCodePoints) {
            index += Character.charCount(name.codePointAt(index))
            count++
        }
        return name.substring(0, index)
    }

    /** 落盘用的名字：超过文件系统的字节上限时截短主体，保住扩展名 */
    fun forDisk(name: String): String {
        if (utf8Length(name, 0, name.length) <= maxBytes) return name
        val dot = name.lastIndexOf('.')
        val extensionStart = if (dot > 0 && utf8Length(name, dot, name.length) <= maxExtensionBytes) dot else name.length
        val budget = maxBytes - utf8Length(name, extensionStart, name.length)
        var index = 0
        var used = 0
        while (index < extensionStart) {
            val bytes = utf8Length(name, index, index + Character.charCount(name.codePointAt(index)))
            if (used + bytes > budget) break
            used += bytes
            index += Character.charCount(name.codePointAt(index))
        }
        return name.substring(0, index) + name.substring(extensionStart)
    }

    private fun lastPathComponent(raw: String): String {
        val withoutSlashes = raw.trimEnd('/')
        return if (withoutSlashes.isEmpty()) "" else withoutSlashes.substringAfterLast('/')
    }

    private fun isForbidden(scalar: Int): Boolean =
        scalar in 0x00..0x1F || scalar in 0x7F..0x9F || scalar == 0x2028 || scalar == 0x2029 ||
            scalar == '\\'.code || scalar == ':'.code

    private fun utf8Length(text: String, from: Int, to: Int): Int {
        var length = 0
        var index = from
        while (index < to) {
            val scalar = text.codePointAt(index)
            length += when {
                scalar < 0x80 -> 1
                scalar < 0x800 -> 2
                scalar < 0x10000 -> 3
                else -> 4
            }
            index += Character.charCount(scalar)
        }
        return length
    }
}
