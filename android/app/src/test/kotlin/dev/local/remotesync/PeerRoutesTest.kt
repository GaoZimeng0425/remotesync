package dev.local.remotesync

import dev.local.remotesync.data.InfoResponse
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.SendFailure
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.ErrorResponse
import dev.local.remotesync.net.PeerClient
import dev.local.remotesync.net.PeerRoutes
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.ConnectException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketException
import java.net.SocketTimeoutException
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread

/** 对端有几个地址时走哪个（SPEC §4「挑地址」）。和 Mac 的 PeerRoutesTests 是同一组用例 */
class PeerRoutesTest {
    /** 记下问过谁。[answers] 是每个地址多少毫秒以后答话，不在里面的问不通 */
    private class Knocks(private val answers: Map<String, Long>) {
        val hosts = CopyOnWriteArrayList<String>()

        suspend fun knock(host: String, port: Int) {
            hosts += host
            delay(answers[host] ?: throw if (host == TAILSCALE) SocketTimeoutException("$port") else ConnectException("$port"))
        }
    }

    private fun routes(knocks: Knocks, own: List<String> = emptyList(), now: () -> Long = { 0 }) =
        PeerRoutes(ownAddresses = { own }, now = now, knock = knocks::knock)

    @Test
    fun theOnlyAddressIsUsedWithoutAsking() = runBlocking {
        val knocks = Knocks(emptyMap())
        assertEquals(LAN, routes(knocks).host(listOf(LAN), 1))
        assertTrue(knocks.hosts.isEmpty())
    }

    @Test
    fun aDeadAddressDoesNotStandInTheWay() = runBlocking {
        assertEquals(LAN, routes(Knocks(mapOf(LAN to 0))).host(listOf(TAILSCALE, FEILIAN, LAN), 1))
    }

    /** Tailscale 加密，慢一点也先走它；慢过一秒就不等了 */
    @Test
    fun tailscaleIsPreferredWithinTheGracePeriod() = runBlocking {
        val hosts = listOf(TAILSCALE, LAN)
        assertEquals(TAILSCALE, routes(Knocks(mapOf(TAILSCALE to 100, LAN to 0))).host(hosts, 1))
        assertEquals(LAN, routes(Knocks(mapOf(TAILSCALE to 8_000, LAN to 0))).host(hosts, 1))
    }

    @Test
    fun onlyTheNetworksThisDeviceIsOnAreAsked() = runBlocking {
        val knocks = Knocks(mapOf(TAILSCALE to 0, LAN to 0))
        assertEquals(LAN, routes(knocks, own = listOf("192.168.1.5")).host(listOf(TAILSCALE, LAN), 1))
        assertEquals(listOf(LAN), knocks.hosts.toList())
        // 滤掉以后一个都不剩，就都问
        assertEquals(LAN, routes(Knocks(mapOf(LAN to 0)), own = listOf("100.64.0.1")).host(listOf(FEILIAN, LAN), 1))
    }

    /** 走通过的局域网地址三十秒以内优先，不用每条都多等 Tailscale 一秒；一直走它也不延长 */
    @Test
    fun aRecentRouteIsPreferredUntilItFailsOrAges() = runBlocking {
        val hosts = listOf(TAILSCALE, LAN)
        var clock = 0L
        val routes = routes(Knocks(mapOf(TAILSCALE to 0, LAN to 100)), now = { clock })
        routes.remember(LAN, hosts, 1)
        assertEquals(LAN, routes.host(hosts, 1))
        routes.forget(hosts, 1)
        assertEquals(TAILSCALE, routes.host(hosts, 1))
        routes.remember(LAN, hosts, 1)
        clock = 20_000
        routes.remember(LAN, hosts, 1)
        clock = 31_000
        assertEquals(TAILSCALE, routes.host(hosts, 1))
    }

