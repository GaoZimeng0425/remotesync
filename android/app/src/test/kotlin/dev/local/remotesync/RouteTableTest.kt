package dev.local.remotesync

import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.ErrorResponse
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.network
import dev.local.remotesync.net.Endpoint
import dev.local.remotesync.net.Remote
import dev.local.remotesync.net.Request
import dev.local.remotesync.net.Response
import dev.local.remotesync.net.RouteTable
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * 连接层的路由表（SPEC §3.2、§3.5）：业务登记端点，准入、令牌、分派、把拒绝翻成响应都由它做。
 * 和 Mac 的 RouteTableTests 是同一组用例，带参数的模板路由只有 Android 的截图端点在用
 */
class RouteTableTest {
    private class Secret : Exception("不能漏出去的细节")

    private fun knock(
        method: String = "GET",
        path: String = "/v1/things",
        token: String? = RIGHT_TOKEN,
        source: String = "127.0.0.1",
        senderToken: String? = null,
    ): Request {
        val headers = buildMap {
            if (token != null) put("authorization", "Bearer $token")
            if (senderToken != null) put("x-remotesync-from", senderToken)
        }
        return Request(method, path, headers, remoteAddress = source)
    }

    private fun ok(text: String = "到了") = Response(200, emptyMap(), text.toByteArray())

    private fun arrived(response: Response) = response.status == 200 && response.body.copyOf().contentEquals("到了".toByteArray())

    private fun error(response: Response): ErrorResponse = Wire.decode(response.body)

    private fun serving(calls: AtomicInteger = AtomicInteger()): RouteTable = RouteTable.build({ it == RIGHT_TOKEN }) {
        route("GET", "/v1/things") { _, _ ->
            calls.incrementAndGet()
            ok()
        }
    }.build()

    @Test
    fun aRegisteredRouteIsServed() = runBlocking {
        assert(arrived(serving().handle(knock())))
    }

    @Test
    fun theHandlerSeesWhoKnocked() = runBlocking {
        val seen = AtomicReference<Remote?>()
        val table = RouteTable.build({ true }) {
            route("GET", "/v1/things", requiresToken = false) { _, remote ->
                seen.set(remote)
                ok()
            }
        }.build()
        table.handle(knock(senderToken = "发送方的令牌"))
        val remote = seen.get()!!
        assertEquals("127.0.0.1", remote.address)
        assertEquals("发送方的令牌", remote.senderToken)
    }

    @Test
    fun anUnregisteredPathIs404AndNoHandlerRuns() = runBlocking {
        val calls = AtomicInteger()
        val response = serving(calls).handle(knock("GET", "/v1/elsewhere"))
        assertEquals(404, response.status)
        assertEquals("not_found", error(response).error)
        assertEquals(0, calls.get())
    }

    @Test
    fun theMethodHasToMatchToo() = runBlocking {
        assertEquals(404, serving().handle(knock("POST")).status)
    }

    @Test
    fun aRouteThatNeedsATokenTurnsAwayBadTokens() = runBlocking {
        val calls = AtomicInteger()
        val table = serving(calls)
        val missing = table.handle(knock(token = null))
        assertEquals(401, missing.status)
        assertEquals("unauthorized", error(missing).error)
        assertEquals(401, table.handle(knock(token = "错的令牌")).status)
        assertEquals(0, calls.get())
    }

    @Test
    fun aRouteThatNeedsNoTokenServesAStranger() = runBlocking {
        val table = RouteTable.build({ false }) {
            route("POST", "/v1/pair", requiresToken = false) { _, _ -> ok() }
        }.build()
        assert(arrived(table.handle(knock("POST", "/v1/pair", token = null))))
    }

    @Test
    fun aSourceTheNetworkDoesNotAdmitIs403InItsOwnWords() = runBlocking {
        val calls = AtomicInteger()
        val response = serving(calls).handle(knock(source = "100.64.1.1"), ConnectionMode.Feilian.network)
        assertEquals(403, response.status)
        assertEquals("只接受来自飞连或局域网的连接", error(response).message)
        assertEquals(0, calls.get())
    }

    @Test
    fun aRejectionThrownByTheHandlerBecomesItsResponse() = runBlocking {
        val table = RouteTable.build({ true }) {
            route("POST", "/v1/things", requiresToken = false) { _, _ -> throw ProtocolError.BadRequest("缺东西") }
        }.build()
        val response = table.handle(knock("POST", "/v1/things", token = null))
        assertEquals(400, response.status)
        assertEquals("bad_request", error(response).error)
    }

