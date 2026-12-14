package dev.local.remotesync.net

import dev.local.remotesync.data.AddressInput
import dev.local.remotesync.data.ErrorResponse
import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.InfoResponse
import dev.local.remotesync.data.LocalConfig
import dev.local.remotesync.data.NameLookup
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.PairResponse
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.Receipt
import dev.local.remotesync.data.SendFailure
import dev.local.remotesync.data.TextPayload
import dev.local.remotesync.data.Tokens
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.newId
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.HttpRetryException
import java.net.URL
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/** 向一个已配对的对端发请求的 HTTP 客户端。[ownToken] 是这台设备自己的令牌，发出去的请求靠它让对端认出我们（SPEC §3.1） */
class PeerClient(
    val peer: Peer,
    private val ownToken: String,
    /** 打招呼专用的短超时：取消救不了阻塞读，一轮要 5 秒上下结束只能让 socket 自己先断（SPEC §4.3） */
    private val connectTimeout: Duration = 15.seconds,
    private val readTimeout: Duration = requestTimeout,
) {
    suspend fun fetchInfo(): InfoResponse =
        exchange(open(peer.host, peer.port, "GET", Endpoint.INFO.path, requestTimeout), null).decode()

    suspend fun sendText(payload: TextPayload): Receipt {
        val bytes = Wire.encode(payload)
        val connection = open(peer.host, peer.port, "POST", Endpoint.MESSAGES.path, requestTimeout).apply {
            setRequestProperty("Content-Type", Wire.contentType)
            setFixedLengthStreamingMode(bytes.size)
        }
        return exchange(connection) { it.write(bytes) }.decode()
    }

    suspend fun sendFile(
        meta: FileMeta,
        file: File,
        progress: (sent: Long, total: Long) -> Unit = { _, _ -> },
        onConnect: (HttpURLConnection) -> Unit = {},
        cancelled: () -> Boolean = { false },
    ): Receipt {
        val connection = open(peer.host, peer.port, "POST", Endpoint.FILES.path, uploadTimeout).apply {
            setRequestProperty("Content-Type", "application/octet-stream")
            setRequestProperty(FileMeta.headerName, meta.headerValue)
            setFixedLengthStreamingMode(file.length())
        }
        // 连接在这里交出去，外面才断得掉正在传的那一份
        onConnect(connection)
        return exchange(connection) { output ->
            var sent = 0L
            val total = file.length().coerceAtLeast(1)
            file.inputStream().buffered(CHUNK).use { input ->
                val buffer = ByteArray(CHUNK)
                while (true) {
                    if (cancelled()) throw IOException("上传已取消")
                    val count = input.read(buffer)
                    if (count < 0) break
                    output.write(buffer, 0, count)
                    sent += count
                    progress(sent, total)
                }
            }
        }.decode()
    }

    private fun open(host: String, port: Int, method: String, path: String, timeout: Duration): HttpURLConnection {
        AddressInput.problem(host, port)?.let { throw SendFailure.Transport("地址「$host」或端口 $port 不合法，请检查后重试。") }
        val connection = URL("http://${Peer.bracketed(host)}:$port$path").openConnection() as HttpURLConnection
        connection.requestMethod = method
        connection.connectTimeout = connectTimeout.inWholeMilliseconds.toInt()
        connection.readTimeout = minOf(timeout, readTimeout).inWholeMilliseconds.toInt()
        // 对端地址不会跳转，跟着跳只会把令牌带给别人
        connection.instanceFollowRedirects = false
        connection.useCaches = false
        if (method == "POST") connection.doOutput = true
        if (peer.token.isNotEmpty()) connection.setRequestProperty("Authorization", "Bearer ${peer.token}")
        // 配对没有这一头，其余的都带；对端按它认出这台设备（SPEC §3.1）
        if (ownToken.isNotEmpty()) connection.setRequestProperty("X-RemoteSync-From", ownToken)
        return connection
    }

    companion object {
        private const val CHUNK = 256 * 1024

        /** 两次收到数据之间的最长等待 */
        private val requestTimeout = 30.seconds
        private val uploadTimeout = 60.seconds

        /** 向对方发起配对：把自己的名称、端口、令牌交过去，对方同意后回它的 */
        suspend fun pair(host: String, port: Int, announcing: LocalConfig): PairResponse {
            val trimmed = host.trim()
            AddressInput.problem(trimmed, port)?.let {
                throw SendFailure.Transport("地址「$trimmed」或端口 $port 不合法，请检查后重试。")
            }
            val bytes = Wire.encode(PairRequest(announcing.deviceName, announcing.port, announcing.token))
            val connection = URL("http://${Peer.bracketed(trimmed)}:$port${Endpoint.PAIR.path}").openConnection() as HttpURLConnection
            connection.requestMethod = "POST"
            connection.doOutput = true
            connection.connectTimeout = 15.seconds.inWholeMilliseconds.toInt()
            // 对方最多让用户想 60 秒，再多留一点余量
            connection.readTimeout = 75.seconds.inWholeMilliseconds.toInt()
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.setRequestProperty("Content-Type", Wire.contentType)
            connection.setFixedLengthStreamingMode(bytes.size)
            return exchange(connection) { it.write(bytes) }.decode()
        }

        /** 发起配对。对方同意后这边存下对端，返回存下的那条。回的端口或令牌不完整时抛 IncompleteReply，不入库 */
        suspend fun initiate(host: String, port: Int, announcing: LocalConfig, peers: PeerStore): Peer = withContext(Dispatchers.IO) {
            val trimmed = host.trim()
            val response = pair(trimmed, port, announcing)
            if (response.port !in 1..65_535 || !Tokens.looksValid(response.token)) throw SendFailure.IncompleteReply()
            // 解析不了就照旧只记域名：对方那边已经存下了这边，这边不能因为查不到地址就不存
            val addresses = runCatching { NameLookup.addresses(trimmed) }.getOrDefault(emptyList())
            peers.upsert(Peer(newId(), response.deviceName, trimmed, response.port, response.token, addresses = addresses))
        }
    }
}

private class Reply(val status: Int, val body: ByteArray) {
    inline fun <reified T> decode(): T {
        if (status !in 200..299) {
            val error = runCatching { Wire.decode<ErrorResponse>(body) }.getOrNull()
            throw SendFailure.Rejected(status, error?.error, error?.message)
        }
        return try {
            Wire.decode<T>(body)
        } catch (unrecognized: SerializationException) {
            throw SendFailure.Transport("对方返回的内容无法识别")
        }
    }
}

private suspend fun exchange(connection: HttpURLConnection, write: ((OutputStream) -> Unit)?): Reply = withContext(Dispatchers.IO) {
    try {
        if (write != null) connection.outputStream.use(write)
        val status = connection.responseCode
        val stream = if (status in 200..299) connection.inputStream else connection.errorStream ?: connection.inputStream
        Reply(status, stream.use { it.readBytes() })
    } catch (rejected: HttpRetryException) {
        // 流式请求收到 401 时 JDK 直接抛这个异常，不给读响应体。直连 Tailscale 对端，只有 401 一种可能
        throw SendFailure.Rejected(401, "unauthorized", null)
    } catch (broken: IOException) {
        throw SendFailure.Unreachable(broken)
    } finally {
        connection.disconnect()
    }
}
