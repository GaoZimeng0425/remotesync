package dev.local.remotesync.data

import dev.local.remotesync.net.Rejection

/** 谁能连进来（SPEC §3.1）。接收端在请求头阶段问它，换了连接方式立刻按新的判 */
interface Admission {
    fun admits(address: String): Boolean

    /** 不放行时回给对方的 403，那句话是业务的，由给这种网的人定 */
    val rejection: Rejection
}

/** Tailscale 网络：放行 `100.64.0.0/10` 和 `fd7a:115c:a1e0::/48` */
class TailscaleNetwork(override val rejection: Rejection) : Admission {
    override fun admits(address: String): Boolean = NetPolicy.isAllowed(address, NetPolicy::isTailscale)
}

/** 飞连网络：放行 IPv4 私网。飞连分给设备的地址取在公司自己选的私网网段里（SPEC §3.1） */
class FeilianNetwork(override val rejection: Rejection) : Admission {
    override fun admits(address: String): Boolean = NetPolicy.isAllowed(address, NetPolicy::isPrivate)
}
