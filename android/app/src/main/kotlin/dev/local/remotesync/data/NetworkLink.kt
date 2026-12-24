package dev.local.remotesync.data

import dev.local.remotelink.core.LinkNetwork
import dev.local.remotelink.core.LocalAreaNetwork
import dev.local.remotelink.core.LocalInterfaces
import dev.local.remotelink.core.PrivateTunnelNetwork
import dev.local.remotelink.core.TailscaleNetwork

/** 让两台设备互通的三种网（SPEC §2）。网段和本机地址怎么认在 remote-link 里，加一种网在这里加一项 */
enum class LinkKind(val title: String, internal val network: LinkNetwork) {
    TAILSCALE("Tailscale", TailscaleNetwork),
    FEILIAN("飞连", PrivateTunnelNetwork),
    LAN("局域网", LocalAreaNetwork),
}

/** 这台设备在一种网上的地址 */
data class OwnAddress(val kind: LinkKind, val address: String)

/** 一种网一个，只列此刻连着的，Tailscale 在前（SPEC §3.6） */
val LocalInterfaces.ownAddresses: List<OwnAddress>
    get() = LinkKind.entries.mapNotNull { kind -> kind.network.addressOn(this)?.let { OwnAddress(kind, it.toString()) } }

/** RemoteSync 的准入（SPEC §3.1）：三种网都放行 */
val anyLink: Admission = NetworkAdmission(
    LinkKind.entries.map { it.network },
    ProtocolError.ForbiddenNetwork("只接受来自 Tailscale、飞连或局域网的连接"),
)

/**
 * 这台设备此刻连着哪些网，和由此能确切知道的事（SPEC §4「链路」）。和 Mac 的 NetworkLink.swift 同名同义；
 * Android 读不到 tailscale status，只看网卡，没有诊断的那两步和在线状态
 */
class NetworkLink(private val interfaces: () -> LocalInterfaces) {
    val ownAddresses: List<OwnAddress> get() = interfaces().ownAddresses

    /** 连不上 [hosts] 时能确切知道的原因（SPEC §5.1）。分不清是 null，调用方照旧说连不上和超时，不猜 */
    fun trouble(hosts: List<String>): String? {
        val own = ownAddresses.map { it.kind }.toSet()
        if (own.isEmpty()) return "这台设备没有连上网络。请先打开 Tailscale、飞连，或者连上一个局域网再重试"
        return when (hosts.map(PeerChannel::of).distinct().singleOrNull()) {
            PeerChannel.TAILSCALE ->
                "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试".takeIf { LinkKind.TAILSCALE !in own }
            PeerChannel.PRIVATE_NETWORK ->
                "这台设备没有连上飞连或局域网。请先连上再重试".takeIf { own == setOf(LinkKind.TAILSCALE) }
            null -> null
        }
    }
}
