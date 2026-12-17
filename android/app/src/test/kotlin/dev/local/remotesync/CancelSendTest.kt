package dev.local.remotesync

import dev.local.remotesync.data.LocalConfig
import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.SendFailure
import dev.local.remotesync.data.NetworkLink
import dev.local.remotesync.data.TailscaleLink
import dev.local.remotesync.data.Tokens
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.PeerClient
import dev.local.remotesync.net.Sender
import dev.local.remotesync.net.UploadHandle
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.coroutines.CoroutineContext
import kotlin.time.Duration.Companion.seconds

/** 回环上取消还在路上的文件：记录先删、传输后停，对面不留半截文件（SPEC §4.3） */
class CancelSendTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    @After
    fun tearDown() {
        scope.cancel()
    }

    /** 本机连没连上各处不一样，用例里定死，说法才不随机器变 */
    /** 本机链路默认是连着的 Tailscale；要换就传 [link] */
    private fun senderOf(h: Harness, link: () -> NetworkLink = { TailscaleLink { connectedLinks } }) = Sender(
        h.peers, h.messages, h.paths, scope,
        ownToken = { h.config.config.token },
        link = link,
    )

    /** 起好服务端、配对完成，返回对端 */
    private fun pairUp(host: Harness, sideB: Harness): Peer = runBlocking {
        val server = host.startServer()
        host.receiver.pairApprover = ScriptedApprover(true)
        val accepted = PeerClient.pair("127.0.0.1", server.port!!, LocalConfig("乙", 1, Tokens.generate()))
        sideB.peers.upsert(Peer(newId(), "甲", "127.0.0.1", server.port!!, accepted.token))
    }

    /** 一份挑进来的待发送文件，按兆写零。512MB 在回环上从第一次上报到传完实测最短 195 毫秒，取消链路 16 毫秒，赶在传完以前余量十二倍 */
    private fun picked(h: Harness, megabytes: Int): File {
        val file = File(h.root, "pending/${newId()}").apply { parentFile.mkdirs() }
        val chunk = ByteArray(1 shl 20)
        FileOutputStream(file).use { output -> repeat(megabytes) { output.write(chunk) } }
        return file
    }

    /** 入队就取消：deliver 被扣着没启动。发送的副本删不掉，放行以后它开头那一眼找不到记录，也就什么都不发 */
    @Test
    fun `取消排队中的文件，副本删不掉它也没有被发出去`() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙")
        val gated = GatedScope()
        var copy: File? = null
        try {
            val peerA = pairUp(host, sideB)
            val sender = Sender(sideB.peers, sideB.messages, sideB.paths, CoroutineScope(SupervisorJob() + gated), link = { TailscaleLink { connectedLinks } })
            val message = sender.sendFile(picked(sideB, 1), "排队就取消.bin", "application/octet-stream", peerA.id)
            copy = File(requireNotNull(message.filePath)).parentFile.also { it.setWritable(false, false) }
            sender.cancelSend(message)
            assertNull(sideB.messages.sent(message.id))

            gated.open()
            delay(1_000)

            assertTrue(requireNotNull(copy).exists())
            assertTrue(host.messages.all.isEmpty())
            assertTrue(host.paths.incomingDirectory.listFiles()?.isEmpty() == true)
            assertTrue(host.paths.receivedDirectory.listFiles()?.isEmpty() == true)
        } finally {
            gated.close()
            copy?.setWritable(true, true)
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    @Test
    fun `取消正在传的文件，记录和副本没了，对面什么都没有`() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙")
        try {
            val peerA = pairUp(host, sideB)
            val sender = senderOf(sideB)
            val message = sender.sendFile(picked(sideB, 512), "传到一半.bin", "application/octet-stream", peerA.id)
            waitUntil(what = "第一次上报进度") { sender.progress.value[message.id] != null }
            sender.cancelSend(message)
            waitUntil(what = "进度表里没有它") { sender.progress.value[message.id] == null }

            assertNull(sideB.messages.sent(message.id))
            assertFalse(File(sideB.paths.outgoingDirectory, message.id).exists())
            assertTrue(host.messages.all.isEmpty())
            waitUntil(what = "接收端清掉收了一半的文件") {
                host.paths.incomingDirectory.listFiles()?.isEmpty() == true &&
                    host.paths.receivedDirectory.listFiles()?.isEmpty() == true
            }
        } finally {
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    /** 取消完马上发下一条：发送这条路没有被取消的那一笔卡住 */
    @Test
    fun `取消以后还能接着发`() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙")
        try {
            val peerA = pairUp(host, sideB)
            val sender = senderOf(sideB)
            val message = sender.sendFile(picked(sideB, 512), "取消它.bin", "application/octet-stream", peerA.id)
            waitUntil(what = "第一次上报进度") { sender.progress.value[message.id] != null }
            sender.cancelSend(message)
            waitUntil(what = "进度表里没有它") { sender.progress.value[message.id] == null }

            assertTrue(sender.sendText("取消以后的第一条", peerA.id))
            val text = sideB.messages.all.first { it.text == "取消以后的第一条" }
            waitUntil(what = "文字送达") { settled(sideB.messages, text.id) }
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(text.id)!!.state)
            assertEquals(listOf("取消以后的第一条"), host.messages.all.map { it.text })
        } finally {
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    @Test
    fun `不是文件或者已经送达的，取消什么都不做`() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙")
        try {
            val peerA = pairUp(host, sideB)
            val sender = senderOf(sideB)

            assertTrue(sender.sendText("还在路上的文字", peerA.id))
            val text = sideB.messages.all.first { it.text == "还在路上的文字" }
            sender.cancelSend(text)
            waitUntil(what = "文字照旧送达") { settled(sideB.messages, text.id) }
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(text.id)!!.state)
            assertEquals(listOf("还在路上的文字"), host.messages.all.map { it.text })

            val message = sender.sendFile(picked(sideB, 1), "已经送达.bin", "application/octet-stream", peerA.id)
            waitUntil(what = "文件送达") { settled(sideB.messages, message.id) }
            sender.cancelSend(requireNotNull(sideB.messages.sent(message.id)))
            val delivered = requireNotNull(sideB.messages.sent(message.id))
            assertEquals(MessageState.DELIVERED, delivered.state)
            assertTrue(File(requireNotNull(delivered.filePath)).exists())
        } finally {
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    /** 记录删不掉时取消不做一半：异常抛出去，连接不断，上传照常跑完 */
    @Test
    fun `记录存不下来时取消抛出去，传输不停`() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙", RefusingArchive())
        try {
            val peerA = pairUp(host, sideB)
            val sender = senderOf(sideB)
            val message = sender.sendFile(picked(sideB, 512), "取消不掉.bin", "application/octet-stream", peerA.id)
            waitUntil(what = "第一次上报进度") { sender.progress.value[message.id] != null }

            val thrown = assertThrows(IOException::class.java) { runBlocking { sender.cancelSend(message) } }
            assertEquals("磁盘满了", thrown.message)
            assertNotNull(sideB.messages.sent(message.id))
            waitUntil(what = "上传照常跑完") { settled(sideB.messages, message.id) }
            assertEquals(MessageState.DELIVERED, sideB.messages.sent(message.id)!!.state)
            assertEquals(512L shl 20, requireNotNull(host.messages.received(message.id)).fileSize)
        } finally {
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    /** 菜单弹出来以后文件才传完：调用方手里那份还在路上，以库里的为准，取消什么都不做 */
    @Test
    fun `手里那份还在路上，库里已经送达，取消什么都不做`() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙")
        try {
            val peerA = pairUp(host, sideB)
            val sender = senderOf(sideB)
            val message = sender.sendFile(picked(sideB, 1), "刚传完.bin", "application/octet-stream", peerA.id)
            waitUntil(what = "文件送达") { settled(sideB.messages, message.id) }

            sender.cancelSend(message)

            val delivered = requireNotNull(sideB.messages.sent(message.id))
            assertEquals(MessageState.DELIVERED, delivered.state)
            assertTrue(File(requireNotNull(delivered.filePath)).exists())
            assertEquals(listOf("刚传完.bin"), host.messages.all.map { it.fileName })
        } finally {
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    /** 取消落在 deliver 查过记录以后、连上对方以前，而且发送的副本删不掉。这时还没有连接可断，上传只能靠写循环自己停下来 */
    @Test
    fun `副本删不掉、又赶在连上对方以前取消，文件也没有被发出去`() = runBlocking {
        val host = Harness("甲")
        val archive = PausingArchive()
        val sideB = Harness("乙", archive)
        var copy: File? = null
        try {
            val peerA = pairUp(host, sideB)
            val sender = senderOf(sideB)
            val message = sender.sendFile(picked(sideB, 1), "还没连上就取消.bin", "application/octet-stream", peerA.id)
            // 副本所在的目录不可写，取消发送时目录删不掉。用完要解开，不然临时目录清不掉
            copy = File(requireNotNull(message.filePath)).parentFile.also { it.setWritable(false, false) }
            assertTrue(archive.reached.await(5, TimeUnit.SECONDS))
            sender.cancelSend(message)
            assertTrue(requireNotNull(copy).exists())
            archive.letGo()
            delay(1_000)

            assertNull(sideB.messages.sent(message.id))
            assertTrue(host.messages.all.isEmpty())
            assertTrue(host.paths.incomingDirectory.listFiles()?.isEmpty() == true)
            assertTrue(host.paths.receivedDirectory.listFiles()?.isEmpty() == true)
        } finally {
            archive.letGo()
            copy?.setWritable(true, true)
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    /** 对方一个字节都不读，写阻塞在半路：取消要靠断连接把它松开，光靠写循环那一问问不到 */
    @Test
    fun `对方不读了，取消也把连接断掉`() = runBlocking {
        val sideB = Harness("乙")
        // 接收缓冲放大一点，第一块一定写得出去，进度才报得上来
        val silent = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).apply {
            soTimeout = 5_000
            receiveBufferSize = 1 shl 20
        }
        try {
            val peer = sideB.peers.upsert(Peer(newId(), "不读的对端", "127.0.0.1", silent.localPort, Tokens.generate()))
            val sender = senderOf(sideB)
            val message = sender.sendFile(picked(sideB, 8), "卡住的上传.bin", "application/octet-stream", peer.id)
            val stuck = silent.accept()
            try {
                stuck.soTimeout = 5_000
                val input = stuck.getInputStream()
                waitUntil(what = "进度报上来") { sender.progress.value[message.id] != null }
                // 缓冲填满，写卡住
                delay(500)
                sender.cancelSend(message)
                // 对方一个字节都还没读，写仍然卡着，这一格清掉说明上传已经停了
                waitUntil(what = "上传停下", timeout = 3.seconds) { sender.progress.value[message.id] == null }

                // 连接也断了：读到 EOF。关的时候还有没读的数据，对方发来的是重置，也算断开。一直不断就超时
                val closed = try {
                    input.readBytes()
                    true
                } catch (reset: SocketException) {
                    true
                }
                assertTrue(closed)
                assertNull(sideB.messages.sent(message.id))
            } finally {
                stuck.close()
            }
        } finally {
            silent.close()
            sideB.cleanup()
        }
    }

    /** 一开头就被要求取消的上传：一个字节都不发 */
    @Test
    fun `上传一开头就被取消，一个字节都没发出去`() = runBlocking {
        val host = Harness("甲")
        val sideB = Harness("乙")
        try {
            val peerA = pairUp(host, sideB)
            val file = picked(sideB, 1)
            val meta = FileMeta(newId(), "file", "没发出去.bin", "application/octet-stream", file.length(), 1)

            // 上传还没建起来就被人取消：把手记得住，写循环一块都没写就停
            val thrown = assertThrows(SendFailure.Unreachable::class.java) {
                runBlocking {
                    PeerClient(peerA, ownToken = sideB.config.config.token).sendFile(meta, file, handle = UploadHandle().apply { cancel() })
                }
            }

            assertEquals("上传已取消", thrown.cause.message)
            assertTrue(host.messages.all.isEmpty())
            assertTrue(host.paths.incomingDirectory.listFiles()?.isEmpty() == true)
            assertTrue(host.paths.receivedDirectory.listFiles()?.isNullOrEmpty() == true)
        } finally {
            host.stop()
            host.cleanup()
            sideB.cleanup()
        }
    }

    /** 记录删不下去时的替身，和 MessageRemovalTest 里的是同一个做法 */
    private class RefusingArchive : MemoryArchive() {
        override suspend fun remove(messages: List<Message>) {
            throw IOException("磁盘满了")
        }
    }

    /** 状态写成「发送中」就扣住不放的替身：这时 deliver 已经查过记录，连接还没建 */
    private class PausingArchive : MemoryArchive() {
        val reached = CountDownLatch(1)

        @Volatile
        private var go = false

        override suspend fun update(message: Message) {
            super.update(message)
            if (message.state == MessageState.SENDING && !go) {
                reached.countDown()
                while (!go) delay(10)
            }
        }

        fun letGo() {
            go = true
        }
    }

    /** 扣住不放的单线程调度器：排进去的协程等 open 了才跑，取消和 deliver 的先后才验得住 */
    private class GatedScope : CoroutineDispatcher() {
        private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "cancel-send-gate").apply { isDaemon = true } }
        private val gate = CountDownLatch(1)

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            worker.execute { gate.await(); block.run() }
        }

        fun open() = gate.countDown()

        fun close() {
            gate.countDown()
            worker.shutdownNow()
        }
    }
}
