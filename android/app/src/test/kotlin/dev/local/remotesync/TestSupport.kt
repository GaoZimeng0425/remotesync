package dev.local.remotesync

import dev.local.remotelink.core.AccessToken
import dev.local.remotelink.core.LocalInterface
import dev.local.remotelink.core.LocalInterfaces
import dev.local.remotelink.core.NetAddress
import dev.local.remotesync.data.Admission
import dev.local.remotesync.data.AppPaths
import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.LocalConfig
import dev.local.remotesync.data.LocalConfigSource
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageArchive
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.NetworkLink
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.anyLink
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.PairApprover
import dev.local.remotesync.net.PairingCoordinator
import dev.local.remotesync.net.ReceiveServer
import dev.local.remotesync.net.Receiver
import dev.local.remotesync.net.Endpoint
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import java.io.Closeable
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.HttpRetryException
import java.net.Socket
import java.net.URL
import java.nio.file.Files
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

class TimeoutError(message: String = "等了太久条件还没满足") : IOException(message)

/** 一律不放行的网。单测用它才走得到 403 那条路 */
val nobody: Admission = object : Admission {
    override fun admits(address: String) = false
    override val rejection = ProtocolError.ForbiddenNetwork("测试：一律不放行")
}

/** 本机既连着 Tailscale，也在一个局域网里。只关心「连着」的用例拿它当链路 */
val connectedLink = NetworkLink {
    val entries = listOf("tun0" to "100.64.1.8", "wlan0" to "192.168.58.204")
    LocalInterfaces(entries.map { (name, address) -> LocalInterface(name, checkNotNull(NetAddress.parse(address))) }, "wlan0")
}

/** 哪种网都没连 */
val disconnectedLink = NetworkLink { LocalInterfaces(emptyList(), null) }

/** 与 SQLite 版语义一致：同一个 id 只留一条 */
open class MemoryArchive : MessageArchive {
    private val counter = MutableStateFlow(0L)
    override val changes: StateFlow<Long> = counter.asStateFlow()
    private var rows = mutableListOf<Message>()

    val all: List<Message>
        get() = synchronized(rows) { rows.toList() }

    override suspend fun append(message: Message): Boolean = synchronized(rows) {
        if (rows.any { it.id == message.id && it.direction == message.direction }) return false
        rows.add(message)
        counter.value++
        true
    }

    override suspend fun update(message: Message) = synchronized(rows) {
        val index = rows.indexOfFirst { it.id == message.id }
        if (index >= 0) {
            rows[index] = message
            counter.value++
        }
    }

    override suspend fun find(id: String, direction: MessageDirection): Message? = synchronized(rows) {
        rows.firstOrNull { it.id == id && it.direction == direction }
    }

    override suspend fun messages(peerId: String): List<Message> =
        all.filter { it.peerId == peerId }.sortedWith { a, b -> Message.precedes(a, b) }

    override suspend fun latestForEachPeer(): Map<String, Message> =
        all.groupBy { it.peerId }.mapValues { (_, list) -> list.last() }

    override suspend fun inState(state: MessageState): List<Message> = all.filter { it.state == state }

    override suspend fun remove(messages: List<Message>) {
        synchronized(rows) {
            if (rows.removeAll { target -> messages.any { it.id == target.id && it.direction == target.direction } }) {
                counter.value++
            }
        }
    }

    override fun watch(peerId: String): Flow<List<Message>> = changes.map { messages(peerId) }.distinctUntilChanged()
}

class FakeConfig(deviceName: String = "接收方", port: Int = LocalConfig.DEFAULT_PORT) : LocalConfigSource {
    override var config = LocalConfig(deviceName, port, AccessToken.generate())
}

/** 一个接收方：隔离的数据目录、真实的业务逻辑，需要时再起真实的 Ktor 服务端 */
class Harness(deviceName: String = "接收方", messages: MemoryArchive = MemoryArchive()) {
    val root: File = Files.createTempDirectory("remotesync-test-").toFile()
    val paths = AppPaths(File(root, "data")).also { it.prepare() }
    val config = FakeConfig(deviceName)
    val peers = PeerStore(paths.peersFile)
    val messages = messages
    val pairing = PairingCoordinator { true }
    val receiver = Receiver(config, peers, messages, paths).apply { pairApprover = pairing }
    private var server: ReceiveServer? = null

    fun registerPeer(host: String, token: String = PEER_TOKEN): Peer =
        peers.upsert(Peer(id = newId(), name = "对端", host = host, port = LocalConfig.DEFAULT_PORT, token = token))

    /** 起在随机端口上，并把配置里的端口改成实际端口 */
    suspend fun startServer(
        maxFileBytes: Long = 100L shl 30,
        idleTimeout: Duration = 60.seconds,
        discardLimit: Long = 16L shl 20,
        connectionIdle: Duration = 30.seconds,
        port: Int = 0,
        admission: () -> Admission = { anyLink },
    ): ReceiveServer {
        // 端口默认传 0 由系统分配，免得和真实实例抢默认端口
        config.config = config.config.copy(port = port)
        val started = ReceiveServer({ config.config.port }, receiver.routes, paths.incomingDirectory, maxFileBytes, idleTimeout, discardLimit, connectionIdle, admission)
        started.start()
        started.port?.let { config.config = config.config.copy(port = it) }
        server = started
        return started
    }

