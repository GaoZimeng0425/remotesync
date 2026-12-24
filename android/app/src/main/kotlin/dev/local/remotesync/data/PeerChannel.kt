package dev.local.remotesync.data

import dev.local.remotelink.core.NetAddress
import dev.local.remotelink.core.Subnet
import dev.local.remotelink.core.covers

/** 一个地址属于哪个渠道（SPEC §5.5「渠道图标」）。和 Mac 的 PeerChannel.swift 同名同义 */
enum class PeerChannel {
    TAILSCALE,

    /** 飞连和局域网的地址都是私网 IPv4，从地址上分不开 */
    PRIVATE_NETWORK;

    /** 能走就先走它：Tailscale 自己加密 */
    val isPreferred: Boolean get() = this == TAILSCALE

    /** 不同的局域网里会有同一个地址，不能只凭它认设备 */
    val isReused: Boolean get() = this == PRIVATE_NETWORK

    companion object {
        /** 名字以 `.ts.net` 结尾、或者在 Tailscale 网段里是 TAILSCALE，私网 IPv4 是 PRIVATE_NETWORK，都不是是 null */
        fun of(raw: String): PeerChannel? {
            val name = raw.trim().lowercase()
            if (name.endsWith(".ts.net") || name.endsWith(".ts.net.")) return TAILSCALE
            val address = NetAddress.parse(raw) ?: return null
            return when {
                Subnet.tailscale.covers(address) -> TAILSCALE
                Subnet.privateIPv4.covers(address) -> PRIVATE_NETWORK
                else -> null
            }
        }
    }
}
