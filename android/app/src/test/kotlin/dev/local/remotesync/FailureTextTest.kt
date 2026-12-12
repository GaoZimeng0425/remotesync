package dev.local.remotesync

import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.FailureText
import dev.local.remotesync.data.SendFailure
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.UnknownHostException

/** 连接没走通时说什么。能确切分清的才说，分不清的不猜 */
class FailureTextTest {
    private val refused = SendFailure.Unreachable(ConnectException("Connection refused"))
    private val lostName = SendFailure.Unreachable(IOException("请求没发出去", UnknownHostException("pad.tail31b91.ts.net")))

    @Test
    fun `本机没连上 Tailscale 时先说本机，免得人跑去折腾对方`() {
        assertEquals(
            "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试",
            FailureText.describe(lostName, host = "pad.tail31b91.ts.net", connected = false),
        )
    }

    @Test
    fun `对方的名字解析不了时把名字说出来`() {
        assertEquals(
            "解析不了对方的名字「pad.tail31b91.ts.net」。请确认这台设备的 Tailscale 已连接，再检查地址有没有填对",
            FailureText.describe(lostName, host = "pad.tail31b91.ts.net", connected = true),
        )
        assertEquals(
            "解析不了对方的名字。请确认这台设备的 Tailscale 已连接，再检查地址有没有填对",
            FailureText.describe(lostName, connected = true),
        )
    }

    @Test
    fun `对方不在线还是没开应用分不清，照旧只说连不上和超时`() {
        assertEquals(
            "无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线",
            FailureText.describe(refused, host = "100.64.23.11", connected = true),
        )
        assertEquals(
            "等待对方设备响应超时，请确认对方已打开 RemoteSync 且 Tailscale 在线",
            FailureText.describe(SendFailure.Unreachable(SocketTimeoutException("Read timed out")), host = "100.64.23.11", connected = true),
        )
    }

    @Test
    fun `没看本机连没连 Tailscale 时不说本机的事`() {
        assertEquals(
            "无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线",
            FailureText.describe(refused, host = "100.64.23.11"),
        )
    }

    @Test
    fun `原因已经说清楚了的连接失败原样说`() {
        assertEquals("找不到要发送的文件，它可能已被移走或删除", FailureText.describe(SendFailure.Transport("找不到要发送的文件，它可能已被移走或删除")))
        assertEquals("对方返回的配对信息不完整", FailureText.describe(SendFailure.IncompleteReply()))
    }

    @Test
    fun `不是连接问题的失败带上原因`() {
        assertEquals("发送失败：boom", FailureText.describe(IllegalStateException("boom"), host = "100.64.23.11", connected = true))
        assertEquals("发送失败：IllegalStateException", FailureText.describe(IllegalStateException(), connected = true))
    }

    @Test
    fun `底层异常包了几层也认得出`() {
        val wrapped = IOException("外层", IOException("中层", ConnectException("Connection refused")))
        assertEquals(
            "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试",
            FailureText.describe(wrapped, connected = false),
        )
    }

    /** 飞连方式下的口径（SPEC §5.1）：分得清的还是那两件，分不清的照旧说连不上 */
    @Test
    fun `飞连方式下没有私网地址就说没连上飞连`() {
        assertEquals(
            "这台设备没有连上飞连。请先连上飞连再重试",
            FailureText.describe(refused, host = "192.168.58.204", connected = false, mode = ConnectionMode.Feilian),
        )
        assertEquals(
            "这台设备没有连上飞连。请先连上飞连再重试",
            FailureText.describe(lostName, host = "192.168.58.204", connected = false, mode = ConnectionMode.Feilian),
        )
    }

    @Test
    fun `飞连方式下名字解析不了和连不上的说法跟着换`() {
        assertEquals(
            "解析不了对方的名字「192.168.58.204」。请确认这台设备的飞连已连接，再检查地址有没有填对",
            FailureText.describe(lostName, host = "192.168.58.204", connected = true, mode = ConnectionMode.Feilian),
        )
        assertEquals(
            "等待对方设备响应超时，请确认对方已打开 RemoteSync 且飞连在线",
            FailureText.describe(
                SendFailure.Unreachable(SocketTimeoutException("Read timed out")),
                host = "192.168.58.204", connected = true, mode = ConnectionMode.Feilian,
            ),
        )
        assertEquals(
            "无法连接到对方设备，请确认对方已打开 RemoteSync 且飞连在线",
            FailureText.describe(refused, host = "192.168.58.204", connected = true, mode = ConnectionMode.Feilian),
        )
    }
}
