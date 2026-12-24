package dev.local.remotesync

import dev.local.remotelink.core.LocalInterface
import dev.local.remotelink.core.LocalInterfaces
import dev.local.remotelink.core.NetAddress
import dev.local.remotesync.data.FeilianLink
import dev.local.remotesync.data.LinkAddresses
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

/** 飞连方式下对外报哪个地址（SPEC §3.6）。网卡怎么归类在 remote-link 里，这里守先后次序，和 Mac 端 LocalAddressesTests 是同一组用例 */
class LinkAddressesTest {
    private fun links(vararg pairs: Pair<String, String>, defaultName: String? = null): LinkAddresses =
        LinkAddresses.of(LocalInterfaces(pairs.map { (name, address) -> LocalInterface(name, checkNotNull(NetAddress.parse(address))) }, defaultName))

    @Test
    fun theTunnelAddressBeatsTheLanOne() {
        assertEquals("192.168.58.151", links("wlan0" to "172.28.96.60", "tun0" to "192.168.58.151", defaultName = "wlan0").advertised)
    }

    /** 手机的蜂窝地址也是私网地址，排在 Wi-Fi 前面：默认网络是 Wi-Fi 时要取 Wi-Fi 的（SPEC §3.6） */
    @Test
    fun withoutATunnelAddressTheDefaultInterfaceIsUsed() {
        val pairs = arrayOf("tun0" to "100.100.1.1", "rmnet_data3" to "10.63.199.49", "wlan0" to "172.28.96.60")
        assertEquals("172.28.96.60", links(*pairs, defaultName = "wlan0").advertised)
        assertEquals("10.63.199.49", links(*pairs).advertised)
    }

    @Test
    fun withoutAPrivateAddressItIsNotConnected() {
        val links = links("lo" to "127.0.0.1", "tun0" to "100.100.1.1", "tun0" to "fd7a:115c:a1e0::1")
        assertNull(links.advertised)
        assertFalse(FeilianLink { links }.connected())
        assertEquals(listOf("100.100.1.1", "fd7a:115c:a1e0::1"), links.tailscale)
    }
}