    /** 刚走通就换了网：不能不问就发到已经断掉的地址上 */
    @Test
    fun aRecentRouteThatWentDeadIsNotUsedBlindly() = runBlocking {
        val hosts = listOf(TAILSCALE, LAN)
        val routes = routes(Knocks(mapOf(TAILSCALE to 8_000, LAN to 0)))
        routes.remember(TAILSCALE, hosts, 1)
        assertEquals(LAN, routes.host(hosts, 1))
    }

    @Test
    fun whenNobodyAnswersTheFirstFailureIsTheReason() {
        assertThrows(SocketTimeoutException::class.java) {
            runBlocking { routes(Knocks(emptyMap())).host(listOf(TAILSCALE, LAN), 1) }
        }
    }

    /** 问地址的那一发不带令牌，只认 RemoteSync 的 401；别的程序回 200 不算 */
    @Test
    fun askingCarriesNoTokenAndOnlyRemoteSyncCounts() = runBlocking {
        Answering("127.0.0.1", 0, 200, Wire.encode(InfoResponse(deviceName = "别的程序", port = 1))).use { stranger ->
            Answering("::1", stranger.port, 401, Wire.encode(ErrorResponse("unauthorized", "配对已失效"))).use { peer ->
                assertEquals("::1", PeerRoutes().host(listOf("127.0.0.1", "::1"), stranger.port))
                val heads = stranger.heads + peer.heads
                assertEquals(2, heads.size)
                assertTrue(heads.joinToString(), heads.none { "authorization" in it || "x-remotesync-from" in it })
            }
        }
    }

    /** 令牌只交给答得出 RemoteSync 应答的那个地址，请求里带着这边的地址；没人答话就谁也不给 */
    @Test
    fun theTokenGoesOnlyToTheAddressThatAnswers() = runBlocking {
        Answering("127.0.0.1", 0, 200, Wire.encode(InfoResponse(deviceName = "对方", port = 1))).use { server ->
            val peer = Peer(newId(), "对方", "127.0.0.1", server.port, "peer-token-0123456789-abcdefghij", addresses = listOf(LAN))
            fun client(vararg answering: String) = PeerClient(
                peer, "own-token-0123456789-abcdefghij",
                routes(Knocks(answering.associateWith { 0L }), own = listOf("100.64.0.1", "192.168.1.5")),
            )
            assertThrows(SendFailure.Unreachable::class.java) {
                runBlocking {
                    PeerClient(peer.copy(addresses = listOf(TAILSCALE)), "own-token-0123456789-abcdefghij", routes(Knocks(emptyMap()))).fetchInfo()
                }
            }
            assertTrue(server.heads.isEmpty())

            client("127.0.0.1").fetchInfo()
            val head = server.heads.single()
            assertTrue(head, "authorization: bearer peer-token" in head)
            assertTrue(head, "x-remotesync-addresses: 100.64.0.1,192.168.1.5" in head)
        }
    }

    /** 每条连接都回同一份应答，记下收到的请求头（小写） */
    private class Answering(address: String, port: Int, status: Int, body: ByteArray) : AutoCloseable {
        val heads = CopyOnWriteArrayList<String>()
        private val socket = ServerSocket(port, 8, InetAddress.getByName(address))
        val port: Int = socket.localPort

        init {
            thread(isDaemon = true) {
                try {
                    while (true) socket.accept().use { connection ->
                        connection.soTimeout = 10_000
                        val head = StringBuilder()
                        val input = connection.getInputStream()
                        while (!head.endsWith("\r\n\r\n")) head.append(input.read().also { check(it >= 0) }.toChar())
                        heads += head.toString().lowercase()
                        val top = "HTTP/1.1 $status X\r\nContent-Type: application/json\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n"
                        connection.getOutputStream().run { write(top.toByteArray(Charsets.US_ASCII)); write(body); flush() }
                    }
                } catch (_: SocketException) {
                    // 用例结束时关掉了监听
                }
            }
        }

        override fun close() = socket.close()
    }

    private companion object {
        const val TAILSCALE = "100.64.1.8"
        const val FEILIAN = "10.8.0.8"
        const val LAN = "192.168.1.8"
    }
}