    @Test
    fun anyOtherErrorIs500WithoutItsDetails() = runBlocking {
        val table = RouteTable.build({ true }) {
            route("GET", "/v1/things", requiresToken = false) { _, _ -> throw Secret() }
        }.build()
        val response = table.handle(knock(token = null))
        assertEquals(500, response.status)
        assertEquals("internal", error(response).error)
    }

    @Test
    fun theLastRegistrationOfTheSameRouteWins() = runBlocking {
        val table = RouteTable.build({ true }) {
            route("GET", "/v1/things") { _, _ -> ok() }
            route("GET", "/v1/things", requiresToken = false) { _, _ -> ok("换了人") }
        }.build()
        val response = table.handle(knock(token = null))
        assertEquals(200, response.status)
        assert(response.body.copyOf().contentEquals("换了人".toByteArray()))
    }

    @Test
    fun shapeTellsTheServerHowToReadTheBody() {
        val table = RouteTable.build({ true }) {
            route("GET", "/v1/info") { _, _ -> ok() }
            route("POST", "/v1/messages", body = RouteTable.BodyShape.SMALL) { _, _ -> ok() }
            route("POST", "/v1/files", body = RouteTable.BodyShape.UPLOAD) { _, _ -> ok() }
        }.build()
        assertEquals(RouteTable.BodyShape.EMPTY, table.shape("GET", "/v1/info"))
        assertEquals(RouteTable.BodyShape.SMALL, table.shape("POST", "/v1/messages"))
        assertEquals(RouteTable.BodyShape.UPLOAD, table.shape("POST", "/v1/files"))
        assertNull(table.shape("GET", "/v1/files"))
        assertNull(table.shape("POST", "/v1/pair"))
    }

    /** 方法、路径、要不要令牌、请求体长什么样，每个端点只有这一份（SPEC §3.2） */
    @Test
    fun endpointsCarryTheirOwnRules() {
        val expected = listOf(
            Triple(Endpoint.INFO, "GET" to "/v1/info", true to RouteTable.BodyShape.EMPTY),
            Triple(Endpoint.PAIR, "POST" to "/v1/pair", false to RouteTable.BodyShape.SMALL),
            Triple(Endpoint.MESSAGES, "POST" to "/v1/messages", true to RouteTable.BodyShape.SMALL),
            Triple(Endpoint.FILES, "POST" to "/v1/files", true to RouteTable.BodyShape.UPLOAD),
            Triple(Endpoint.SCREENSHOTS, "GET" to "/v1/screenshots", true to RouteTable.BodyShape.EMPTY),
            Triple(Endpoint.SCREENSHOT_THUMBNAIL, "GET" to "/v1/screenshots/{id}/thumbnail", true to RouteTable.BodyShape.EMPTY),
            Triple(Endpoint.SCREENSHOT_FETCH, "POST" to "/v1/screenshots/{id}/fetch", true to RouteTable.BodyShape.EMPTY),
        )
        for ((endpoint, methodAndPath, tokenAndBody) in expected) {
            assertEquals(endpoint.method, methodAndPath.first)
            assertEquals(endpoint.path, methodAndPath.second)
            assertEquals(endpoint.requiresToken, tokenAndBody.first)
            assertEquals(endpoint.body, tokenAndBody.second)
        }
        assertEquals(1 shl 20, Endpoint.TEXT_LIMIT)
    }

    @Test
    fun screenshotPathsAreFilledFromTheTemplate() {
        assertEquals("/v1/screenshots/7/thumbnail", Endpoint.SCREENSHOT_THUMBNAIL.pathOf("7"))
        assertEquals("/v1/screenshots/7/fetch", Endpoint.SCREENSHOT_FETCH.pathOf("7"))
    }

    @Test
    fun aTemplateRouteHandsItsParameterToTheHandler() = runBlocking {
        val seen = AtomicReference<Map<String, String>>()
        val table = RouteTable.build({ true }) {
            route("GET", "/v1/screenshots/{id}/thumbnail") { request, _ ->
                seen.set(request.pathParameters)
                ok()
            }
        }.build()
        assertEquals(200, table.handle(knock("GET", "/v1/screenshots/7/thumbnail")).status)
        assertEquals(mapOf("id" to "7"), seen.get())
        assertEquals(404, table.handle(knock("GET", "/v1/screenshots/7")).status)
        assertEquals(404, table.handle(knock("GET", "/v1/screenshots/7/thumb/nail")).status)
    }

    companion object {
        private const val RIGHT_TOKEN = "对的令牌"
    }
}
