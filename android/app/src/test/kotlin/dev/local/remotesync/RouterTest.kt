package dev.local.remotesync

import dev.local.remotesync.data.ErrorResponse
import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.InfoResponse
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.PairResponse
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.Receipt
import dev.local.remotesync.data.TextPayload
import dev.local.remotesync.data.Tokens
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.PairingCoordinator
import dev.local.remotesync.net.Request
import dev.local.remotesync.net.Response
import dev.local.remotesync.net.Router
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import kotlin.time.Duration.Companion.milliseconds

/** 直接拿构造好的请求打 Router，覆盖准入、鉴权和每条错误分支。与 Mac 端 RouterTests.swift 是同一组用例 */
class RouterTest {
    private lateinit var h: Harness

    @Before
    fun setUp() {
        h = Harness()
    }

    @After
    fun tearDown() {
        h.cleanup()
    }

    private fun request(
        method: String,
        path: String,
        token: String? = null,
        body: ByteArray? = null,
        host: String? = "100.64.1.1",
    ): Request {
        val headers = if (token == null) emptyMap() else mapOf("authorization" to "Bearer $token")
        return Request(method, path, headers, body = body, remoteAddress = host)
    }

    private fun error(response: Response): String = Wire.decode<ErrorResponse>(response.body).error

    @Test
    fun rejectsConnectionsFromOutsideTailscale() = runBlocking {
        for (host in listOf("192.168.1.5", null)) {
            val response = Router.handle(request("GET", Router.infoPath, token = h.config.config.token, host = host), h.receiver)
            assertEquals(403, response.status)
            assertEquals("forbidden_network", error(response))
        }
    }

    @Test
    fun requiresBearerToken() = runBlocking {
        val variants = listOf(mapOf("authorization" to "Basic abc"), mapOf("authorization" to "Bearer"), emptyMap())
        for (headers in variants) {
            val response = Router.handle(Request("GET", Router.infoPath, headers, remoteAddress = "100.64.1.1"), h.receiver)
            assertEquals(401, response.status)
            assertEquals("unauthorized", error(response))
        }
    }

    @Test
    fun infoEchoesDeviceName() = runBlocking {
        val response = Router.handle(request("GET", Router.infoPath, token = h.config.config.token), h.receiver)
        assertEquals(200, response.status)
        assertEquals(InfoResponse(deviceName = "接收方", port = 57_290), Wire.decode<InfoResponse>(response.body))
        assertEquals(Wire.contentType, response.headers["content-type"])
    }

    @Test
    fun pairNeedsAnApprover() = runBlocking {
        // 没有人能替用户点同意（例如界面不在前台）
        h.receiver.pairApprover = null
        val body = Wire.encode(PairRequest("发起方", 2, Tokens.generate()))
        val response = Router.handle(request("POST", Router.pairPath, body = body), h.receiver)
        assertEquals(409, response.status)
        assertEquals("not_in_foreground", error(response))
    }

    @Test
    fun pairRejectsIncompleteRequests() = runBlocking {
        h.receiver.pairApprover = ScriptedApprover(true)
        val bad = listOf(
            PairRequest("", 2, Tokens.generate()),
            PairRequest("A", 70_000, Tokens.generate()),
            PairRequest("A", 2, "太短"),
        )
        for (pair in bad) {
            val response = Router.handle(request("POST", Router.pairPath, body = Wire.encode(pair)), h.receiver)
            assertEquals(400, response.status)
        }
        assertTrue(h.peers.peers.value.isEmpty())
    }

    @Test
    fun declinedPairingIsNotRecorded() = runBlocking {
        h.receiver.pairApprover = ScriptedApprover(false)
        val body = Wire.encode(PairRequest("发起方", 2, Tokens.generate()))
        val response = Router.handle(request("POST", Router.pairPath, body = body), h.receiver)
        assertEquals(403, response.status)
        assertEquals("declined", error(response))
        assertTrue(h.peers.peers.value.isEmpty())
    }

