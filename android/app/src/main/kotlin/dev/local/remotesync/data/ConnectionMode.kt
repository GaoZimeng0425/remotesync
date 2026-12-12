package dev.local.remotesync.data

/** 连接方式（SPEC §2、§3.1）：这台设备放行哪些来源，每台各选各的，不上线 */
enum class ConnectionMode(val title: String) {
    Tailscale("Tailscale"),
    Feilian("飞连");

    companion object {
        /** 存储里的原始值（SPEC §2 的小写 tailscale、feilian）还原，只认这两个小写串。null 或者不认识都是缺省的 Tailscale */
        fun fromStored(raw: String?): ConnectionMode =
            entries.firstOrNull { it.storedValue == raw } ?: Tailscale
    }

    /** 存进 SharedPreferences 的原始值 */
    val storedValue: String
        get() = name.lowercase()
}
