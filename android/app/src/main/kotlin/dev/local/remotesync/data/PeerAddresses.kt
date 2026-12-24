package dev.local.remotesync.data

import dev.local.remotelink.core.HostName
import dev.local.remotelink.core.NetAddress

/** 两台设备互相报的地址怎么收、怎么排（SPEC §3.1、§4「挑地址」）。和 Mac 的 PeerAddresses.swift 同名同义 */
object PeerAddresses {
    private const val LIMIT = 8

    /** 对端报来的只收三种网里的 IP，回环和公网的丢掉，规范形式去重 */
    fun accepted(raw: List<String>): List<String> =
        raw.mapNotNull { NetAddress.parse(it)?.toString() }.filter { PeerChannel.of(it) != null }.distinct().take(LIMIT)

    /** 报来的加上实际打通的那个：来源不在它报的里面时补在最后 */
    fun accepted(raw: List<String>, seenAt: String): List<String> {
        val reported = accepted(raw)
        return accepted(reported.take(LIMIT - 1) + seenAt + reported.drop(LIMIT - 1))
    }

    /** 发送时的候选。Tailscale 的排前面并且只留第一个，同一条隧道问一遍就够；其余的保持原来的先后 */
    fun candidates(host: String, addresses: List<String>): List<String> {
        val (preferred, others) = (listOf(HostName.canonical(host)) + accepted(addresses)).distinct()
            .partition { PeerChannel.of(it)?.isPreferred == true }
        return preferred.take(1) + others
    }
}

/** 发给它时可以走的地址，按先后排好 */
val Peer.candidates: List<String> get() = PeerAddresses.candidates(host, addresses)
