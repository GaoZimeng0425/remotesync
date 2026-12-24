package dev.local.remotesync.data

import android.content.Context
import android.net.ConnectivityManager
import dev.local.remotelink.core.LocalAreaNetwork
import dev.local.remotelink.core.LocalInterfaces
import dev.local.remotelink.core.PrivateTunnelNetwork
import dev.local.remotelink.core.Subnet
import dev.local.remotelink.core.covers
import dev.local.remotelink.host.SystemInterfaces

/** 本机在各连接方式下的地址（SPEC §3.1、§3.6）。Android 读不到 tailscale status，只能看网卡 */
data class LinkAddresses(
    /** 飞连方式下对外报的地址：先隧道后局域网，都没有是 null，也就是没连上（SPEC §3.6、§5.1） */
    val advertised: String?,
    /** Tailscale 网段的地址，任何网卡上的都算 */
    val tailscale: List<String>,
) {
    companion object {
        fun of(interfaces: LocalInterfaces): LinkAddresses = LinkAddresses(
            advertised = (PrivateTunnelNetwork.addressOn(interfaces) ?: LocalAreaNetwork.addressOn(interfaces))?.toString(),
            tailscale = interfaces.entries.map { it.address }.filter(Subnet.tailscale::covers).map { it.toString() },
        )

        /**
         * 读系统网卡。默认网卡问 ConnectivityManager（要 ACCESS_NETWORK_STATE）：界面在主线程上读，
         * 包里缺省的办法要开套接字，不适合放在主线程上
         */
        fun read(context: Context?): LinkAddresses = of(SystemInterfaces { defaultInterface(context) }.read())

        private fun defaultInterface(context: Context?): String? = runCatching {
            context?.getSystemService(ConnectivityManager::class.java)?.let { manager ->
                manager.activeNetwork?.let { network -> manager.getLinkProperties(network)?.interfaceName }
            }
        }.getOrNull()
    }
}
