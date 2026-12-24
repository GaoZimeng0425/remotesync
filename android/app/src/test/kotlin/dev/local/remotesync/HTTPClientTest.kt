package dev.local.remotesync

import dev.local.remotelink.core.AccessToken
import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.network
import dev.local.remotesync.net.HTTPClient
import dev.local.remotesync.net.ReceiveServer
import dev.local.remotesync.net.Response
import dev.local.remotesync.net.RouteTable
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.Serializable
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.SocketAddress
import java.net.URI
import java.net.URL
import java.nio.file.Files

/**
 * 通用的 HTTP 客户端对着通用的接收端（SPEC §4）：中间只有请求、应答和线上的错误信封，没有任何 RemoteSync 的业务。
 * 与 Mac 的 HTTPClientTests.swift 对应
 */
class HTTPClientTest {
    private val token = AccessToken.generate()
    private val root: File = Files.createTempDirectory("remotesync-httpclient-").toFile()
    private var server: ReceiveServer? = null

    @After
    fun tearDown() {
        server?.let { runBlocking { it.stop() } }
        root.deleteRecursively()
    }

    /** 只登记三条业务无关的路由：回一个 JSON 的、回 403 的、收一个文件的 */
    private suspend fun serving(): HTTPClient {
        val routes = RouteTable.build(authorize = { true }) {
            route("GET", "/v1/things", requiresToken = false) { _, _ -> Response.json(Wire.encode(Thing("7"))) }
            route("GET", "/v1/secret", requiresToken = false) { _, _ -> throw ProtocolError.ForbiddenNetwork("测试：不放行") }
            route("POST", "/v1/upload", body = RouteTable.BodyShape.UPLOAD) { request, _ ->
                var seen = "收到文件"
                if (request.upload == null) seen = "没有文件"
                if (request.headers["x-thing"] != "1") seen = "没带头"
                Response.json(Wire.encode(Thing(seen)))
            }
        }.build()
        val started = ReceiveServer({ 0 }, routes, File(root, "incoming").apply { mkdirs() }, admission = { ConnectionMode.Tailscale.network })
        started.start()
        server = started
        return HTTPClient(
            "127.0.0.1",
            checkNotNull(started.port),
            headers = { mapOf("Authorization" to "Bearer $token", "X-Thing" to "1") },
        )
    }

    /** 这台设备设了代理时也直连对端 */
    @Test
    fun theSystemProxyIsIgnored() {
        val client = runBlocking { serving() }
        val original = ProxySelector.getDefault()
        ProxySelector.setDefault(object : ProxySelector() {
            // 端口 1 上没人听，走了代理就连不上
            override fun select(uri: URI) = listOf(Proxy(Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", 1)))
            override fun connectFailed(uri: URI, address: SocketAddress, error: IOException) = Unit
        })
        try {
            assertEquals(Thing("7"), runBlocking { client.json<Thing>("GET", "/v1/things") })
        } finally {
            ProxySelector.setDefault(original)
        }
    }

    @Test
    fun a2xxReplyIsDecoded() {
        val client = runBlocking { serving() }
        assertEquals(Thing("7"), runBlocking { client.json<Thing>("GET", "/v1/things") })
    }

    /** 对方回的不是 2xx：状态码和错误信封里的错误码、那句话原样带走 */
    @Test
    fun aRejectionCarriesTheStatusAndTheEnvelope() {
        val client = runBlocking { serving() }
        val forbidden = assertThrows(HTTPClient.Rejected::class.java) { runBlocking { client.json<Thing>("GET", "/v1/secret") } }
        assertEquals(HTTPClient.Rejected(403, "forbidden_network", "测试：不放行"), forbidden)
        val missing = assertThrows(HTTPClient.Rejected::class.java) { runBlocking { client.json<Thing>("GET", "/v1/nowhere") } }
        assertEquals(HTTPClient.Rejected(404, "not_found", "接口不存在"), missing)
    }

    /** 正文不是错误信封时只剩状态码 */
    @Test
    fun aRejectionWithoutAnEnvelopeKeepsOnlyTheStatus() {
        val rejected = assertThrows(HTTPClient.Rejected::class.java) {
            HTTPClient.decode<Thing>(502, "<html>bad gateway</html>".toByteArray())
        }
        assertEquals(HTTPClient.Rejected(502, null, null), rejected)
    }

    /** IPv6 字面量进地址要带方括号，已经带了的不重复加。
     * 主机名合不合法这里判不了：JDK 的 URL 带空格的主机名也照拼，那一关在 PeerClient，AddressInputTest.invalidAddressIsAnErrorNotACrash 守着 */
    @Test
    fun anAddressThatCannotBeBuiltIsReportedAsSuch() {
        assertEquals(URL("http://[fe80::1]:57290/v1/things"), HTTPClient("fe80::1", 57290).url("/v1/things"))
        assertEquals(URL("http://[fe80::1]:57290/v1/things"), HTTPClient("[fe80::1]", 57290).url("/v1/things"))
    }

    /** 上传带着每个请求都有的头，文件原样到对方，进度一路报到了头 */
    @Test
    fun anUploadSendsTheFileAndReportsProgress() {
        val client = runBlocking { serving() }
        val file = File(root, "payload.bin")
        file.writeBytes(ByteArray(300_000) { 0xAB.toByte() })
        val reports = mutableListOf<Pair<Long, Long>>()
        val reply = runBlocking {
            client.upload("/v1/upload", file, "application/octet-stream", progress = { sent, total -> reports += sent to total })
        }
        assertEquals(Thing("收到文件"), HTTPClient.decode<Thing>(reply.status, reply.body))
        val last = reports.last()
        assertEquals(last.second, last.first)
        assertTrue("进度报到的总量 ${last.second} 比文件小", last.second >= 300_000)
    }
}

@Serializable
private data class Thing(val id: String)
