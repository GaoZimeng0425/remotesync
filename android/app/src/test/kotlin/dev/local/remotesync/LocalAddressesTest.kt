package dev.local.remotesync

import dev.local.remotelink.core.LocalInterface
import dev.local.remotelink.core.LocalInterfaces
import dev.local.remotelink.core.NetAddress
import dev.local.remotesync.data.LinkKind
import dev.local.remotesync.data.OwnAddress
import dev.local.remotesync.data.ownAddresses
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 这台设备对外报哪些地址（SPEC §3.6）。网卡怎么归类在 remote-link 里，这里守先后次序，和 Mac 端 LocalAddressesTests 是同一组用例 */
class LocalAddressesTest {
    private fun own(vararg pairs: Pair<String, String>, defaultName: String? = null): List<OwnAddress> =
        LocalInterfaces(pairs.map { (name, address) -> LocalInterface(name, checkNotNull(NetAddress.parse(address))) }, defaultName).ownAddresses

    /** Android 同一时刻只开得了一个 VPN，这里照 Mac 的形状排，守的是先后 */
    @Test
    fun everyConnectedNetworkIsReportedTailscaleFirst() {
        val expected = listOf(
            OwnAddress(LinkKind.TAILSCALE, "100.100.1.1"),
            OwnAddress(LinkKind.FEILIAN, "192.168.58.151"),
            OwnAddress(LinkKind.LAN, "172.28.96.60"),
        )
        assertEquals(expected, own("wlan0" to "172.28.96.60", "tun1" to "192.168.58.151", "tun0" to "100.100.1.1", defaultName = "wlan0"))
    }

    /** 手机的蜂窝地址也是私网地址，排在 Wi-Fi 前面：默认网络是 Wi-Fi 时要取 Wi-Fi 的 */
    @Test
    fun theDefaultInterfaceIsTheLan() {
        val pairs = arrayOf("rmnet_data3" to "10.63.199.49", "wlan0" to "172.28.96.60")
        assertEquals(listOf(OwnAddress(LinkKind.LAN, "172.28.96.60")), own(*pairs, defaultName = "wlan0"))
        assertEquals(listOf(OwnAddress(LinkKind.LAN, "10.63.199.49")), own(*pairs))
    }

    @Test
    fun withNothingConnectedThereIsNothingToReport() {
        assertTrue(own("lo" to "127.0.0.1").isEmpty())
    }
}
