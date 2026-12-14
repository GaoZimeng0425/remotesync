package dev.local.remotesync

import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.TextPayload
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.Endpoint
import dev.local.remotesync.net.ServerState
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.IOException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds

/** 接收端的加固：被拒的请求不落盘，断掉或卡死的上传不留临时文件。与 Mac 端 HardeningTests.swift 对应 */
class UploadHardeningTest {
    private fun uploadHeaders(token: String?, byteCount: Int): Map<String, String> {
        val meta = FileMeta(newId(), "file", "大文件.bin", "application/octet-stream", byteCount.toLong(), 1)
        return buildMap {
            if (token != null) put("Authorization", "Bearer $token")
            put(FileMeta.headerName, meta.headerValue)
        }
    }

    private fun upload(port: Int, token: String?, byteCount: Int) =
        http("POST", "http://127.0.0.1:$port${Endpoint.FILES.path}", uploadHeaders(token, byteCount), ByteArray(byteCount) { 0x41 })

    @Test
    fun unauthorizedUploadNeverTouchesDisk() = runBlocking {
        val host = Harness("甲")
        try {
            val server = host.startServer()
            host.registerPeer("127.0.0.1")
            for (token in listOf(null, "wrong-token")) {
                assertEquals(401, upload(server.port!!, token, 1 shl 20).status)
            }
            assertTrue(host.incomingFiles().isEmpty())
            assertTrue(host.messages.all.isEmpty())
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    @Test
    fun fileOverTheLimitIsRejectedWithoutLeftovers() = runBlocking {
        val host = Harness("甲")
        try {
            val server = host.startServer(maxFileBytes = 1 shl 10)
            host.registerPeer("127.0.0.1")
            assertEquals(413, upload(server.port!!, host.config.config.token, 4 shl 10).status)
            assertTrue(host.incomingFiles().isEmpty())
            assertTrue(host.paths.receivedDirectory.listFiles().isNullOrEmpty())
            assertTrue(host.messages.all.isEmpty())
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    @Test
    fun droppedUploadLeavesNoTemporaryFile() = runBlocking {
        val host = Harness("甲")
        try {
            val server = host.startServer()
            host.registerPeer("127.0.0.1")
            val connection = RawConnection(server.port!!)
            connection.send(uploadHead(host.config.config.token, 1_000_000) + "a".repeat(1_000))
            waitUntil { host.incomingFiles().size == 1 }
            connection.close()
            waitUntil { host.incomingFiles().isEmpty() }
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    /** 对方只关写端时引擎把请求体算作收完，要靠数字节才认得出半截文件（SPEC §3.4） */
    @Test
    fun halfUploadClosedGracefullyLeavesNoRecord() = runBlocking {
        val host = Harness("甲")
        try {
            val server = host.startServer()
            host.registerPeer("127.0.0.1")
            val connection = RawConnection(server.port!!)
            connection.send(uploadHead(host.config.config.token, 1_000_000) + "a".repeat(1_000))
            waitUntil { host.incomingFiles().size == 1 }
            connection.closeWrite()
            waitUntil { host.incomingFiles().isEmpty() }
            assertTrue(host.messages.all.isEmpty())
            assertTrue(host.paths.receivedDirectory.listFiles().isNullOrEmpty())
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    /** 守住 closeWrite 的含义：关的只是写端，对方的响应还读得到。不然上一条量的是硬断开 */
    @Test
    fun closingTheWriteSideKeepsTheReadSideUsable() = runBlocking {
        val host = Harness("甲")
        try {
            val server = host.startServer()
            host.registerPeer("127.0.0.1")
            val connection = RawConnection(server.port!!)
            connection.send(uploadHead(host.config.config.token, 1_000) + "a".repeat(1_000))
            waitUntil { host.messages.all.size == 1 }
            connection.closeWrite()
            assertTrue(String(connection.readToEnd(), Charsets.US_ASCII).startsWith("HTTP/1.1 200"))
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    @Test
    fun stalledUploadIsClosedAfterTheIdleTimeout() = runBlocking {
        val host = Harness("甲")
        try {
            val server = host.startServer(idleTimeout = 300.milliseconds, connectionIdle = 1.seconds)
            host.registerPeer("127.0.0.1")
            val connection = RawConnection(server.port!!)
            connection.send(uploadHead(host.config.config.token, 1_000_000) + "a".repeat(1_000))
            waitUntil { host.incomingFiles().size == 1 }
            // 跨过第一个定时窗口后继续传：看门狗要重新计时，停下来的那次才查得出
            delay(450)
            connection.send("b".repeat(1_000))
            waitUntil { host.incomingFiles().isEmpty() }
            // 对方不再发了，服务端回 408 然后关连接；不关的话 readToEnd 会超时
            val leftover = connection.readToEnd()
            assertTrue(String(leftover, Charsets.US_ASCII).startsWith("HTTP/1.1 408"))
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    @Test
    fun oversizedRejectedBodyIsDiscardedUpToTheLimitThenClosed() = runBlocking {
        val host = Harness("甲")
        try {
            val server = host.startServer(discardLimit = 1 shl 10, connectionIdle = 1.seconds)
            val connection = RawConnection(server.port!!)
            // 对方关连接后剩下的字节发不出去也无所谓
            runCatching { connection.send(uploadHead("wrong-token", 2 shl 20) + "a".repeat(2 shl 20)) }
            val leftover = try {
                connection.readToEnd()
            } catch (reset: SocketException) {
                // 对方带着没读完的数据关连接时内核发的是 RST，这边读到的不是流结束而是连接被重置
                ByteArray(0)
            } catch (timeout: SocketTimeoutException) {
                fail("超过丢弃上限之后没有断开连接")
                ByteArray(0)
            }
            // 断开可能先于响应送达，送达了就必须是 401
            if (leftover.isNotEmpty()) assertTrue(String(leftover, Charsets.US_ASCII).startsWith("HTTP/1.1 401"))
            assertTrue(host.incomingFiles().isEmpty())
            assertTrue(host.messages.all.isEmpty())
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    /**
     * 来源不在准入网段（判词换成一律拒绝来演练）、请求体没超 discardLimit：回 403，请求体也收完，连接留着。
     * 请求体比两端的内核缓冲区大得多，对方不读就发不完。状态码在这条里查，下一条里断开可能先于响应送达
     */
    @Test
    fun forbiddenBodyWithinTheLimitIsDrainedAndAnswered() = runBlocking {
        val host = Harness("甲")
        try {
            val server = host.startServer(discardLimit = 32 shl 20, admission = { nobody })
            val total = 24 shl 20
            val connection = RawConnection(server.port!!)
            connection.send(uploadHead(host.config.config.token, total))
            // 对方既不读也不断开的话，写会一直卡在内核缓冲区上。到点替它关掉，用例才结束得了
            val stalled = AtomicBoolean(false)
            val watchdog = Thread { runCatching { Thread.sleep(10_000); stalled.set(true); connection.close() } }.apply { isDaemon = true }
            watchdog.start()
            val chunk = ByteArray(256 shl 10) { 0x41 }
            var accepted = 0
            try {
                while (accepted < total) {
                    connection.send(chunk)
                    accepted += chunk.size
                }
            } catch (closed: IOException) {
                fail("请求体只有 $total 字节，没超上限，对方${if (stalled.get()) "一直不读，被看门狗关掉之前" else ""}在收到 $accepted 字节以后就断了")
            }
            watchdog.interrupt()
            assertTrue(connection.readResponse().startsWith("HTTP/1.1 403"))
            assertTrue(host.incomingFiles().isEmpty())
            assertTrue(host.messages.all.isEmpty())
        } finally {
            host.stop()
        }
    }

    /** 来源不在准入网段（判词换成一律拒绝来演练）：回 403 之后，请求体同样最多照收 discardLimit 就断开 */
    @Test
    fun forbiddenOversizedBodyIsDiscardedUpToTheLimitThenClosed() = runBlocking {
        val host = Harness("甲")
        try {
            val server = host.startServer(discardLimit = 1 shl 10, admission = { nobody })
            val total = 128L shl 20
            val connection = RawConnection(server.port!!)
            connection.send(uploadHead(host.config.config.token, total.toInt()))
            // 对方不再收了以后，写会一直卡在内核缓冲区上。到点替它关掉，才数得出对方一共收了多少
            val timedOut = AtomicBoolean(false)
            val watchdog = Thread { runCatching { Thread.sleep(10_000); timedOut.set(true); connection.close() } }.apply { isDaemon = true }
            watchdog.start()
            val chunk = ByteArray(256 shl 10) { 0x41 }
            var accepted = 0L
            try {
                while (accepted < total) {
                    val count = minOf(chunk.size, (total - accepted).toInt())
                    connection.send(chunk, count = count)
                    accepted += count
                }
            } catch (closed: IOException) {
                // 对方关了连接
            }
            watchdog.interrupt()
            // 断开之前卡在两端内核缓冲区里的也算写成功了，最多几十 MiB；全收下的话是 total
            assertTrue("403 之后照收了 $accepted 字节", accepted in 1L shl 10 until (32L shl 20))
            assertFalse("对方停止照收之后没有断开连接，是看门狗替它关的", timedOut.get())
            val leftover = try {
                connection.readToEnd()
            } catch (reset: SocketException) {
                ByteArray(0)
            } catch (timeout: SocketTimeoutException) {
                fail("停止照收之后没有断开连接")
                ByteArray(0)
            }
            // 断开可能先于响应送达，送达了就必须是 403
            if (leftover.isNotEmpty()) assertTrue(String(leftover, Charsets.US_ASCII).startsWith("HTTP/1.1 403"))
            assertTrue(host.incomingFiles().isEmpty())
            assertTrue(host.messages.all.isEmpty())
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    /** Android 的 HTTP 客户端会复用连接：传完文件后，下一个带请求体的请求还走这条连接 */
    @Test
    fun connectionStaysUsableAfterAnUpload() = runBlocking {
        val host = Harness("甲")
        try {
            val server = host.startServer()
            host.registerPeer("127.0.0.1")
            val token = host.config.config.token
            RawConnection(server.port!!).use { connection ->
                val upload = ByteArray(64) { 0x41 }
                connection.send(uploadHead(token, upload.size))
                connection.send(upload)
                assertTrue(connection.readResponse().startsWith("HTTP/1.1 200"))

                val body = Wire.encode(TextPayload(newId(), "text", "传完文件接着发", 1))
                val head = listOf(
                    "POST ${Endpoint.MESSAGES.path} HTTP/1.1",
                    "Host: localhost",
                    "Content-Type: ${Wire.contentType}",
                    "Content-Length: ${body.size}",
                    "Authorization: Bearer $token",
                ).joinToString("\r\n") + "\r\n\r\n"
                connection.send(head)
                connection.send(body)
                assertTrue(connection.readResponse().startsWith("HTTP/1.1 200"))
            }
            waitUntil { host.messages.all.size == 2 }
            assertEquals(listOf("传一半.bin", "传完文件接着发"), host.messages.all.map { it.fileName ?: it.text })
        } finally {
            host.stop()
            host.cleanup()
        }
    }

    @Test
    fun portAlreadyInUseIsReportedNotThrown() = runBlocking {
        val first = Harness("甲")
        val second = Harness("乙")
        try {
            val taken = first.startServer()
            val blocked = second.startServer(port = taken.port!!)
            val state = blocked.state.value as? ServerState.Failed
            assertEquals("端口 ${taken.port} 已被其他程序占用，请在设置里换一个端口。", state?.message)
            assertNull(blocked.port)
        } finally {
            first.stop()
            second.stop()
            first.cleanup()
            second.cleanup()
        }
    }
}
