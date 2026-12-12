package dev.local.remotesync

import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.InterfaceAddress
import dev.local.remotesync.data.LinkAddresses
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 本机地址按网卡归类（SPEC §3.1、§3.6），和 Mac 端 LinkAddressesTests 是同一组用例 */
class LinkAddressesTest {
    private fun interfaces(vararg pairs: Pair<String, String>): List<InterfaceAddress> =
        pairs.map { InterfaceAddress(it.first, it.second) }

    @Test
    fun `隧道的私网地址排在局域网前面`() {
        val links = LinkAddresses.of(interfaces("tun0" to "192.168.58.151", "wlan0" to "172.28.96.60"))
        assertEquals("192.168.58.151", links.advertised)
        assertEquals("192.168.58.151", links.tunnelPrivate)
        assertTrue(links.hasPrivate)
    }

    @Test
    fun `只有局域网的时候用局域网的`() {
        val links = LinkAddresses.of(interfaces("wlan0" to "172.28.96.60"))
        assertEquals("172.28.96.60", links.advertised)
        assertNull(links.tunnelPrivate)
        assertEquals("172.28.96.60", links.lanPrivate)
    }

    @Test
    fun `隧道上没有私网地址时退回局域网`() {
        val links = LinkAddresses.of(interfaces("tun0" to "100.100.1.1", "wlan0" to "192.168.1.2"))
        assertEquals("192.168.1.2", links.advertised)
        assertNull(links.tunnelPrivate)
        assertEquals("192.168.1.2", links.lanPrivate)
    }

    @Test
    fun `两张隧道网卡按传入的顺序取第一个`() {
        val links = LinkAddresses.of(interfaces("tun0" to "10.8.8.7", "tun1" to "192.168.1.9"))
        assertEquals("10.8.8.7", links.tunnelPrivate)
        assertEquals("10.8.8.7", links.advertised)
    }

    /** 手机的蜂窝地址也是私网地址，排在 Wi-Fi 前面：默认网络是 Wi-Fi 时要取 Wi-Fi 的（SPEC §3.6） */
    @Test
    fun `默认网卡上的私网地址排在传入顺序前面`() {
        val links = LinkAddresses.of(
            interfaces("rmnet_data3" to "10.63.199.49", "wlan0" to "172.28.96.60"),
            defaultInterface = "wlan0",
        )
        assertEquals("172.28.96.60", links.lanPrivate)
        assertEquals("172.28.96.60", links.advertised)
    }

    @Test
    fun `读不到默认网卡时按传入顺序取第一个`() {
        val links = LinkAddresses.of(
            interfaces("rmnet_data3" to "10.63.199.49", "wlan0" to "172.28.96.60"),
            defaultInterface = null,
        )
        assertEquals("10.63.199.49", links.lanPrivate)
        assertEquals("10.63.199.49", links.advertised)
    }

    @Test
    fun `默认网卡不在列表里的时候按传入顺序取第一个`() {
        val links = LinkAddresses.of(
            interfaces("rmnet_data3" to "10.63.199.49", "wlan0" to "172.28.96.60"),
            defaultInterface = "eth9",
        )
        assertEquals("10.63.199.49", links.lanPrivate)
        assertEquals("10.63.199.49", links.advertised)
    }

    @Test
    fun `只有回环时没有可报的地址`() {
        val links = LinkAddresses.of(interfaces("lo" to "127.0.0.1"))
        assertNull(links.advertised)
        assertNull(links.tunnelPrivate)
        assertNull(links.lanPrivate)
        assertFalse(links.hasPrivate)
        assertTrue(links.tailscale.isEmpty())
    }

    @Test
    fun `隧道上有私网地址就算连上了飞连`() {
        val links = LinkAddresses.of(interfaces("tun0" to "192.168.58.151"))
        assertTrue(links.hasPrivate)
    }

    @Test
    fun `Tailscale 的地址任何网卡上的都算`() {
        val links = LinkAddresses.of(interfaces("tun0" to "100.101.102.103", "wlan0" to "192.168.1.2"))
        assertEquals(listOf("100.101.102.103"), links.tailscale)
    }

    @Test
    fun `没有私网地址的时候飞连算没连上`() {
        val links = LinkAddresses.of(interfaces("tun0" to "100.100.1.1", "lo" to "127.0.0.1"))
        assertFalse(links.hasPrivate)
    }
}

/** 存储原始值的还原（SPEC §2）：只认小写的 tailscale、feilian */
class ConnectionModeTest {
    @Test
    fun `缺省和不认识的原始值都是 Tailscale`() {
        assertEquals(ConnectionMode.Tailscale, ConnectionMode.fromStored(null))
        assertEquals(ConnectionMode.Tailscale, ConnectionMode.fromStored(""))
        assertEquals(ConnectionMode.Tailscale, ConnectionMode.fromStored("tailscale"))
        assertEquals(ConnectionMode.Tailscale, ConnectionMode.fromStored("weird-mode"))
    }

    @Test
    fun `不是小写的原始值一律按 Tailscale`() {
        assertEquals(ConnectionMode.Tailscale, ConnectionMode.fromStored("FEILIAN"))
        assertEquals(ConnectionMode.Tailscale, ConnectionMode.fromStored("Feilian"))
        assertEquals(ConnectionMode.Tailscale, ConnectionMode.fromStored("Tailscale"))
        assertEquals(ConnectionMode.Tailscale, ConnectionMode.fromStored(" feilian "))
    }

    @Test
    fun `飞连的原始值还原成 Feilian`() {
        assertEquals(ConnectionMode.Feilian, ConnectionMode.fromStored("feilian"))
    }

    @Test
    fun `存进去的原始值是小写的`() {
        assertEquals("tailscale", ConnectionMode.Tailscale.storedValue)
        assertEquals("feilian", ConnectionMode.Feilian.storedValue)
    }
}
