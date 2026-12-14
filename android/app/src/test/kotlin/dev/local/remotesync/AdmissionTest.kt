package dev.local.remotesync

import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.network
import org.junit.Assert.assertEquals
import org.junit.Test

/** 准入按「网」问，不按连接方式问（SPEC §3.1、§4）。和 Mac 的 AdmissionTests 是同一组用例 */
class AdmissionTest {
    @Test
    fun eachNetworkRejectsInItsOwnWords() {
        val words = mapOf(
            ConnectionMode.Tailscale to "只接受来自 Tailscale 网络的连接",
            ConnectionMode.Feilian to "只接受来自飞连或局域网的连接",
        )
        for ((mode, sentence) in words) {
            val rejection = mode.network.rejection
            assertEquals(sentence, rejection.message)
            assertEquals(403, rejection.status)
            assertEquals("forbidden_network", rejection.code)
        }
    }

    /** 两档互斥：同一张地址最多只有一种网放行。回环两种都放行，不在这张表里 */
    @Test
    fun theTwoNetworksNeverAdmitTheSameAddress() {
        val hosts = listOf(
            "100.64.0.1", "100.127.255.255", "fd7a:115c:a1e0::1", "::ffff:100.64.0.1",
            "10.0.0.1", "172.16.0.1", "192.168.1.5", "::ffff:192.168.1.5",
        )
        for (host in hosts) assertEquals(host, 1, ConnectionMode.entries.count { it.network.admits(host) })
    }
}
