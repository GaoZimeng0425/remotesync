package dev.local.remotesync.data

/**
 * 连接准入：只放行本机连接方式信任的网段和回环（SPEC §3.1）。
 * 解析规则照着 Darwin 的 inet_pton 写，Mac 端用的就是它：IPv4 允许前导零，IPv6 的 `::` 最多省掉 7 组。
 * 不用 InetAddress.getByName，它对非 IP 文本会去查 DNS。
 */
object NetPolicy {
    sealed interface Address {
        class V4(val bytes: ByteArray) : Address
        class V6(val bytes: ByteArray) : Address
    }

    /** 回环两种网都放行，其余的看那种网自己的网段（SPEC §3.1）。IPv4-mapped IPv6 按 IPv4 判 */
    fun isAllowed(host: String, trusted: (Address) -> Boolean): Boolean = when (val address = parse(host)) {
        null -> false
        is Address.V4 -> isLoopbackV4(address.bytes) || trusted(address)
        is Address.V6 -> {
            val mapped = mappedV4(address.bytes)
            if (mapped != null) {
                isLoopbackV4(mapped) || trusted(Address.V4(mapped))
            } else {
                isLoopbackV6(address.bytes) || trusted(address)
            }
        }
    }

    /** 一张地址在不在某种网的网段里，回环不算。IPv4-mapped IPv6 按 IPv4 判 */
    fun lies(raw: String, trusted: (Address) -> Boolean): Boolean {
        val address = parse(raw) ?: return false
        val mapped = if (address is Address.V6) mappedV4(address.bytes) else null
        return trusted(if (mapped != null) Address.V4(mapped) else address)
    }

    /**
     * 地址的规范写法，用来比较「是不是同一台设备」：
     * IPv4-mapped IPv6 还原成 IPv4，IPv6 用系统压缩小写形式，域名只做去空白转小写。
     * 双栈监听时回环来源会显示成 ::ffff:127.0.0.1，直接比字符串会和 127.0.0.1 对不上。
     */
    fun canonicalAddress(raw: String): String = when (val address = parse(raw)) {
        null -> raw.trim().lowercase()
        is Address.V4 -> dotted(address.bytes)
        is Address.V6 -> mappedV4(address.bytes)?.let(::dotted) ?: formatV6(address.bytes)
    }

    fun sameAddress(lhs: String, rhs: String): Boolean = canonicalAddress(lhs) == canonicalAddress(rhs)

    fun isIPAddress(raw: String): Boolean = parse(raw) != null

    /** 本机网卡地址里属于 Tailscale 网段的（回环不算），设置页用它提示用户该填什么 */
    fun isTailscaleAddress(host: String): Boolean = lies(host, ::isTailscale)

    /** IPv4 私网网段（含 IPv4-mapped 写法）。飞连分给设备的虚拟地址落在公司自己选的私网里，同一个局域网也是这些网段 */
    fun isPrivateIPv4(host: String): Boolean = lies(host, ::isPrivate)

    private fun dotted(bytes: ByteArray): String = bytes.joinToString(".") { (it.toInt() and 0xff).toString() }

    private fun parse(raw: String): Address? {
        var text = raw.trimSpaces()
        if (text.length >= 2 && text.startsWith("[") && text.endsWith("]")) {
            text = text.substring(1, text.length - 1)
        }
        val scope = text.indexOf('%')
        if (scope >= 0) text = text.substring(0, scope)
        return parseV4(text) ?: parseV6(text)
    }

    private fun parseV4(text: String): Address.V4? {
        val parts = text.split('.')
        if (parts.size != 4) return null
        val bytes = ByteArray(4)
        for ((index, part) in parts.withIndex()) {
            if (part.isEmpty() || part.any { it !in '0'..'9' }) return null
            var value = 0
            for (ch in part) {
                value = value * 10 + (ch - '0')
                if (value > 255) return null
            }
            bytes[index] = value.toByte()
        }
        return Address.V4(bytes)
    }

    private fun parseV6(text: String): Address.V6? {
        if (!text.contains(':')) return null
        var head = text
        var embedded: ByteArray? = null
        val lastColon = text.lastIndexOf(':')
        val lastPart = text.substring(lastColon + 1)
        if (lastPart.contains('.')) {
            embedded = (parseV4(lastPart) ?: return null).bytes
            head = text.substring(0, lastColon + 1)
        }

        val gap = head.indexOf("::")
        if (gap != head.lastIndexOf("::")) return null
        var leadingText = head
        var trailingText = ""
        if (gap >= 0) {
            leadingText = head.substring(0, gap)
            trailingText = head.substring(gap + 2)
        }
        // 内嵌的 IPv4 占两组，它前面的冒号只是分隔符。没有 :: 时这个冒号留在前一段的末尾，也要去掉
        if (embedded != null) {
            if (leadingText.endsWith(':')) leadingText = leadingText.dropLast(1)
            if (trailingText.endsWith(':')) trailingText = trailingText.dropLast(1)
        }

        val leading = hexGroups(leadingText) ?: return null
        val trailing = hexGroups(trailingText) ?: return null
        val groupCount = leading.size + trailing.size + if (embedded != null) 2 else 0
        if (if (gap >= 0) groupCount > 7 else groupCount != 8) return null

        val bytes = ByteArray(16)
        leading.forEachIndexed { index, value -> putGroup(bytes, index, value) }
        val trailingStart = 8 - trailing.size - if (embedded != null) 2 else 0
        trailing.forEachIndexed { index, value -> putGroup(bytes, trailingStart + index, value) }
        embedded?.let { System.arraycopy(it, 0, bytes, 12, 4) }
        return Address.V6(bytes)
    }