    suspend fun stop() {
        server?.stop()
        server = null
    }

    fun incomingFiles(): List<String> = paths.incomingDirectory.listFiles()?.map { it.name } ?: emptyList()

    fun cleanup() {
        root.deleteRecursively()
    }

    companion object {
        const val PEER_TOKEN = "peer-token-0123456789-abcdefghij"
    }
}

/** 不用固定 sleep，快且稳 */
suspend fun waitUntil(what: String = "条件", timeout: Duration = 15.seconds, condition: suspend () -> Boolean) {
    val deadline = System.nanoTime() + timeout.inWholeNanoseconds
    while (!condition()) {
        if (System.nanoTime() > deadline) throw TimeoutError("等了太久：$what")
        delay(10)
    }
}

class ScriptedApprover(private val decision: Boolean) : PairApprover {
    override suspend fun approve(request: PairRequest, remoteAddress: String, known: Peer?) = decision
}

class RecordingApprover(private val decision: Boolean) : PairApprover {
    val calls = java.util.Collections.synchronizedList(ArrayList<Triple<PairRequest, String, Peer?>>())

    override suspend fun approve(request: PairRequest, remoteAddress: String, known: Peer?): Boolean {
        calls.add(Triple(request, remoteAddress, known))
        return decision
    }
}

class HttpReply(val status: Int, val headers: Map<String, String>, val body: ByteArray)

fun http(method: String, url: String, headers: Map<String, String> = emptyMap(), body: ByteArray? = null): HttpReply {
    val connection = URL(url).openConnection() as HttpURLConnection
    connection.requestMethod = method
    connection.connectTimeout = 5_000
    connection.readTimeout = 15_000
    headers.forEach { (name, value) -> connection.setRequestProperty(name, value) }
    if (body != null) {
        connection.doOutput = true
        connection.setFixedLengthStreamingMode(body.size)
    }
    return try {
        if (body != null) connection.outputStream.use { it.write(body) }
        val status = connection.responseCode
        val stream = if (status in 200..299) connection.inputStream else connection.errorStream ?: connection.inputStream
        val bytes = stream.use { it.readBytes() }
        val lowered = connection.headerFields.filterKeys { it != null }
            .mapKeys { it.key.lowercase() }
            .mapValues { it.value.first() }
        HttpReply(status, lowered, bytes)
    } catch (rejected: HttpRetryException) {
        // JDK 的 HttpURLConnection 在流式请求收到 401 时不给读响应体
        HttpReply(401, emptyMap(), ByteArray(0))
    } finally {
        connection.disconnect()
    }
}

/** 只发一半请求、或者读对方关连接前留下的字节，HttpURLConnection 做不了这些 */
class RawConnection(port: Int) : Closeable {
    private val socket = Socket("127.0.0.1", port).apply { soTimeout = 5_000 }

    fun send(text: String) = send(text.toByteArray(Charsets.UTF_8))

    fun send(bytes: ByteArray, offset: Int = 0, count: Int = bytes.size) {
        socket.getOutputStream().write(bytes, offset, count)
    }

    /** 只关写端，对方读完手上的字节看到的是正常的 EOF */
    fun closeWrite() = socket.shutdownOutput()

    /** 读到对方关连接为止；对方一直不关就抛 SocketTimeoutException */
    fun readToEnd(): ByteArray = socket.getInputStream().use { it.readBytes() }

    /** 长连接上按条读：读完响应头，再按 Content-Length 读够正文 */
    fun readResponse(): String {
        val input = socket.getInputStream()
        val head = StringBuilder()
        while (!head.endsWith("\r\n\r\n")) head.append(input.read().toChar())
        val length = Regex("(?i)\r\ncontent-length: *(\\d+)").find(head)?.groupValues?.get(1)?.toInt()
        checkNotNull(length) { "响应没带 Content-Length，按条读不了：$head" }
        val body = ByteArray(length)
        DataInputStream(input).readFully(body)
        return head.toString() + String(body, Charsets.UTF_8)
    }

    override fun close() = socket.close()
}

fun uploadHead(token: String, byteCount: Int): String {
    val meta = FileMeta(newId(), "file", "传一半.bin", "application/octet-stream", byteCount.toLong(), 1)
    val lines = listOf(
        "POST ${Endpoint.FILES.path} HTTP/1.1",
        "Host: localhost",
        "Content-Length: $byteCount",
        "Authorization: Bearer $token",
        "${FileMeta.headerName}: ${meta.headerValue}",
    )
    return lines.joinToString("\r\n") + "\r\n\r\n"
}

suspend fun MessageArchive.sent(id: String): Message? = find(id, MessageDirection.SENT)

suspend fun MessageArchive.received(id: String): Message? = find(id, MessageDirection.RECEIVED)

suspend fun settled(archive: MessageArchive, id: String): Boolean = when (archive.find(id, MessageDirection.SENT)?.state) {
    MessageState.DELIVERED, MessageState.FAILED -> true
    else -> false
}
