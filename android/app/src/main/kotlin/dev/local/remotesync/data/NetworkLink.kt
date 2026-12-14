package dev.local.remotesync.data

/**
 * 这台设备在当前这种网上的情况。两种网各管各的，调用方只问它，不按连接方式分叉（SPEC §5.1）。
 * 和 Mac 的 NetworkLink.swift 同名同义，Mac 那边多一个诊断用的 localSteps
 */
interface NetworkLink {
    /** 网络名夹在中文句子里的写法：Tailscale 前后带空格，飞连不带 */
    val inlineName: String

    /** 本机在这种网络上没连上时该说的那句 */
    val notConnected: String

    /** 连不上时能确切知道的原因：本机这种网没连上。连着、没看是 null，调用方照旧说连不上和超时，不猜 */
    fun trouble(): String? = notConnected.takeIf { connected() == false }

    /** 这台设备在这种网络上连没连上。没看是 null */
    fun connected(): Boolean?
}

/** Tailscale 的链路。Android 读不到 tailscale status，只知道本机有没有 Tailscale 网段的地址 */
class TailscaleLink(private val read: () -> Boolean?) : NetworkLink {
    override val inlineName = " Tailscale "
    override val notConnected = "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试"
    override fun connected(): Boolean? = read()
}

/** 飞连的链路。只知道本机网卡上有没有私网地址 */
class FeilianLink(private val read: () -> Boolean?) : NetworkLink {
    override val inlineName = "飞连"
    override val notConnected = "这台设备没有连上飞连。请先连上飞连再重试"
    override fun connected(): Boolean? = read()
}

/** 这种连接方式下的链路。[read] 读本机的网卡 */
fun ConnectionMode.link(read: () -> LinkAddresses): NetworkLink = when (this) {
    ConnectionMode.Tailscale -> TailscaleLink { read().tailscale.isNotEmpty() }
    ConnectionMode.Feilian -> FeilianLink { read().hasPrivate }
}