    private fun hexGroups(text: String): IntArray? {
        if (text.isEmpty()) return IntArray(0)
        val parts = text.split(':')
        val values = IntArray(parts.size)
        for ((index, part) in parts.withIndex()) {
            if (part.isEmpty() || part.length > 4) return null
            var value = 0
            for (ch in part) {
                val digit = when (ch) {
                    in '0'..'9' -> ch - '0'
                    in 'a'..'f' -> ch - 'a' + 10
                    in 'A'..'F' -> ch - 'A' + 10
                    else -> return null
                }
                value = value * 16 + digit
            }
            values[index] = value
        }
        return values
    }

    private fun putGroup(bytes: ByteArray, group: Int, value: Int) {
        bytes[group * 2] = (value shr 8).toByte()
        bytes[group * 2 + 1] = value.toByte()
    }

    /** 与 inet_ntop 一致：最长的零段（至少两组，并列取第一段）写成 `::`，其余十六进制小写、不补零 */
    private fun formatV6(bytes: ByteArray): String {
        val groups = IntArray(8) { index ->
            ((bytes[index * 2].toInt() and 0xff) shl 8) or (bytes[index * 2 + 1].toInt() and 0xff)
        }
        var runStart = -1
        var runLength = 0
        var index = 0
        while (index < 8) {
            if (groups[index] != 0) {
                index++
                continue
            }
            var end = index
            while (end < 8 && groups[end] == 0) end++
            if (end - index > runLength) {
                runStart = index
                runLength = end - index
            }
            index = end
        }
        // 没有连续两组以上的零就不压缩
        if (runLength < 2) return groups.joinToString(":") { it.toString(16) }
        // inet_ntop 对 ::a.b.c.d 这一段按点分输出。::ffff:a.b.c.d 是 IPv4 映射地址，到不了这里
        if (runStart == 0 && runLength == 6) {
            return "::" + dotted(bytes.copyOfRange(12, 16))
        }
        val head = groups.take(runStart).joinToString(":") { it.toString(16) }
        val tail = groups.drop(runStart + runLength).joinToString(":") { it.toString(16) }
        return "$head::$tail"
    }

    /** Foundation 的 whitespaces 只有空格、制表符和 Zs，不含换行 */
    private fun String.trimSpaces(): String = trim {
        it == '\t' || it == ' ' || Character.getType(it) == Character.SPACE_SEPARATOR.toInt()
    }

    private fun mappedV4(v6: ByteArray): ByteArray? {
        if (v6[10] != 0xff.toByte() || v6[11] != 0xff.toByte()) return null
        for (index in 0..9) {
            if (v6[index] != 0.toByte()) return null
        }
        return v6.copyOfRange(12, 16)
    }

    private fun isLoopbackV4(v4: ByteArray): Boolean = v4[0] == 127.toByte()

    private fun isLoopbackV6(v6: ByteArray): Boolean = v6[15] == 1.toByte() && (0..14).all { v6[it] == 0.toByte() }

    /** 100.64.0.0/10 */
    fun isTailscaleV4(v4: ByteArray): Boolean = v4[0] == 100.toByte() && (v4[1].toInt() and 0xff) in 64..127

    /** 10.0.0.0/8、172.16.0.0/12、192.168.0.0/16 */
    fun isPrivateV4(v4: ByteArray): Boolean {
        val first = v4[0].toInt() and 0xff
        val second = v4[1].toInt() and 0xff
        return first == 10 || (first == 172 && second in 16..31) || (first == 192 && second == 168)
    }

    /** Tailscale 的网段：100.64.0.0/10 和 fd7a:115c:a1e0::/48 */
    fun isTailscale(address: Address): Boolean = when (address) {
        is Address.V4 -> isTailscaleV4(address.bytes)
        is Address.V6 -> isTailscaleV6(address.bytes)
    }

    /** 私网 IPv4 的网段。纯 IPv6 不是私网，飞连只分 IPv4 地址 */
    fun isPrivate(address: Address): Boolean = address is Address.V4 && isPrivateV4(address.bytes)

    /** fd7a:115c:a1e0::/48 */
    fun isTailscaleV6(v6: ByteArray): Boolean =
        v6[0] == 0xfd.toByte() && v6[1] == 0x7a.toByte() && v6[2] == 0x11.toByte() &&
            v6[3] == 0x5c.toByte() && v6[4] == 0xa1.toByte() && v6[5] == 0xe0.toByte()
}
