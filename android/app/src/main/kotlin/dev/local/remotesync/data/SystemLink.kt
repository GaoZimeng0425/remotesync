package dev.local.remotesync.data

import android.content.Context
import android.net.ConnectivityManager
import dev.local.remotelink.host.SystemInterfaces

/**
 * 真读系统网卡的链路。默认网卡问 ConnectivityManager（要 ACCESS_NETWORK_STATE）：界面在主线程上读，
 * 包里缺省的办法要开套接字，不适合放在主线程上
 */
fun systemLink(context: Context): NetworkLink = NetworkLink { SystemInterfaces { defaultInterface(context) }.read() }

private fun defaultInterface(context: Context): String? = runCatching {
    context.getSystemService(ConnectivityManager::class.java)?.let { manager ->
        manager.activeNetwork?.let { network -> manager.getLinkProperties(network)?.interfaceName }
    }
}.getOrNull()