    @Test
    fun acceptedPairingStoresRequesterAndReturnsOwnToken() = runBlocking {
        val approver = RecordingApprover(true)
        h.receiver.pairApprover = approver
        val pairRequest = PairRequest("发起方", 2, Tokens.generate())
        val response = Router.handle(request("POST", Router.pairPath, body = Wire.encode(pairRequest)), h.receiver)

        assertEquals(200, response.status)
        assertEquals(PairResponse("接收方", 57_290, h.config.config.token), Wire.decode<PairResponse>(response.body))
        assertEquals(listOf(pairRequest), approver.calls.map { it.first })
        val stored = h.peers.peers.value.single()
        assertEquals("发起方", stored.name)
        assertEquals("100.64.1.1", stored.host)
        assertEquals(listOf("100.64.1.1"), stored.addresses)
        // 来源地址认得出它；换一种写法（mapped 形式）也认得出
        assertEquals(stored.id, h.peers.peerByAddress("100.64.1.1")?.id)
        assertEquals(stored.id, h.peers.peerByAddress("::ffff:100.64.1.1")?.id)
        assertNull(h.peers.peerByAddress("100.64.1.2"))
    }

    @Test
    fun rePairingUpdatesInsteadOfDuplicating() = runBlocking {
        h.peers.upsert(Peer(newId(), "旧名字", "100.64.1.1", 2, "old-token-0123456789-abcdefghij"))
        h.receiver.pairApprover = ScriptedApprover(true)
        val token = Tokens.generate()
        Router.handle(request("POST", Router.pairPath, body = Wire.encode(PairRequest("新名字", 3, token))), h.receiver)
        assertEquals(1, h.peers.peers.value.size)
        assertEquals("新名字", h.peers.peers.value[0].name)
        assertEquals(token, h.peers.peers.value[0].token)
    }

    @Test
    fun pairingTimesOut() = runBlocking {
        h.receiver.pairTimeout = 50.milliseconds
        val body = Wire.encode(PairRequest("发起方", 2, Tokens.generate()))
        val response = Router.handle(request("POST", Router.pairPath, body = body), h.receiver)
        assertEquals(504, response.status)
        assertEquals("pair_timeout", error(response))
        // 超时后确认框也要收掉
        waitUntil { h.pairing.pending.value == null }
        assertTrue(h.peers.peers.value.isEmpty())
    }

    @Test
    fun malformedBodyIsBadRequest() = runBlocking {
        assertEquals(400, Router.handle(request("POST", Router.pairPath, body = "{".toByteArray()), h.receiver).status)
        val second = Router.handle(request("POST", Router.messagesPath, token = h.config.config.token, body = "[]".toByteArray()), h.receiver)
        assertEquals(400, second.status)
    }

    @Test
    fun unknownEndpointIsNotFound() = runBlocking {
        val response = Router.handle(request("DELETE", "/v1/everything", token = h.config.config.token), h.receiver)
        assertEquals(404, response.status)
        assertEquals("not_found", error(response))
    }

    @Test
    fun textMessageIsStoredAndReturnsReceipt() = runBlocking {
        h.registerPeer("100.64.1.1")
        val payload = TextPayload(newId(), "text", "hello", 1_733_300_000_000)
        val response = Router.handle(
            request("POST", Router.messagesPath, token = h.config.config.token, body = Wire.encode(payload)),
            h.receiver,
        )
        assertEquals(200, response.status)
        val stored = h.messages.received(payload.id)!!
        assertEquals(MessageDirection.RECEIVED, stored.direction)
        assertEquals("hello", stored.text)
        assertEquals(MessageState.DELIVERED, stored.state)
        assertEquals(stored.receipt, Wire.decode<Receipt>(response.body))
    }

    @Test
    fun textWithBrokenIdIsBadRequest() = runBlocking {
        h.registerPeer("100.64.1.1")
        for (payload in listOf(TextPayload("nope", "text", "x", 1), TextPayload(newId(), "file", "x", 1), TextPayload(newId(), "text", "", 1))) {
            val response = Router.handle(
                request("POST", Router.messagesPath, token = h.config.config.token, body = Wire.encode(payload)),
                h.receiver,
            )
            assertEquals(400, response.status)
        }
        assertTrue(h.messages.all.isEmpty())
    }

    @Test
    fun messageFromUnpairedDeviceIsRejected() = runBlocking {
        h.registerPeer("100.64.9.9")
        val payload = TextPayload(newId(), "text", "hello", 1)
        val response = Router.handle(
            request("POST", Router.messagesPath, token = h.config.config.token, body = Wire.encode(payload)),
            h.receiver,
        )
        assertEquals(401, response.status)
        assertTrue(h.messages.all.isEmpty())
    }

