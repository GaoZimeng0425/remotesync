package dev.local.remotesync

import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.FeilianLink
import dev.local.remotesync.data.LinkAddresses
import dev.local.remotesync.data.TailscaleLink
import dev.local.remotesync.data.link
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 两种链路各自的边界（SPEC §5.1）。和 Mac 的 NetworkLinkTests 是同一组用例 */
class NetworkLinkTest {
    /** 本机一张私网地址都没有，也不在 Tailscale 网段里 */
    private val nothing = LinkAddresses(tunnelPrivate = null, lanPrivate = null, hasPrivate = false, tailscale = emptyList())
    /** 在 Tailscale 网段里，也有私网地址 */
    private val connected = LinkAddresses(tunnelPrivate = null, lanPrivate = "192.168.58.204", hasPrivate = true, tailscale = listOf("100.64.1.8"))

    @Test
    fun `每种网在中文句子里的叫法`() {
        assertEquals(" Tailscale ", TailscaleLink { true }.inlineName)
        assertEquals("飞连", FeilianLink { true }.inlineName)
    }

    @Test
    fun `连接方式挑出自己的链路`() {
        assertTrue(ConnectionMode.Tailscale.link { nothing } is TailscaleLink)
        assertTrue(ConnectionMode.Feilian.link { nothing } is FeilianLink)
    }

    @Test
    fun `Tailscale 的链路看本机有没有 Tailscale 网段的地址`() {
        // 没看就不下结论
        assertNull(TailscaleLink { null }.trouble())
        assertEquals(
            "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试",
            ConnectionMode.Tailscale.link { nothing }.trouble(),
        )
        assertNull(ConnectionMode.Tailscale.link { connected }.trouble())
    }

    @Test
    fun `飞连的链路看本机有没有私网地址`() {
        assertEquals(
            "这台设备没有连上飞连。请先连上飞连再重试",
            ConnectionMode.Feilian.link { nothing }.trouble(),
        )
        assertNull(ConnectionMode.Feilian.link { connected }.trouble())
    }
}
