package dev.local.remotesync.data

import android.content.Context
import android.net.ConnectivityManager
import java.net.NetworkInterface

/** 一张网卡上的一个地址。名字用来分隧道网卡和普通网卡 */
data class InterfaceAddress(val name: String, val address: String)

/** 本机在各连接方式下的地址（SPEC §3.1、§3.6）。Android 读不到 tailscale status，只能看网卡 */
data class LinkAddresses(
    /** 隧道网卡上第一个私网 IPv4：飞连分给这台设备的地址 */
    val tunnelPrivate: String?,
    /** 局域网一档用的私网 IPv4：先默认网络那张网卡，读不到再按传入顺序取第一个 */
    val lanPrivate: String?,
    /** 任何非回环网卡上有没有私网 IPv4：飞连方式下「连没连上」看它（SPEC §5.1） */
    val hasPrivate: Boolean,
    /** Tailscale 网段的地址，任何网卡上的都算 */
    val tailscale: List<String>,
) {
    /** 对外报的地址：先隧道后局域网，都没有是 null（SPEC §3.6） */
    val advertised: String?
        get() = tunnelPrivate ?: lanPrivate

    companion object {
        /**
         * 纯函数，顺序就是传入的顺序，第一个符合的入选。生产里先走 [read]，测试里注入列表。
         * [defaultInterface] 是当前默认网络那张网卡的名字：手机上蜂窝的地址也是私网地址，
         * 不能让它排在 Wi-Fi 前面（SPEC §3.6）
         */
        fun of(interfaces: List<InterfaceAddress>, defaultInterface: String? = null): LinkAddresses {
            val tunnel = interfaces.firstOrNull { isTunnel(it.name) && NetPolicy.isPrivateIPv4(it.address) }
            val lan = interfaces.firstOrNull { it.name == defaultInterface && NetPolicy.isPrivateIPv4(it.address) }
                ?: interfaces.firstOrNull { !isTunnel(it.name) && NetPolicy.isPrivateIPv4(it.address) }
            return LinkAddresses(
                tunnelPrivate = tunnel?.address,
                lanPrivate = lan?.address,
                hasPrivate = tunnel != null || lan != null,
                tailscale = interfaces.map(InterfaceAddress::address).filter(NetPolicy::isTailscaleAddress),
            )
        }

        /**
         * 读系统网卡。读不了当没有。默认网卡用 ConnectivityManager 拿（要 ACCESS_NETWORK_STATE），
         * 读不到传 null，[of] 就退回按传入顺序取第一个
         */
        fun read(context: Context?): LinkAddresses {
            val defaultInterface = runCatching {
                context?.getSystemService(ConnectivityManager::class.java)?.let { manager ->
                    manager.activeNetwork?.let { network -> manager.getLinkProperties(network)?.interfaceName }
                }
            }.getOrNull()
            return runCatching {
                NetworkInterface.getNetworkInterfaces()?.asSequence().orEmpty()
                    .flatMap { nic ->
                        nic.inetAddresses.toList().asSequence().mapNotNull { address ->
                            address.hostAddress?.let { InterfaceAddress(nic.name, it) }
                        }
                    }
                    .toList()
            }.getOrElse { emptyList() }.let { interfaces -> of(interfaces, defaultInterface) }
        }

        /** Android 上隧道网卡的名字是 tun0 这类，有的 VPN 用 ppp */
        private fun isTunnel(name: String): Boolean {
            val lower = name.lowercase()
            return lower.startsWith("tun") || lower.startsWith("ppp")
        }
    }
}