    @Test
    fun removedPeerResendingAnOldMessageGetsNothing() = runBlocking {
        val peer = h.registerPeer("100.64.1.1")
        val payload = TextPayload(newId(), "text", "曾经发过", 1)
        Router.handle(request("POST", Router.messagesPath, token = h.config.config.token, body = Wire.encode(payload)), h.receiver)
        h.peers.remove(peer.id)
        val response = Router.handle(
            request("POST", Router.messagesPath, token = h.config.config.token, body = Wire.encode(payload)),
            h.receiver,
        )
        assertEquals(401, response.status)
        assertEquals("unauthorized", error(response))
    }

    @Test
    fun duplicateMessageReturnsOriginalReceipt() = runBlocking {
        h.registerPeer("100.64.1.1")
        val payload = TextPayload(newId(), "text", "只此一份", 1)
        val body = Wire.encode(payload)
        val first = Router.handle(request("POST", Router.messagesPath, token = h.config.config.token, body = body), h.receiver)
        val second = Router.handle(request("POST", Router.messagesPath, token = h.config.config.token, body = body), h.receiver)
        assertTrue(first.body.contentEquals(second.body))
        assertEquals(1, h.messages.all.size)
    }

    @Test
    fun ownSentMessageIDDoesNotSwallowIncoming() = runBlocking {
        val peer = h.registerPeer("100.64.1.1")
        val payload = TextPayload(newId(), "text", "同一个 ID", 1)
        h.messages.append(
            Message(payload.id, peer.id, MessageDirection.SENT, MessageKind.TEXT, text = "本机发过的", createdAt = 1)
        )
        val response = Router.handle(
            request("POST", Router.messagesPath, token = h.config.config.token, body = Wire.encode(payload)),
            h.receiver,
        )
        assertEquals(200, response.status)
        assertEquals(listOf(MessageDirection.SENT, MessageDirection.RECEIVED), h.messages.all.map { it.direction })
    }

    @Test
    fun fileIsMovedIntoReceivedFolder() = runBlocking {
        h.registerPeer("100.64.1.1")
        val id = newId().lowercase()
        val meta = FileMeta(id, "file", "../坏 名字/照片.jpg", "image/jpeg", 5, 5)
        val temporary = File(h.paths.incomingDirectory, "upload.part")
        temporary.writeText("hello")
        val response = Router.handle(
            Request(
                "POST", Router.filesPath,
                mapOf("authorization" to "Bearer ${h.config.config.token}", "x-remotesync-meta" to meta.headerValue),
                upload = temporary, remoteAddress = "100.64.1.1",
            ),
            h.receiver,
        )
        assertEquals(200, response.status)
        val stored = h.messages.received(id)!!
        assertEquals(MessageKind.FILE, stored.kind)
        assertEquals("../坏 名字/照片.jpg", stored.fileName)
        assertEquals(5L, stored.fileSize)
        val saved = File(stored.filePath!!)
        assertEquals("照片.jpg", saved.name)
        assertEquals(id, saved.parentFile.name)
        assertFalse(temporary.exists())
        assertEquals("hello", saved.readText())
    }

    @Test
    fun receivedFileKeepsTheSenderModifiedTime() = runBlocking {
        h.registerPeer("100.64.1.1")
        val id = newId().lowercase()
        val meta = FileMeta(id, "file", "照片.jpg", "image/jpeg", 5, 5, modifiedAt = 1577934245000)
        val temporary = File(h.paths.incomingDirectory, "upload.part")
        temporary.writeText("hello")
        val response = Router.handle(
            Request(
                "POST", Router.filesPath,
                mapOf("authorization" to "Bearer ${h.config.config.token}", "x-remotesync-meta" to meta.headerValue),
                upload = temporary, remoteAddress = "100.64.1.1",
            ),
            h.receiver,
        )
        assertEquals(200, response.status)
        val stored = h.messages.received(id)!!
        assertEquals(1577934245000L, File(stored.filePath!!).lastModified())
    }

