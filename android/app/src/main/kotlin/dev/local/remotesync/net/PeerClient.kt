package dev.local.remotesync.net

import dev.local.remotesync.data.AddressInput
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
import java.net.HttpURLConnection
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/**
 * 向一个已配对的对端发请求（SPEC §3.2）。连接怎么发是 HTTPClient 的事，这里只管每个端点的消息，
 * 和把连接层的拒绝与异常翻成 RemoteSync 自己的失败。
 * [ownToken] 是这台设备自己的令牌，发出去的请求靠它让对端认出我们（SPEC §3.1）
 */
class PeerClient(
    val peer: Peer,
    private val ownToken: String,
    /** 打招呼专用的短超时：取消救不了阻塞读，一轮要 5 秒上下结束只能让 socket 自己先断（SPEC §4.3） */
    connectTimeout: Duration = 15.seconds,
    readTimeout: Duration = HTTPClient.requestTimeout,
) {
    private val client = HTTPClient(
        peer.host,
        peer.port,
        headers = {
            buildMap {
                if (peer.token.isNotEmpty()) put("Authorization", "Bearer ${peer.token}")
                // 配对没有这一头，其余的都带；对端按它认出这台设备（SPEC §3.1）
                if (ownToken.isNotEmpty()) put("X-RemoteSync-From", ownToken)
            }
        },
        connectTimeout = connectTimeout,
        readTimeout = readTimeout,
    )

    suspend fun fetchInfo(): InfoResponse = translated { client.json("GET", Endpoint.INFO.path) }

    suspend fun sendText(payload: TextPayload): Receipt {
        val bytes = Wire.encode(payload)
        return translated { client.json("POST", Endpoint.MESSAGES.path, bytes, Wire.contentType) }
    }

    suspend fun sendFile(
        meta: FileMeta,
        file: File,
        progress: (sent: Long, total: Long) -> Unit = { _, _ -> },
        onConnect: (HttpURLConnection) -> Unit = {},
        cancelled: () -> Boolean = { false },
    ): Receipt = translated {
        val reply = client.upload(
            Endpoint.FILES.path,
            file,
            "application/octet-stream",
            headers = mapOf(FileMeta.headerName to meta.headerValue),
            timeout = HTTPClient.uploadTimeout,
            progress = progress,
            cancelled = cancelled,
            onConnect = onConnect,
        )
        HTTPClient.decode<Receipt>(reply.status, reply.body)
    }

    private suspend fun <T> translated(request: suspend () -> T): T = translated(peer.host, peer.port, request)

    companion object {
        /** 向对方发起配对：把自己的名称、端口、令牌交过去，对方同意后回它的 */
        suspend fun pair(host: String, port: Int, announcing: LocalConfig): PairResponse {
            val trimmed = host.trim()
            val bytes = Wire.encode(PairRequest(announcing.deviceName, announcing.port, announcing.token))
            // 对方最多让用户想 60 秒，再多留一点余量
            val client = HTTPClient(trimmed, port, readTimeout = 75.seconds)
            return translated(trimmed, port) {
                val reply = client.call("POST", Endpoint.PAIR.path, bytes, Wire.contentType, timeout = 75.seconds)
                HTTPClient.decode<PairResponse>(reply.status, reply.body)
            }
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

/**
 * 地址先过输入那一关，不合法规格的请求根本不发。连接层只说得出「被拒了」，
 * 连不上、解不开内容这类它照原样抛，都在这里翻成 RemoteSync 自己的失败
 */
private suspend fun <T> translated(host: String, port: Int, request: suspend () -> T): T {
    AddressInput.problem(host, port)?.let { throw SendFailure.Transport("地址「$host」或端口 $port 不合法，请检查后重试。") }
    return try {
        request()
    } catch (rejected: HTTPClient.Rejected) {
        throw SendFailure.Rejected(rejected.status, rejected.code, rejected.message)
    } catch (unrecognized: SerializationException) {
        throw SendFailure.Transport("对方返回的内容无法识别")
    } catch (broken: IOException) {
        throw SendFailure.Unreachable(broken)
    }
}
