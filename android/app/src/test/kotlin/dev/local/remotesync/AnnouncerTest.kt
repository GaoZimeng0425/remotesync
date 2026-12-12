package dev.local.remotesync

import dev.local.remotesync.data.InfoResponse
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.Announcer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files

/** 打招呼（SPEC §4.3）：每台对端发一次 /v1/info，一台连不上不影响别的，也不抛 */
class AnnouncerTest {
    @Test
    fun `向每台对端各发一次 info，连不上的那台不带崩别的`() = runBlocking {
        val listening = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).apply { soTimeout = 10_000 }
        val gone = ServerSocket(0).use { it.localPort }
        val directory = Files.createTempDirectory("remotesync-announce-").toFile()
        try {
            val peers = PeerStore(File(directory, "peers.json"))
            // 两台对端要有不同的地址和令牌，不然 upsert 按同一台设备合并，就只剩一台了
            peers.upsert(Peer(newId(), "在听的", "127.0.0.1", listening.localPort, "remote-token-0123456789-abcdefgh"))
            peers.upsert(Peer(newId(), "不在的", "::1", gone, "offline-token-0123456789-ghijklmn"))
            val announcer = Announcer(peers, ownToken = { "own-token-0123456789-abcdefghijklmno" })

            // accept 要在别的线程上：阻塞住 runBlocking 的循环，announce 里的子协程就发不出连接了
            val head = async(Dispatchers.IO) {
                listening.accept().use { connection ->
                    connection.soTimeout = 10_000
                    val request = StringBuilder()
                    val input = connection.getInputStream()
                    while (!request.endsWith("\r\n\r\n")) request.append(input.read().toChar())
                    val reply = Wire.encode(InfoResponse(deviceName = "对端", port = 1))
                    val output = connection.getOutputStream()
                    output.write(
                        ("HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ${reply.size}\r\n\r\n")
                            .toByteArray(Charsets.US_ASCII),
                    )
                    output.write(reply)
                    output.flush()
                    request.toString()
                }
            }
            // 不抛就是过；不在的那台被拒掉以后 announce 照样返回
            announcer.announce()

            val request = head.await()
            assertTrue("请求行应是 GET /v1/info：$request", request.startsWith("GET /v1/info"))
            assertTrue("带着自己的令牌：$request", request.contains("x-remotesync-from: own-token", ignoreCase = true))
            assertTrue("带着对端的令牌：$request", request.contains("authorization: bearer remote-token", ignoreCase = true))
        } finally {
            listening.close()
            directory.deleteRecursively()
        }
    }

    @Test
    fun `一台对端都没有的时候什么都不发生`() = runBlocking {
        val directory = Files.createTempDirectory("remotesync-announce-").toFile()
        try {
            Announcer(PeerStore(File(directory, "peers.json")), ownToken = { "own" }).announce()
            assertTrue(true)
        } finally {
            directory.deleteRecursively()
        }
    }

    /** 两台都收下连接但不回话：一轮的时长就是 5 秒超时，并行的话不会按台数叠成 10 秒（SPEC §4.3） */
    @Test
    fun `一轮里各对端并行，两台都连不上时一轮不超过 7 秒`() = runBlocking {
        val silent1 = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).apply { soTimeout = 10_000 }
        val silent2 = ServerSocket(0, 1, InetAddress.getByName("::1")).apply { soTimeout = 10_000 }
        val directory = Files.createTempDirectory("remotesync-announce-").toFile()
        try {
            val peers = PeerStore(File(directory, "peers.json"))
            peers.upsert(Peer(newId(), "甲", "127.0.0.1", silent1.localPort, "token-one-0123456789-abcdefg"))
            peers.upsert(Peer(newId(), "乙", "::1", silent2.localPort, "token-two-0123456789-abcdefgh"))
            val announcer = Announcer(peers, ownToken = { "own-token-0123456789-abcdefghijklmno" })

            val startedAt = System.nanoTime()
            announcer.announce()
            val elapsed = (System.nanoTime() - startedAt) / 1_000_000
            assertTrue("一轮用了 $elapsed 毫秒，并行不该超过 7 秒", elapsed < 7_000)

            // 两台都发到了：两边的队列里各有一条连接
            silent1.accept().use { }
            silent2.accept().use { }
        } finally {
            silent1.close()
            silent2.close()
            directory.deleteRecursively()
        }
    }
}
