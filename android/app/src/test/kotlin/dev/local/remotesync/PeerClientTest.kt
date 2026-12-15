package dev.local.remotesync

import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.SendFailure
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.Endpoint
import dev.local.remotesync.net.PeerClient
import dev.local.remotesync.net.ReceiveServer
import dev.local.remotesync.net.Response
import dev.local.remotesync.net.RouteTable
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** 连接怎么发是 HTTPClient 的事；这里守的是 PeerClient 把连接层抛出来的东西翻成 RemoteSync 自己的失败 */
class PeerClientTest {
    private val root: File = Files.createTempDirectory("remotesync-peerclient-").toFile()
    private var server: ReceiveServer? = null

    @After
    fun tearDown() {
        server?.let { runBlocking { it.stop() } }
        root.deleteRecursively()
    }

    /** 2xx 的正文不是要的那份内容时，说对方返回的内容无法识别，不当成崩溃 */
    @Test
    fun unrecognizedContentIsATransportFailure() {
        val routes = RouteTable.build(authorize = { true }) {
            route("GET", Endpoint.INFO.path, requiresToken = false) { _, _ -> Response(200, emptyMap(), "不是 JSON".toByteArray()) }
        }.build()
        val started = ReceiveServer({ 0 }, routes, File(root, "incoming").apply { mkdirs() })
        runBlocking { started.start() }
        server = started
        val client = PeerClient(Peer(newId(), "x", "127.0.0.1", checkNotNull(started.port), ""), ownToken = "x")
        val failure = assertThrows(SendFailure.Transport::class.java) { runBlocking { client.fetchInfo() } }
        assertEquals("对方返回的内容无法识别", failure.message)
    }
}
