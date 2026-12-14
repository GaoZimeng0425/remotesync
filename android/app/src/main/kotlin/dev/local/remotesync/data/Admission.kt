package dev.local.remotesync.data

/** 谁能连进来（SPEC §3.1）。接收端在请求头阶段问它，换了连接方式立刻按新的判 */
interface Admission {
    fun admits(address: String): Boolean

    /** 不放行时回给对方的 403 */
    val rejection: ProtocolError
}

/** Tailscale 网络：放行 `100.64.0.0/10` 和 `fd7a:115c:a1e0::/48` */
object TailscaleNetwork : Admission {
    override fun admits(address: String): Boolean = NetPolicy.isAllowed(address, ::trusts)

    override val rejection = ProtocolError.ForbiddenNetwork("只接受来自 Tailscale 网络的连接")

    /** 在不在 Tailscale 网段里，回环不算 */
    fun contains(raw: String): Boolean = NetPolicy.lies(raw, ::trusts)

    private fun trusts(address: NetPolicy.Address): Boolean = when (address) {
        is NetPolicy.Address.V4 -> NetPolicy.isTailscaleV4(address.bytes)
        is NetPolicy.Address.V6 -> NetPolicy.isTailscaleV6(address.bytes)
    }
}

/** 飞连网络：放行 IPv4 私网。飞连分给设备的地址取在公司自己选的私网网段里（SPEC §3.1） */
object FeilianNetwork : Admission {
    override fun admits(address: String): Boolean = NetPolicy.isAllowed(address, ::trusts)

    override val rejection = ProtocolError.ForbiddenNetwork("只接受来自飞连或局域网的连接")

    fun contains(raw: String): Boolean = NetPolicy.lies(raw, ::trusts)

    /** 纯 IPv6 不是私网，飞连只分 IPv4 地址 */
    private fun trusts(address: NetPolicy.Address): Boolean =
        address is NetPolicy.Address.V4 && NetPolicy.isPrivateV4(address.bytes)
}

/** 这种连接方式下的网。加一种网只要加一个实现 Admission 的类型，在这里登记 */
val ConnectionMode.network: Admission
    get() = when (this) {
        ConnectionMode.Tailscale -> TailscaleNetwork
        ConnectionMode.Feilian -> FeilianNetwork
    }
