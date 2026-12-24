package dev.local.remotesync

import dev.local.remotesync.data.anyLink
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 三种网一直都放行，别的来源一律 403（SPEC §3.1）。网段的规则在 remote-link 里，这里守的是接对了网。和 Mac 的 AdmissionTests 是同一组用例 */
class AdmissionTest {
    @Test
    fun admitsTheThreeNetworksAndLoopback() {
        val allowed = listOf(
            "100.109.120.118", "100.64.0.1", "100.127.255.255", "fd7a:115c:a1e0::be2d:7877", "::ffff:100.109.120.118",
            "::ffff:646d:7876", "[fd7a:115c:a1e0::1]", "fd7a:115c:a1e0::1%en0", " 100.64.0.1 ", "0:0:0:0:0:ffff:100.109.120.118",
            "10.0.0.1", "10.255.255.254", "172.16.0.1", "172.31.255.255", "192.168.0.1", "192.168.255.255",
            "::ffff:192.168.1.5", "172.28.96.60", "192.168.58.204", "127.0.0.1", "::1",
        )
        for (host in allowed) assertTrue(host, anyLink.admits(host))
    }

    @Test
    fun rejectsEverythingElse() {
        val rejected = listOf(
            "", "8.8.8.8", "9.255.255.255", "11.0.0.0", "100.63.255.255", "100.128.0.1", "172.15.255.255", "172.32.0.0",
            "192.167.1.1", "192.169.1.1", "169.254.1.1", "0.0.0.0", "::ffff:8.8.8.8", "fd7a:115c:a1e1::1", "fd00::1", "fe80::1",
            "example.ts.net", "example.com", "localhost", "[fd7a:115c:a1e0::1]:57290", "100.64.0.1:57290",
        )
        for (host in rejected) assertFalse(host, anyLink.admits(host))
    }

    @Test
    fun rejectsInItsOwnWords() {
        assertEquals("只接受来自 Tailscale、飞连或局域网的连接", anyLink.rejection.message)
        assertEquals(403, anyLink.rejection.status)
        assertEquals("forbidden_network", anyLink.rejection.code)
    }
}
