package dev.local.remotesync.data

/** 文字里的网址（SPEC §5.5）。和 Mac 端的 Links.swift 是同一套规则，单测也是同一组用例，改动要两边一起 */
object Links {
    /** [start] 含、[end] 不含。气泡里画出来的还是原文的这一段，点了打开 [url] */
    class Match(val start: Int, val end: Int, val url: String)

    /** 紧挨在开头前面的这些字符说明它是别的名字里的一段，例如 somewww.png */
    private val glued = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/+-".toSet()

    fun find(text: String): List<Match> {
        // 多数消息里没有网址，先用便宜的查找筛一遍
        if (!text.contains("://", ignoreCase = true) && !text.contains("www.", ignoreCase = true)) return emptyList()
        // 开头后面只认网址里放得下的字符：ASCII 是 RFC 3986 的那一份，其余只有文字，所以全角的标点和符号会断开
        val opener = Regex("""(?i)(?:https?://|www\.)[A-Za-z0-9\-._~!$&'()*+,;=:@/?#\[\]%\p{L}\p{M}\p{N}]*""")
        val result = mutableListOf<Match>()
        var cursor = 0
        while (true) {
            val found = opener.find(text, cursor) ?: break
            val start = found.range.first
            val target = if (start > 0 && text[start - 1] in glued) null else target(found.value)
            if (target == null) {
                cursor = start + 1
                continue
            }
            result.add(Match(start, start + target.first.length, target.second))
            // 正则贪心的一口会把贴在后面、不属于网址的部分一起咬住，里面可能还有下一个网址。从留下的末尾接着找
            cursor = start + target.first.length
        }
        return result
    }

    /** 去掉贴在主机后面的文字和末尾的标点，补上 www. 的方案。没有主机的返回 null */
    private fun target(found: String): Pair<String, String>? {
        val start = hostStart(found) ?: return null
        val kept = trimmingTail(cuttingGluedText(found, start))
        if (start >= kept.length || kept[start] in "/?#") return null
        val bare = kept.startsWith("www.", ignoreCase = true)
        // 方案不分大小写，规范写法是小写。系统的应用按小写的找，交给它以前改过来
        return kept to if (bare) "https://$kept" else kept.take(start - 3).lowercase() + kept.substring(start - 3)
    }

    /** 主机从哪开始：www. 之后，或者方案后面的 // 之后 */
    private fun hostStart(text: String): Int? =
        if (text.startsWith("www.", ignoreCase = true)) 4 else text.indexOf("://").takeIf { it >= 0 }?.plus(3)

    /** 主机以 ASCII 开头时，贴在它后面的非 ASCII 文字不算网址；以非 ASCII 开头的是中文域名，不动 */
    private fun cuttingGluedText(text: String, hostStart: Int): String {
        var hostEnd = hostStart
        while (hostEnd < text.length && text[hostEnd] !in "/?#") hostEnd++
        if (hostStart >= hostEnd || text[hostStart].code >= 0x80) return text
        var end = hostStart
        while (end < hostEnd && text[end].code < 0x80) end++
        return if (end == hostEnd) text else text.substring(0, end)
    }

    /** 末尾的 . , ; : ! ? ' 和不成对的右括号不是网址的一部分 */
    private fun trimmingTail(text: String): String {
        var end = text.length
        while (end > 0) {
            val last = text[end - 1]
            if (last == ')' || last == ']') {
                // 成对的括号是网址的一部分，只去多出来的那一个右括号
                val opener = if (last == ')') '(' else '['
                var balance = 0
                for (index in 0 until end) {
                    if (text[index] == last) balance-- else if (text[index] == opener) balance++
                }
                if (balance >= 0) break
            } else if (last !in ".,;:!?'") {
                break
            }
            end--
        }
        return text.substring(0, end)
    }
}
