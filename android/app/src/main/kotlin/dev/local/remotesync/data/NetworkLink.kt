package dev.local.remotesync.data

import dev.local.remotelink.core.PrivateTunnelNetwork
import dev.local.remotelink.core.TailscaleNetwork

/**
 * 这台设备在当前这种网上的情况：叫什么、连没连上、自己的地址、几句跟网走的提示。两种网各管各的，调用方只问它，
 * 不按连接方式分叉（SPEC §3.6、§5.1）。和 Mac 的 NetworkLink.swift 同名同义，Mac 那边多一个诊断用的 localSteps
 */
interface NetworkLink {
    /** 网络名夹在中文句子里的写法：Tailscale 前后带空格，飞连不带 */
    val inlineName: String

    /** 本机在这种网络上没连上时该说的那句 */
    val notConnected: String

    /** 这台设备在这种网络上可以对外报的地址，没有可用地址是空的（SPEC §3.6） */
    val ownAddresses: List<String>

    /** 设置页的「本机地址」一个都列不出来时说的话 */
    val noAddressHint: String

    /** 添加设备页「或手动输入」下面那句，告诉用户该填对方的什么地址 */
    val manualAddressHint: String

    /** 一张能对外报的地址都没有，就是本机没连上这种网 */
    fun connected(): Boolean = ownAddresses.isNotEmpty()

    /** 连不上时能确切知道的原因：本机这种网没连上。连着是 null，调用方照旧说连不上和超时，不猜 */
    fun trouble(): String? = notConnected.takeIf { !connected() }
}

/** Tailscale 的链路。Android 读不到 tailscale status，只看本机有没有 Tailscale 网段的地址 */
class TailscaleLink(private val read: () -> LinkAddresses) : NetworkLink {
    override val inlineName = " Tailscale "
    override val notConnected = "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试"
    override val ownAddresses: List<String> get() = read().tailscale
    override val noAddressHint = "没有找到 Tailscale 地址。请先打开 Tailscale，连上以后回到这里。"
    override val manualAddressHint = "填对方 RemoteSync 设置里显示的「本机地址」，可以是 MagicDNS 名或 Tailscale IP。"
}

/** 飞连的链路。只看本机网卡上有没有私网地址 */
class FeilianLink(private val read: () -> LinkAddresses) : NetworkLink {
    override val inlineName = "飞连"
    override val notConnected = "这台设备没有连上飞连。请先连上飞连再重试"
    override val ownAddresses: List<String> get() = listOfNotNull(read().advertised)
    override val noAddressHint = "没有找到可用于飞连的地址。请先连上飞连，或者连上一个局域网。"
    override val manualAddressHint = "填对方 RemoteSync 设置里显示的「本机地址」，是对方在飞连里的地址。"
}

/** 这种连接方式下的链路。[read] 读本机的网卡 */
fun ConnectionMode.link(read: () -> LinkAddresses): NetworkLink = when (this) {
    ConnectionMode.Tailscale -> TailscaleLink(read)
    ConnectionMode.Feilian -> FeilianLink(read)
}

/** 这种连接方式下的网。网段的规则在 remote-link 里，加一种网在这里登记一行；不放行时回的那句话也在这里给（SPEC §3.5） */
val ConnectionMode.network: Admission
    get() = when (this) {
        ConnectionMode.Tailscale -> NetworkAdmission(TailscaleNetwork, ProtocolError.ForbiddenNetwork("只接受来自 Tailscale 网络的连接"))
        ConnectionMode.Feilian -> NetworkAdmission(PrivateTunnelNetwork, ProtocolError.ForbiddenNetwork("只接受来自飞连或局域网的连接"))
    }
