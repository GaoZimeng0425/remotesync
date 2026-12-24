package dev.local.remotesync

import dev.local.remotelink.core.AccessToken
import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.InfoResponse
import dev.local.remotesync.data.LocalConfig
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.PairResponse
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.Receipt
import dev.local.remotesync.data.TextPayload
import dev.local.remotesync.data.NetworkLink
import dev.local.remotesync.data.TailscaleLink
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.ErrorResponse
import dev.local.remotesync.net.PeerClient
import dev.local.remotesync.net.Endpoint
import dev.local.remotesync.net.Sender
import dev.local.remotesync.net.SenderError
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.util.Base64
import java.util.Collections

/** 真实的 Ktor 服务端加真实的 HttpURLConnection 客户端，在回环上走全链路。与 Mac 端 IntegrationTests.swift 对应 */
class EndToEndTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    @After
    fun tearDown() {
        scope.cancel()
    }

    /** 这台机器连没连上各处不一样，用例里定死，说法才不随机器变 */
    /** 本机链路默认是连着的 Tailscale；要换就传 [link] */
    private fun senderOf(h: Harness, link: () -> NetworkLink = { TailscaleLink { connectedLinks } }) = Sender(
        h.peers, h.messages, h.paths, scope,
        ownToken = { h.config.config.token },
        link = link,
    )

    /** 本机没连上时失败原因要说本机，免得人跑去折腾对方 */
    @Test
    fun failureSaysSoWhenThisDeviceIsNotConnected() = runBlocking {
        val host = Harness("甲")
        try {
            val port = host.startServer().port!!
            // 乙报的端口上没人听
            val pairing = async { PeerClient.pair("127.0.0.1", port, LocalConfig("乙", 1, AccessToken.generate())) }
            waitUntil { host.pairing.pending.value != null }
            host.pairing.resolve(true)
            pairing.await()
            val peerB = host.peers.peers.value.first()

            senderOf(host) { TailscaleLink { disconnectedLinks } }.sendText("回信", peerB.id)
            val reply = host.messages.all.first { it.direction == MessageDirection.SENT }
            waitUntil { settled(host.messages, reply.id) }
            assertEquals("这台设备没有连上 Tailscale。请先打开 Tailscale 再重试", host.messages.sent(reply.id)!!.error)
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    @Test
    fun pairingThenTextThenFileOverLoopback() = runBlocking {
        val host = Harness("甲")
        try {
            val a = host.startServer()
            val port = a.port!!

            // 乙发起配对，甲的确认框弹出后用户点同意
            val configB = LocalConfig("乙", 1, AccessToken.generate())
            val pairing = async { PeerClient.pair("127.0.0.1", port, configB) }
            waitUntil { host.pairing.pending.value != null }
            assertEquals("乙", host.pairing.pending.value?.request?.deviceName)
            host.pairing.resolve(true)
            val accepted = pairing.await()
            assertEquals(PairResponse("甲", port, host.config.config.token), accepted)

            val clientB = PeerClient(Peer(newId(), "甲", "127.0.0.1", port, accepted.token), ownToken = configB.token)
            val text = TextPayload(newId(), "text", "来自乙的问候", 1)
            val receipt = clientB.sendText(text)
            val receivedText = host.messages.received(text.id)!!
            assertEquals(receipt, receivedText.receipt)
            assertEquals("来自乙的问候", receivedText.text)

            val fileURL = File(host.root, "年度 报告.pdf")
            val bytes = ByteArray(300_000) { (it * 31 and 0xff).toByte() }
            fileURL.writeBytes(bytes)
            val progress = Collections.synchronizedList(ArrayList<Long>())
            val meta = FileMeta(newId(), "file", "年度 报告.pdf", "application/pdf", bytes.size.toLong(), 1)
            clientB.sendFile(meta, fileURL, progress = { sent, _ -> progress.add(sent) })
            val received = host.messages.received(meta.id)!!
            assertEquals(MessageDirection.RECEIVED, received.direction)
            assertEquals(bytes.size.toLong(), received.fileSize)
            assertEquals("application/pdf", received.mimeType)
            assertTrue(bytes.contentEquals(File(received.filePath!!).readBytes()))
            val samples = progress.toList()
            assertEquals(bytes.size.toLong(), samples.last())
            assertTrue(samples.zipWithNext().all { (previous, current) -> previous <= current })

            // 甲 → 乙：甲按配对时记下的地址回信，乙没有在听，失败原因要能看懂
            val peerB = host.peers.peers.value.first()
            assertEquals(1, peerB.port)
            senderOf(host).sendText("回信", peerB.id)
            val reply = host.messages.all.first { it.direction == MessageDirection.SENT }
            waitUntil { settled(host.messages, reply.id) }
            assertEquals("无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线", host.messages.sent(reply.id)!!.error)
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    @Test
    fun bothSidesRunServersAndExchange() = runBlocking {
        val hostA = Harness("甲")
        val hostB = Harness("乙")
        try {
            val a = hostA.startServer()
            val b = hostB.startServer()
            // 乙那边的确认框由脚本替用户点同意
            hostB.receiver.pairApprover = ScriptedApprover(true)

            val accepted = PeerClient.pair("127.0.0.1", b.port!!, hostA.config.config)
            assertEquals(b.port, accepted.port)
            val peerB = hostA.peers.upsert(Peer(newId(), "乙", "127.0.0.1", b.port!!, accepted.token))
            assertEquals("甲", hostB.peers.peerByAddress("127.0.0.1")?.name)
            assertEquals(a.port!!, hostB.peers.peers.value[0].port)

            senderOf(hostA).sendText("你好乙", peerB.id)
            val question = hostA.messages.messages(peerB.id).last()
            waitUntil { settled(hostA.messages, question.id) }
            assertEquals(MessageState.DELIVERED, hostA.messages.sent(question.id)!!.state)
            assertEquals(listOf("你好乙"), hostB.messages.all.map { it.text })

            val peerA = hostB.peers.peers.value.first()
            senderOf(hostB).sendText("你好甲", peerA.id)
            waitUntil { hostA.messages.all.size == 2 }
            waitUntil { hostB.messages.all.filter { it.direction == MessageDirection.SENT }.all { settled(hostB.messages, it.id) } }
            assertEquals("你好甲", hostA.messages.all.last().text)
            assertEquals(MessageDirection.RECEIVED, hostA.messages.all.last().direction)
        } finally {
            hostA.stop()
            hostB.stop()
            hostA.cleanup()
            hostB.cleanup()
        }
    }

    /** 手填的是域名时，发起方只记下域名就认不出对方后来连过来的 IP，对方发来的一律 401 */
    @Test
    fun pairingByHostnameStillRecognizesThePeerLater() = runBlocking {
        val initiator = Harness("甲")
        val responder = Harness("乙")
        try {
            // 甲先起服务端：它向乙报的端口得是真的，乙才连得回来
            initiator.startServer()
            val b = responder.startServer()
            responder.receiver.pairApprover = ScriptedApprover(true)

            val stored = PeerClient.initiate("localhost", b.port!!, initiator.config.config, initiator.peers)
            assertEquals("localhost", stored.host)

            val peerA = responder.peers.peers.value.first()
            senderOf(responder).sendText("你好甲", peerA.id)
            val greeting = responder.messages.all.first { it.direction == MessageDirection.SENT }
            waitUntil { settled(responder.messages, greeting.id) }
            val reply = responder.messages.sent(greeting.id)!!
            assertEquals("对方发来的那条失败了：${reply.error}", MessageState.DELIVERED, reply.state)
            assertEquals(listOf("你好甲"), initiator.messages.all.map { it.text })
        } finally {
            initiator.stop()
            responder.stop()
            initiator.cleanup()
            responder.cleanup()
        }
    }

    @Test
    fun senderTrimsRecordsStatesAndExplainsRejection() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙")
        try {
            val a = host.startServer()
            host.receiver.pairApprover = ScriptedApprover(true)
            val accepted = PeerClient.pair("127.0.0.1", a.port!!, LocalConfig("乙", 1, AccessToken.generate()))

            val peerA = sideB.peers.upsert(Peer(newId(), "甲", "127.0.0.1", a.port!!, accepted.token))
            val senderB = senderOf(sideB)

            assertTrue(senderB.sendText("  带空白  ", peerA.id))
            val sent = sideB.messages.all.first()
            assertEquals("带空白", sent.text)
            assertEquals(MessageState.QUEUED, sent.state)
            waitUntil { settled(sideB.messages, sent.id) }
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(sent.id)!!.state)
            assertEquals(listOf("带空白"), host.messages.all.map { it.text })

            sideB.peers.update(peerA.copy(token = AccessToken.generate()))
            senderB.sendText("冒充", peerA.id)
            val rejected = sideB.messages.all.first { it.text == "冒充" }
            waitUntil { settled(sideB.messages, rejected.id) }
            assertEquals("配对已失效，请重新配对", sideB.messages.sent(rejected.id)!!.error)
            assertEquals(1, host.messages.all.size)

            assertThrows(SenderError.FolderUnsupported::class.java) {
                runBlocking { senderB.sendFile(sideB.root, "文件夹", "application/octet-stream", peerA.id) }
            }
            assertFalse(senderB.sendText("   \n ", peerA.id))
            assertThrows(SenderError.UnknownPeer::class.java) { runBlocking { senderB.sendText("给陌生人", newId()) } }
            assertEquals(2, sideB.messages.all.size)
        } finally {
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    @Test
    fun sendingAFileMovesItIntoTheOutgoingFolder() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙")
        try {
            val a = host.startServer()
            host.receiver.pairApprover = ScriptedApprover(true)
            val accepted = PeerClient.pair("127.0.0.1", a.port!!, LocalConfig("乙", 1, AccessToken.generate()))
            val peerA = sideB.peers.upsert(Peer(newId(), "甲", "127.0.0.1", a.port!!, accepted.token))

            // 与界面挑文件的流程一致：先拷成 UUID 名的暂存文件，原来的名字单独带着
            val picked = File(sideB.root, "pending/${newId()}").apply { parentFile.mkdirs(); writeBytes(byteArrayOf(1, 2, 3, 4, 5)) }
            val message = senderOf(sideB).sendFile(picked, "照片: 终版.jpg", "image/jpeg", peerA.id)
            assertFalse(picked.exists())
            assertEquals("照片: 终版.jpg", message.fileName)
            assertTrue(message.filePath!!.startsWith(sideB.paths.outgoingDirectory.path))
            waitUntil { settled(sideB.messages, message.id) }
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(message.id)!!.state)

            val received = host.messages.received(message.id)!!
            assertEquals("照片: 终版.jpg", received.fileName)
            assertEquals("image/jpeg", received.mimeType)
            assertTrue(received.isImage)
            assertTrue(byteArrayOf(1, 2, 3, 4, 5).contentEquals(File(received.filePath!!).readBytes()))
            assertEquals("照片_ 终版.jpg", File(received.filePath!!).name)

            // 原文件被删后再重发，原因要说「找不到文件」，不能报成连不上对方
            File(message.filePath!!).delete()
            File(sideB.paths.outgoingDirectory, message.id).deleteRecursively()
            sideB.messages.update(sideB.messages.sent(message.id)!!.copy(state = MessageState.FAILED, error = "旧原因"))
            senderOf(sideB).retry(message.id)
            waitUntil { sideB.messages.sent(message.id)!!.state == MessageState.FAILED }
            assertEquals("找不到要发送的文件，它可能已被移走或删除", sideB.messages.sent(message.id)!!.error)
        } finally {
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    /**
     * 发出去的请求带 X-RemoteSync-From，值是自己的令牌，Authorization 是对端的（SPEC §3.1）。
     * 对端记录挂在另一个地址上，来源是回环：只有这一头认得出，认出以后地址也跟着挪过来
     */
    @Test
    fun senderRequestsIdentifyThemselvesWithTheirOwnToken() = runBlocking {
        val host = Harness("甲")
        try {
            val a = host.startServer()
            val senderToken = "sender-token-0123456789-abcdefghij"
            val moved = host.peers.upsert(
                Peer(newId(), "乙", "100.64.1.1", 2, senderToken, addresses = listOf("100.64.1.1")),
            )
            val client = PeerClient(
                Peer(newId(), "甲", "127.0.0.1", a.port!!, host.config.config.token),
                ownToken = senderToken,
            )
            val text = TextPayload(newId(), "text", "带头的问候", 1)
            client.sendText(text)
            assertEquals("带头的问候", host.messages.received(text.id)!!.text)

            // 对端认出的是乙，地址换成了这次的来源，别名以外的身份不变
            val stored = host.peers.peer(moved.id)!!
            assertEquals("127.0.0.1", stored.host)
            assertEquals(listOf("127.0.0.1"), stored.addresses)
            assertEquals("乙", stored.name)
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    /** 配对那一下既不带 X-RemoteSync-From 也不带 Authorization：两个头都是配好对以后的请求才有的（SPEC §3.1） */
    @Test
    fun pairingCarriesNoSenderTokenHeader() = runBlocking {
        val peerServer = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).apply {
            soTimeout = 10_000
            receiveBufferSize = 1 shl 20
        }
        try {
            // 配对挂在别的线程上：accept 会阻塞测试线程，挂在本协程派发器上的 async 就没机会跑了
            val pairing = scope.async { PeerClient.pair("127.0.0.1", peerServer.localPort, LocalConfig("乙", 1, AccessToken.generate())) }
            peerServer.accept().use { connection ->
                connection.soTimeout = 10_000
                val head = StringBuilder()
                val input = connection.getInputStream()
                while (!head.endsWith("\r\n\r\n")) head.append(input.read().toChar())
                assertFalse("配对不该带 X-RemoteSync-From", head.contains("x-remotesync-from", ignoreCase = true))
                assertFalse("配对也不该带 Authorization", head.contains("authorization:", ignoreCase = true))
                assertTrue("配对请求头里要有 Content-Type：$head", head.contains("Content-Type:", ignoreCase = true))
                val reply = Wire.encode(PairResponse("甲", 1, AccessToken.generate()))
                val output = connection.getOutputStream()
                output.write(
                    ("HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ${reply.size}\r\n\r\n")
                        .toByteArray(Charsets.US_ASCII),
                )
                output.write(reply)
                output.flush()
            }
            assertEquals("甲", pairing.await().deviceName)
        } finally {
            peerServer.close()
        }
    }

    /** 请求头里带的是文件的原修改时间。假对端把头抓下来验，正文回一个能用的 Receipt 让发送走完 */
    @Test
    fun sendingAFileCarriesItsModifiedTimeInTheHeader() = runBlocking {
        val sideB = Harness("乙")
        // 接收缓冲放大一点，头和小文件一次写得出去
        val peerServer = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).apply {
            soTimeout = 10_000
            receiveBufferSize = 1 shl 20
        }
        try {
            val peer = sideB.peers.upsert(Peer(newId(), "抓头的对端", "127.0.0.1", peerServer.localPort, AccessToken.generate()))
            val picked = File(sideB.root, "pending/${newId()}").apply {
                parentFile.mkdirs()
                writeBytes(byteArrayOf(1, 2, 3))
            }
            assertTrue("这套文件系统不支持 setLastModified，用例量不了", picked.setLastModified(1577934245000))
            val message = senderOf(sideB).sendFile(picked, "旧照片.jpg", "image/jpeg", peer.id)

            peerServer.accept().use { connection ->
                connection.soTimeout = 10_000
                val head = StringBuilder()
                val input = connection.getInputStream()
                while (!head.endsWith("\r\n\r\n")) head.append(input.read().toChar())
                val meta = Wire.decode<FileMeta>(
                    Base64.getDecoder().decode(Regex("(?i)x-remotesync-meta: *([^\r\n]+)").find(head.toString())!!.groupValues[1].trim()),
                )
                assertEquals(1577934245000L, meta.modifiedAt)

                val receipt = Wire.encode(Receipt(message.id, 1))
                val output = connection.getOutputStream()
                output.write(
                    ("HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ${receipt.size}\r\n\r\n")
                        .toByteArray(Charsets.US_ASCII),
                )
                output.write(receipt)
                output.flush()
            }
            waitUntil { settled(sideB.messages, message.id) }
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(message.id)!!.state)
            // 发送的副本带着原时间，失败重发时头里还是它
            assertEquals(1577934245000L, File(requireNotNull(sideB.messages.sent(message.id)).filePath!!).lastModified())
        } finally {
            peerServer.close()
            sideB.cleanup()
        }
    }

    @Test
    fun purgingDeliveredCopiesKeepsWhatIsStillNeeded() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙")
        try {
            val a = host.startServer()
            host.receiver.pairApprover = ScriptedApprover(true)
            val accepted = PeerClient.pair("127.0.0.1", a.port!!, LocalConfig("乙", 1, AccessToken.generate()))
            val peerA = sideB.peers.upsert(Peer(newId(), "甲", "127.0.0.1", a.port!!, accepted.token))

            fun picked(size: Int): File = File(sideB.root, "pending/${newId()}").apply { parentFile.mkdirs(); writeBytes(ByteArray(size)) }
            val first = senderOf(sideB).sendFile(picked(5), "第一个.bin", "application/octet-stream", peerA.id)
            val second = senderOf(sideB).sendFile(picked(7), "第二个.bin", "application/octet-stream", peerA.id)
            waitUntil { settled(sideB.messages, first.id) && settled(sideB.messages, second.id) }
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(first.id)!!.state)
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(second.id)!!.state)

            // 还没送达的：FAILED 的消息和它的副本都要留着重试
            val failedId = newId()
            val failedDirectory = File(sideB.paths.outgoingDirectory, failedId)
            failedDirectory.mkdirs()
            val failedFile = File(failedDirectory, "没发出去.bin").apply { writeBytes(byteArrayOf(1, 2, 3)) }
            sideB.messages.append(
                Message(
                    failedId, peerA.id, MessageDirection.SENT, MessageKind.FILE,
                    fileName = "没发出去.bin", filePath = failedFile.path, mimeType = "application/octet-stream",
                    fileSize = 3, createdAt = 1, state = MessageState.FAILED,
                )
            )

            // 库里没有消息的孤儿目录，清理时也要删
            val orphanDirectory = File(sideB.paths.outgoingDirectory, newId())
            orphanDirectory.mkdirs()
            File(orphanDirectory, "孤儿.bin").writeBytes(byteArrayOf(1, 2, 3, 4))

            val result = senderOf(sideB).purgeDeliveredCopies()
            assertEquals(3, result.deleted)
            assertEquals(16L, result.bytes)
            assertTrue(failedFile.isFile)
            assertFalse(File(sideB.paths.outgoingDirectory, first.id).exists())
            assertFalse(File(sideB.paths.outgoingDirectory, second.id).exists())
            assertFalse(orphanDirectory.exists())
            assertEquals(listOf(failedId), sideB.paths.outgoingDirectory.listFiles()!!.map { it.name })
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(first.id)!!.state)
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(second.id)!!.state)

            val again = senderOf(sideB).purgeDeliveredCopies()
            assertEquals(0, again.deleted)
        } finally {
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    @Test
    fun retryResendsFailedMessage() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙")
        try {
            // 对端没上线时发一条，必然失败
            val peerA = sideB.peers.upsert(Peer(newId(), "甲", "127.0.0.1", 1, AccessToken.generate()))
            val senderB = senderOf(sideB)
            senderB.sendText("等等我", peerA.id)
            val failed = sideB.messages.all.first()
            waitUntil { settled(sideB.messages, failed.id) }
            assertEquals(MessageState.FAILED, sideB.messages.sent(failed.id)!!.state)

            host.receiver.pairApprover = ScriptedApprover(true)
            val a = host.startServer()
            val accepted = PeerClient.pair("127.0.0.1", a.port!!, LocalConfig("乙", 1, AccessToken.generate()))
            sideB.peers.update(peerA.copy(port = a.port!!, token = accepted.token))
            senderB.retry(failed.id)
            waitUntil { settled(sideB.messages, failed.id) }
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(failed.id)!!.state)
            assertEquals(listOf("等等我"), host.messages.all.map { it.text })
        } finally {
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    @Test
    fun interruptedMessagesAreRedeliveredAtLaunch() = runBlocking {
        val hostA = Harness("甲")
        val sideB = Harness("乙")
        try {
            val serverA = hostA.startServer()
            val portA = serverA.port!!
            hostA.receiver.pairApprover = ScriptedApprover(true)
            val accepted = PeerClient.pair("127.0.0.1", portA, LocalConfig("乙", 1, AccessToken.generate()))
            val peerA = sideB.peers.upsert(Peer(newId(), "甲", "127.0.0.1", portA, accepted.token))

            // 库里留着上次退出时的现场：两条没发完的、两条已有结果的、一条对端已被移除的
            fun queued(text: String, createdAt: Long, state: MessageState, peerId: String = peerA.id) = Message(
                newId(), peerId, MessageDirection.SENT, MessageKind.TEXT, text = text, createdAt = createdAt, state = state,
            )
            sideB.messages.append(queued("传到一半", 1, MessageState.SENDING))
            sideB.messages.append(queued("还没轮到", 2, MessageState.QUEUED))
            sideB.messages.append(queued("早发完了", 3, MessageState.DELIVERED))
            sideB.messages.append(
                Message(newId(), peerA.id, MessageDirection.SENT, MessageKind.TEXT, text = "早失败了", createdAt = 4, state = MessageState.FAILED, error = "旧原因")
            )
            val orphan = queued("对端没了", 5, MessageState.QUEUED, peerId = newId())
            sideB.messages.append(orphan)

            senderOf(sideB).requeueInterrupted()

            for (message in sideB.messages.messages(peerA.id).take(2)) {
                waitUntil { settled(sideB.messages, message.id) }
                assertEquals(MessageState.DELIVERED, sideB.messages.sent(message.id)!!.state)
            }
            waitUntil { settled(sideB.messages, orphan.id) }
            assertEquals("对端已被移除", sideB.messages.sent(orphan.id)!!.error)
            assertEquals(listOf("传到一半", "还没轮到"), hostA.messages.all.sortedBy { it.createdAt }.map { it.text })
            assertEquals(MessageState.DELIVERED, sideB.messages.all.first { it.text == "早发完了" }.state)
            assertEquals("旧原因", sideB.messages.all.first { it.text == "早失败了" }.error)
        } finally {
            hostA.stop()
            hostA.cleanup()
            sideB.cleanup()
        }
    }

    @Test
    fun rawHTTPRequestsSeeTheProtocol() = runBlocking {
        val host = Harness("甲")
        try {
            val a = host.startServer()
            val base = "http://127.0.0.1:${a.port}"
            val token = host.config.config.token
            // /v1/info 也要认对端：这台 Mac 配过对，来源是回环
            host.registerPeer("127.0.0.1")

            assertEquals(401, http("GET", "$base${Endpoint.INFO.path}").status)
            assertEquals("unauthorized", Wire.decode<ErrorResponse>(http("GET", "$base${Endpoint.INFO.path}").body).error)
            val ok = http("GET", "$base${Endpoint.INFO.path}", mapOf("Authorization" to "Bearer $token"))
            assertEquals(200, ok.status)
            assertEquals(Wire.contentType, ok.headers["content-type"])
            assertEquals(InfoResponse(deviceName = "甲", port = a.port!!), Wire.decode<InfoResponse>(ok.body))

            // 配对不带令牌也能到业务层：没有确认框时回 409
            host.receiver.pairApprover = null
            val pending = http(
                "POST", "$base${Endpoint.PAIR.path}", mapOf("Content-Type" to Wire.contentType),
                Wire.encode(PairRequest("乙", 1, AccessToken.generate())),
            )
            assertEquals(409, pending.status)
            assertEquals("not_in_foreground", Wire.decode<ErrorResponse>(pending.body).error)

            val missing = http("GET", "$base/nope", mapOf("Authorization" to "Bearer $token"))
            assertEquals(404, missing.status)
            assertEquals("not_found", Wire.decode<ErrorResponse>(missing.body).error)

            // 文字体超限：照收完再回 413
            val big = http(
                "POST", "$base${Endpoint.MESSAGES.path}", mapOf("Authorization" to "Bearer $token"),
                ByteArray(Endpoint.TEXT_LIMIT + 1) { 0x20 },
            )
            assertEquals(413, big.status)
            assertEquals(200, http("GET", "$base${Endpoint.INFO.path}", mapOf("Authorization" to "Bearer $token")).status)
            assertTrue(host.incomingFiles().isEmpty())
        } finally {
            host.stop()
            host.cleanup()
        }
    }
}
