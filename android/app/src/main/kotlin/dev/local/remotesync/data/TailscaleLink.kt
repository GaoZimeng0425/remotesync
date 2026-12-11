package dev.local.remotesync.data

import java.net.NetworkInterface

/** 这台设备连没连着 Tailscale。Android 上读不到 `tailscale status`，只能看本机网卡上有没有 Tailscale 网段的地址 */
object TailscaleLink {
    /** 本机在 Tailscale 网络里的地址。没连上时是空的 */
    fun addresses(): List<String> = runCatching {
        NetworkInterface.getNetworkInterfaces()?.asSequence().orEmpty()
            .flatMap { it.inetAddresses.toList().asSequence() }
            .mapNotNull { it.hostAddress }
            .filter(NetPolicy::isTailscaleAddress)
            .toList()
    }.getOrDefault(emptyList())
}