    @Test
    fun receivedFileWithoutModifiedTimeKeepsNow() = runBlocking {
        h.registerPeer("100.64.1.1")
        val id = newId().lowercase()
        val meta = FileMeta(id, "file", "照片.jpg", "image/jpeg", 5, 5)
        val temporary = File(h.paths.incomingDirectory, "upload.part")
        temporary.writeText("hello")
        val response = Router.handle(
            Request(
                "POST", Router.filesPath,
                mapOf("authorization" to "Bearer ${h.config.config.token}", "x-remotesync-meta" to meta.headerValue),
                upload = temporary, remoteAddress = "100.64.1.1",
            ),
            h.receiver,
        )
        assertEquals(200, response.status)
        val stored = h.messages.received(id)!!
        val age = System.currentTimeMillis() - File(stored.filePath!!).lastModified()
        assertTrue("修改时间离现在 $age 毫秒，应当是刚收完", age in 0..60_000)
    }

    @Test
    fun fileWithoutBodyIsRejected() = runBlocking {
        h.registerPeer("100.64.1.1")
        val response = Router.handle(request("POST", Router.filesPath, token = h.config.config.token), h.receiver)
        assertEquals(400, response.status)
    }
}

class PairingCoordinatorTest {
    private val request = PairRequest("A", 1, Tokens.generate())

    @Test
    fun resolveReleasesWaitingApprove() = runBlocking {
        val coordinator = PairingCoordinator { true }
        val decision = async { coordinator.approve(request, "100.64.1.1") }
        waitUntil { coordinator.pending.value != null }
        assertEquals(request, coordinator.pending.value?.request)
        assertEquals("100.64.1.1", coordinator.pending.value?.remoteAddress)
        coordinator.resolve(true)
        assertTrue(decision.await())
        assertNull(coordinator.pending.value)
    }

    @Test
    fun cancellationClearsPending() = runBlocking {
        val coordinator = PairingCoordinator { true }
        val decision = launch { coordinator.approve(request, "100.64.1.1") }
        waitUntil { coordinator.pending.value != null }
        decision.cancelAndJoin()
        waitUntil { coordinator.pending.value == null }
    }

    @Test
    fun secondConcurrentRequestIsBusy() = runBlocking {
        val coordinator = PairingCoordinator { true }
        val first = async { coordinator.approve(request, "100.64.1.1") }
        waitUntil { coordinator.pending.value != null }
        val second = runCatching { coordinator.approve(request, "100.64.1.2") }.exceptionOrNull()
        assertTrue(second.toString(), second is ProtocolError.Busy)
        coordinator.resolve(false)
        assertFalse(first.await())
    }

    @Test
    fun backgroundAppCannotAskTheUser() = runBlocking {
        var foreground = false
        val coordinator = PairingCoordinator { foreground }
        val refusal = runCatching { coordinator.approve(request, "100.64.1.1") }.exceptionOrNull()
        assertTrue(refusal.toString(), refusal is ProtocolError.NotInForeground)
        foreground = true
        val decision = async { coordinator.approve(request, "100.64.1.1") }
        waitUntil { coordinator.pending.value != null }
        coordinator.resolve(true)
        assertTrue(decision.await())
    }
}

class PeerStoreTest {
    private lateinit var directory: File

    @Before
    fun setUp() {
        directory = Files.createTempDirectory("remotesync-peers").toFile()
    }

    @After
    fun tearDown() {
        directory.deleteRecursively()
    }

    private val file: File
        get() = File(directory, "peers.json")

    @Test
    fun upsertMergesPeerKnownByIPAndByName() {
        val store = PeerStore(file)
        store.upsert(Peer(newId(), "第一次没查到域名", "100.64.1.1", 2, "a"))
        store.upsert(Peer(newId(), "第二次查到了", "pad.ts.net", 2, "b", addresses = listOf("100.64.1.1")))
        assertEquals(1, store.peers.value.size)
        assertEquals("第二次查到了", store.peers.value[0].name)
        assertEquals("pad.ts.net", store.peers.value[0].host)
        assertEquals("b", store.peerByAddress("100.64.1.1")?.token)
    }

    @Test
    fun corruptPeersFileIsSetAside() {
        file.writeText("[{oops")
        assertTrue(PeerStore(file).peers.value.isEmpty())
        assertEquals(1, directory.listFiles()!!.count { it.name.startsWith("peers.json.corrupt-") })
    }

    @Test
    fun survivesReload() {
        val stored = PeerStore(file).upsert(Peer(newId(), "平板", "100.64.1.1", 2, "a"))
        assertEquals(listOf(stored), PeerStore(file).peers.value)
    }
}
