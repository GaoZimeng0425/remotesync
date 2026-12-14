package dev.local.remotesync

import dev.local.remotesync.data.ErrorResponse
import dev.local.remotesync.data.FetchResponse
import dev.local.remotesync.data.Screenshot
import dev.local.remotesync.data.ScreenshotPage
import dev.local.remotesync.data.ScreenshotSource
import dev.local.remotesync.data.Wire
import dev.local.remotesync.net.Request
import dev.local.remotesync.net.Response
import dev.local.remotesync.net.Endpoint
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import java.io.File

/** 直接拿构造好的请求打接收端的路由表，覆盖截图三个端点的鉴权、开关与分支 */
class ScreenshotRoutesTest {
    private lateinit var h: Harness
    private lateinit var source: FakeSource
    private var screenshotsAllowed: Boolean = false
    private var photoPermissionGranted: Boolean = false
    private val sent = ArrayList<Pair<Screenshot, String>>()

    @Before
    fun setUp() {
        h = Harness()
        source = FakeSource(
            recent = listOf(
                Screenshot("9", "b.png", "image/png", 2, 1_733_300_001_000, 10, 20),
                Screenshot("8", "a.jpg", "image/jpeg", 1, 1_733_300_000_000, 1, 2),
            ),
            thumbnailBytes = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 1, 2, 3),
        )
        h.receiver.screenshotsEnabled = { screenshotsAllowed && photoPermissionGranted }
        h.receiver.screenshotSource = source
        h.receiver.sendScreenshot = { screenshot, peerId ->
            sent.add(screenshot to peerId)
            MESSAGE_ID
        }
        h.registerPeer("100.64.1.1")
    }

    private fun request(
        method: String,
        path: String,
        token: String? = h.config.config.token,
        host: String? = "100.64.1.1",
        from: String? = null,
    ): Request {
        val headers = buildMap {
            if (token != null) put("authorization", "Bearer $token")
            if (from != null) put("x-remotesync-from", from)
        }
        return Request(method, path, headers, remoteAddress = host)
    }

    private fun handle(request: Request): Response = runBlocking { h.receiver.routes.handle(request) }

    private fun error(response: Response): String = Wire.decode<ErrorResponse>(response.body).error

    private val peerId: String get() = h.peers.peerByAddress("100.64.1.1")!!.id

    @Test
    fun `开关关着时三个端点都回 screenshots_off，假的来源一次都没被问`() {
        screenshotsAllowed = false
        photoPermissionGranted = true

        val list = handle(request("GET", Endpoint.SCREENSHOTS.path))
        val thumbnail = handle(request("GET", "/v1/screenshots/9/thumbnail"))
        val fetch = handle(request("POST", "/v1/screenshots/9/fetch"))

        for (response in listOf(list, thumbnail, fetch)) {
            assertEquals(403, response.status)
            assertEquals("screenshots_off", error(response))
        }
        assertEquals(emptyList<String>(), source.asked)
        assertEquals(0, sent.size)
    }

    @Test
    fun `开关开着有权限时列表回 200，顺序和假的来源给的一样`() {
        on()

        val response = handle(request("GET", Endpoint.SCREENSHOTS.path))
        assertEquals(200, response.status)
        assertEquals(ScreenshotPage(source.recent), Wire.decode<ScreenshotPage>(response.body))
    }

    @Test
    fun `缩略图回 200，content-type 是 jpeg，正文字节和假的一样`() {
        on()

        val response = handle(request("GET", "/v1/screenshots/9/thumbnail"))
        assertEquals(200, response.status)
        assertEquals("image/jpeg", response.headers["content-type"])
        assertEquals(source.thumbnailBytes.size.toString(), response.headers["content-length"])
        assertArrayEquals(source.thumbnailBytes, response.body)
    }

    @Test
    fun `缩略图和取回时编号找不到回 404 not_found`() {
        on()

        val thumbnail = handle(request("GET", "/v1/screenshots/999/thumbnail"))
        assertEquals(404, thumbnail.status)
        assertEquals("not_found", error(thumbnail))

        val fetch = handle(request("POST", "/v1/screenshots/999/fetch"))
        assertEquals(404, fetch.status)
        assertEquals("not_found", error(fetch))
        assertEquals(0, sent.size)
    }

    @Test
    fun `编号不是数字串或路径形状不对都回 404 not_found`() {
        on()

        val shapes = listOf(
            request("GET", "/v1/screenshots/abc/thumbnail"),
            request("GET", "/v1/screenshots/7a/thumbnail"),
            request("POST", "/v1/screenshots/7x/fetch"),
            request("GET", "/v1/screenshots/7"),
            request("GET", "/v1/screenshots/7/extra/thumbnail"),
            request("GET", "/v1/screenshots//thumbnail"),
        )
        for (shape in shapes) {
            val response = handle(shape)
            assertEquals("「${shape.path}」应该按找不到处理", 404, response.status)
            assertEquals("not_found", error(response))
        }
        assertEquals(emptyList<String>(), source.asked)
    }

    @Test
    fun `令牌不对或不带令牌回 401 unauthorized，假的来源没被问`() {
        on()

        val wrongToken = handle(request("POST", "/v1/screenshots/9/fetch", token = "wrong-token"))
        assertEquals(401, wrongToken.status)
        assertEquals("unauthorized", error(wrongToken))

        for (path in listOf(Endpoint.SCREENSHOTS.path, "/v1/screenshots/9/thumbnail", "/v1/screenshots/9/fetch")) {
            val method = if (path.endsWith("/fetch")) "POST" else "GET"
            val response = handle(request(method, path, token = null))
            assertEquals("「$path」不带令牌应该回 401", 401, response.status)
            assertEquals("unauthorized", error(response))
        }
        assertEquals(emptyList<String>(), source.asked)
    }

    @Test
    fun `令牌对但来源对不上任何已配对的记录时三个端点都回 401，假的来源没被问`() {
        on()

        val replies = listOf(
            request("GET", Endpoint.SCREENSHOTS.path, host = "100.64.9.9"),
            request("GET", "/v1/screenshots/9/thumbnail", host = "100.64.9.9"),
            request("POST", "/v1/screenshots/9/fetch", host = "100.64.9.9"),
        ).map(::handle)

        for (reply in replies) {
            assertEquals(401, reply.status)
            assertEquals("unauthorized", error(reply))
        }
        assertEquals(emptyList<String>(), source.asked)
        assertEquals(0, sent.size)

        // 开关关着也一样，先认对端，不让对不上号的来源看出开关的状态
        screenshotsAllowed = false
        for (path in listOf(Endpoint.SCREENSHOTS.path, "/v1/screenshots/9/thumbnail", "/v1/screenshots/9/fetch")) {
            val method = if (path.endsWith("/fetch")) "POST" else "GET"
            val reply = handle(request(method, path, host = "100.64.9.9"))
            assertEquals(401, reply.status)
            assertEquals("unauthorized", error(reply))
        }
        assertEquals(emptyList<String>(), source.asked)
    }

    @Test
    fun `取回回 200，sendScreenshot 收到那一张和对端在 PeerStore 里的 ID，回的 ID 就是它返回的`() {
        on()
        val ninth = source.recent.first { it.id == "9" }

        val response = handle(request("POST", "/v1/screenshots/9/fetch"))

        assertEquals(200, response.status)
        assertEquals(Wire.encode(FetchResponse(MESSAGE_ID)).decodeToString(), response.body.decodeToString())
        assertEquals(listOf(ninth to peerId), sent)
    }

    @Test
    fun `POST 打列表、GET 打取回都回 404`() {
        on()

        assertEquals(404, handle(request("POST", Endpoint.SCREENSHOTS.path)).status)
        assertEquals(404, handle(request("GET", "/v1/screenshots/9/fetch")).status)
    }

    @Test
    fun `开关开着但没有读照片的权限时回 403`() {
        screenshotsAllowed = true
        photoPermissionGranted = false

        val response = handle(request("GET", Endpoint.SCREENSHOTS.path))

        assertEquals(403, response.status)
        assertEquals("screenshots_off", error(response))
        assertEquals(emptyList<String>(), source.asked)
    }

    /** 开关和权限都开着，能走到干活的那几条路 */
    private fun on() {
        screenshotsAllowed = true
        photoPermissionGranted = true
    }

    /** 三个端点也按 X-RemoteSync-From 认对端：头对得上就把对端挪到新地址（SPEC §3.1、§3.4） */
    @Test
    fun `截图端点也按头里的令牌认对端`() {
        on()

        for ((method, path) in listOf(
            "GET" to Endpoint.SCREENSHOTS.path,
            "GET" to "/v1/screenshots/9/thumbnail",
            "POST" to "/v1/screenshots/9/fetch",
        )) {
            val response = handle(request(method, path, host = "100.64.8.8", from = Harness.PEER_TOKEN))
            assertEquals("「$path」", 200, response.status)
        }
        val stored = h.peers.peerByAddress("100.64.8.8")!!
        assertEquals("100.64.8.8", stored.host)
        assertEquals(listOf("100.64.8.8"), stored.addresses)
    }

    private class FakeSource(
        val recent: List<Screenshot>,
        val thumbnailBytes: ByteArray,
    ) : ScreenshotSource {
        /** 记下每次被问的编号，顺序就是被问的顺序 */
        val asked = ArrayList<String>()

        override suspend fun recent(): List<Screenshot> {
            asked += "recent"
            return recent
        }

        override suspend fun thumbnail(id: String): ByteArray? {
            asked += "thumbnail($id)"
            return thumbnailBytes.takeIf { recent.any { screenshot -> screenshot.id == id } }
        }

        override suspend fun find(id: String): Screenshot? {
            asked += "find($id)"
            return recent.firstOrNull { it.id == id }
        }

        override suspend fun copyOriginal(id: String, destination: File): Boolean {
            asked += "copyOriginal($id)"
            return false
        }
    }

    companion object {
        const val MESSAGE_ID = "6f9619ff-8b86-d011-b42d-00c04fc964ff"
    }
}
