package dev.local.remotesync.data

/** 本机给设备起的别名（SPEC §4.1、§5.5「设备改名」）。去掉首尾空白（`trim()`）；空的或者只有空白就是没有别名 */
object PeerAlias {
    fun normalize(input: String?): String? = input?.trim()?.ifEmpty { null }
}

/** 显示用的名字：有别名用它，没有用对方报的 */
val Peer.displayName: String get() = PeerAlias.normalize(alias) ?: name
