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

/** 两种链路各自的边界（SPEC §3.6、§5.1）。和 Mac 的 NetworkLinkTests 是同一组用例 */
class NetworkLinkTest {
    /** 本机既在 Tailscale 网段里，也有可用于飞连的地址：隧道上一个，局域网上一个 */
    private val connected = LinkAddresses(
        tunnelPrivate = "192.168.58.207", lanPrivate = "192.168.58.204", hasPrivate = true, tailscale = listOf("100.64.1.8", "fd7a:115c:a1e0::1"),
    )

    @Test
    fun `每种网在中文句子里的叫法`() {
        assertEquals(" Tailscale ", TailscaleLink { connected }.inlineName)
        assertEquals("飞连", FeilianLink { connected }.inlineName)
    }

    @Test
    fun `连接方式挑出自己的链路`() {
        assertTrue(ConnectionMode.Tailscale.link { disconnectedLinks } is TailscaleLink)
        assertTrue(ConnectionMode.Feilian.link { disconnectedLinks } is FeilianLink)
    }

    /** 一张能对外报的地址都没有，就是本机没连上这种网 */
    @Test
    fun `连没连上看有没有能对外报的地址`() {
        assertEquals("这台设备没有连上 Tailscale。请先打开 Tailscale 再重试", ConnectionMode.Tailscale.link { disconnectedLinks }.trouble())
        assertNull(ConnectionMode.Tailscale.link { connected }.trouble())
        assertEquals("这台设备没有连上飞连。请先连上飞连再重试", ConnectionMode.Feilian.link { disconnectedLinks }.trouble())
        assertNull(ConnectionMode.Feilian.link { connected }.trouble())
    }

    /** Tailscale 报网段里的地址；飞连先隧道后局域网，只报一个 */
    @Test
    fun `本机地址跟网走`() {
        assertEquals(listOf("100.64.1.8", "fd7a:115c:a1e0::1"), ConnectionMode.Tailscale.link { connected }.ownAddresses)
        assertEquals(listOf("192.168.58.207"), ConnectionMode.Feilian.link { connected }.ownAddresses)
        assertTrue(ConnectionMode.Feilian.link { disconnectedLinks }.ownAddresses.isEmpty())
    }

    @Test
    fun `设置页和添加页的提示跟网走`() {
        val tailscale = ConnectionMode.Tailscale.link { disconnectedLinks }
        assertEquals("没有找到 Tailscale 地址。请先打开 Tailscale，连上以后回到这里。", tailscale.noAddressHint)
        assertEquals("填对方 RemoteSync 设置里显示的「本机地址」，可以是 MagicDNS 名或 Tailscale IP。", tailscale.manualAddressHint)
        val feilian = ConnectionMode.Feilian.link { disconnectedLinks }
        assertEquals("没有找到可用于飞连的地址。请先连上飞连，或者连上一个局域网。", feilian.noAddressHint)
        assertEquals("填对方 RemoteSync 设置里显示的「本机地址」，是对方在飞连里的地址。", feilian.manualAddressHint)
    }
}
