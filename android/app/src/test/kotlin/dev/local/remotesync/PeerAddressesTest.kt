package dev.local.remotesync

import dev.local.remotesync.data.InfoResponse
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerAddresses
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.Endpoint
import dev.local.remotesync.net.Remote
import dev.local.remotesync.net.Request
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** 两台设备互相报的地址（SPEC §3.1、§3.3）。和 Mac 的 PeerAddressesTests 是同一组用例 */
class PeerAddressesTest {
    private val directory: File = Files.createTempDirectory("remotesync-addresses-").toFile()
    private val file = File(directory, "peers.json")
    private val store = PeerStore(file)

    @After
    fun tearDown() {
        directory.deleteRecursively()
    }

    private fun paired(host: String, addresses: List<String>): Peer = store.upsert(Peer(newId(), "平板", host, 1, TOKEN, addresses = addresses))

    private fun remote(address: String, reporting: List<String>?) = Remote(address, TOKEN, reporting)

    @Test
    fun onlyAddressesOfTheThreeNetworksAreAccepted() {
        val raw = listOf("100.64.1.8", " 192.168.1.8 ", "::ffff:192.168.1.8", "8.8.8.8", "127.0.0.1", "::1", "example.com", "", "fd7a:115c:a1e0::8")
        assertEquals(listOf("100.64.1.8", "192.168.1.8", "fd7a:115c:a1e0::8"), PeerAddresses.accepted(raw))
        assertEquals(8, PeerAddresses.accepted((1..20).map { "10.0.0.$it" }).size)
    }

    @Test
    fun candidatesPutOneTailscaleAddressFirst() {
        val addresses = listOf("192.168.1.8", "100.64.1.8", "10.8.0.8", "fd7a:115c:a1e0::8")
        assertEquals(listOf("100.64.1.8", "192.168.1.8", "10.8.0.8"), PeerAddresses.candidates("192.168.1.8", addresses))
        assertEquals(listOf("pad.tail1.ts.net"), PeerAddresses.candidates("pad.tail1.ts.net", listOf("100.64.1.8")))
        assertEquals(listOf("100.64.1.8"), PeerAddresses.candidates("100.64.1.8", emptyList()))
    }

    /** 对方带着全部地址来，这边的记录换成新的，重启后还在 */
    @Test
    fun aReportReplacesTheRecordedAddresses() {
        val peer = paired("192.168.1.8", listOf("192.168.1.8"))
        val known = checkNotNull(store.identify(remote("::ffff:10.8.0.9", listOf("100.64.1.8", "10.8.0.9"))))
        assertEquals(peer.id, known.id)
        assertEquals(listOf("100.64.1.8", "10.8.0.9"), known.addresses)
        assertEquals("10.8.0.9", known.host)
        assertEquals(listOf(known), PeerStore(file).peers.value)
    }

    @Test
    fun aNameIsKeptAndAMissingSourceIsAdded() {
        paired("pad.tail1.ts.net", listOf("100.64.1.8"))
        val known = checkNotNull(store.identify(remote("10.8.0.9", listOf("100.64.1.8", "8.8.8.8"))))
        assertEquals("pad.tail1.ts.net", known.host)
        assertEquals(listOf("100.64.1.8", "10.8.0.9"), known.addresses)
    }

    /** 旧版本不报地址，照旧跟着来源走 */
    @Test
    fun anOldVersionIsFollowedByItsSource() {
        paired("192.168.1.8", listOf("192.168.1.8"))
        val known = checkNotNull(store.identify(remote("192.168.1.9", null)))
        assertEquals("192.168.1.9", known.host)
        assertEquals(listOf("192.168.1.9"), known.addresses)
    }

    /** 两个局域网里会有同一个私网地址，不能把两台设备并成一台；Tailscale 的地址是唯一的，照旧合并 */
    @Test
    fun aSharedPrivateAddressDoesNotMergeTwoDevices() {
        paired("100.64.1.8", listOf("100.64.1.8", "192.168.1.8"))
        store.upsert(Peer(newId(), "手机", "100.64.1.9", 1, "phone-token-0123456789-abcdefgh", addresses = listOf("100.64.1.9", "192.168.1.8")))
        assertEquals(2, store.peers.value.size)
        store.upsert(Peer(newId(), "平板", "192.168.1.8", 1, "new-token-0123456789-abcdefghij", addresses = listOf("192.168.1.8", "100.64.1.8")))
        assertEquals(2, store.peers.value.size)
    }

    /** 整条路走一遍：请求头进来，记录换掉，应答里带着这边的地址 */
    @Test
    fun infoLearnsFromTheHeaderAndAnswersWithOwnAddresses() = runBlocking {
        val h = Harness()
        try {
            h.registerPeer("192.168.1.8", TOKEN)
            h.receiver.ownAddresses = { listOf("100.64.0.1", "192.168.1.5") }
            val headers = mapOf(
                "authorization" to "Bearer ${h.config.config.token}", "x-remotesync-from" to TOKEN,
                "x-remotesync-addresses" to "100.64.1.8, 192.168.1.8",
            )
            val response = h.receiver.routes.handle(Request("GET", Endpoint.INFO.path, headers, remoteAddress = "192.168.1.8"))
            assertEquals(200, response.status)
            assertEquals(listOf("100.64.0.1", "192.168.1.5"), Wire.decode<InfoResponse>(response.body).addresses)
            assertEquals(listOf("100.64.1.8", "192.168.1.8"), h.peers.peers.value.single().addresses)
        } finally {
            h.cleanup()
        }
    }

    /** 旧版本的消息里没有 addresses，照常解得出来 */
    @Test
    fun messagesWithoutAddressesStillDecode() {
        val info = Wire.decode<InfoResponse>("""{"app":"remotesync","protocol":1,"deviceName":"Mac","port":57290}""".toByteArray())
        assertTrue(info.addresses.isEmpty())
        val request = Wire.decode<PairRequest>("""{"deviceName":"Mac","port":57290,"token":"t"}""".toByteArray())
        assertTrue(request.addresses.isEmpty())
    }

    private companion object {
        const val TOKEN = "peer-token-0123456789-abcdefghij"
    }
}
