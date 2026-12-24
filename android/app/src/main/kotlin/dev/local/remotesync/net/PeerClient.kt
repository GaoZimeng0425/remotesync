package dev.local.remotesync.net

import dev.local.remotesync.data.AddressInput
import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.InfoResponse
import dev.local.remotesync.data.LocalConfig
import dev.local.remotesync.data.NameLookup
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.PairResponse
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerAddresses
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.Receipt
import dev.local.remotesync.data.SendFailure
import dev.local.remotesync.data.TextPayload
import dev.local.remotesync.data.Tokens
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.candidates
import dev.local.remotesync.data.newId
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/**
 * 向一个已配对的对端发请求（SPEC §3.2）。连接怎么发是 HTTPClient 的事，走哪个地址问 PeerRoutes，这里只管每个端点的消息，
 * 和把连接层的拒绝与异常翻成 RemoteSync 自己的失败。
 * [ownToken] 是这台设备自己的令牌，发出去的请求靠它让对端认出我们（SPEC §3.1）
 */
class PeerClient(
    val peer: Peer,
    private val ownToken: String,
    /** 挑地址和它记着的事几台对端共用一份 */
    private val routes: PeerRoutes = PeerRoutes(),
    /** 打招呼专用的短超时：取消救不了阻塞读，一轮要按时结束只能让 socket 自己先断（SPEC §4.3） */
    private val connectTimeout: Duration = 15.seconds,
    private val readTimeout: Duration = HTTPClient.requestTimeout,
) {
    /** 对方的 /v1/info，和走的是它的哪个地址 */
    class Answer(val info: InfoResponse, val host: String)

    private fun client(host: String) = HTTPClient(
        host,
        peer.port,
        headers = {
            buildMap {
                if (peer.token.isNotEmpty()) put("Authorization", "Bearer ${peer.token}")
                // 配对没有这一头，其余的都带；对端按它认出这台设备（SPEC §3.1）
                if (ownToken.isNotEmpty()) put("X-RemoteSync-From", ownToken)
                val own = routes.ownAddresses()
                if (own.isNotEmpty()) put("X-RemoteSync-Addresses", own.joinToString(","))
            }
        },
        connectTimeout = connectTimeout,
        readTimeout = readTimeout,
    )

    /** 挑一个地址，把 [request] 交给连着它的客户端 */
    private suspend fun <T> reach(request: suspend (client: HTTPClient, host: String) -> T): T {
        val hosts = peer.candidates
        val host = translated(hosts.first(), peer.port) { routes.host(hosts, peer.port) }
        return try {
            translated(host, peer.port) { request(client(host), host) }.also { routes.remember(host, hosts, peer.port) }
        } catch (broken: Exception) {
            routes.forget(hosts, peer.port)
            throw broken
        }
    }

    suspend fun fetchInfo(): InfoResponse = probe().info

    suspend fun probe(): Answer = reach { client, host -> Answer(client.json("GET", Endpoint.INFO.path), host) }

    suspend fun sendText(payload: TextPayload): Receipt {
        val bytes = Wire.encode(payload)
        return reach { client, _ -> client.json("POST", Endpoint.MESSAGES.path, bytes, Wire.contentType) }
    }

    suspend fun sendFile(
        meta: FileMeta,
        file: File,
        progress: (sent: Long, total: Long) -> Unit = { _, _ -> },
        handle: UploadHandle? = null,
    ): Receipt = reach { client, _ ->
        val reply = client.upload(
            Endpoint.FILES.path,
            file,
            "application/octet-stream",
            headers = mapOf(FileMeta.headerName to meta.headerValue),
            progress = progress,
            handle = handle,
        )
        HTTPClient.decode<Receipt>(reply.status, reply.body)
    }

    companion object {
        /** 向对方发起配对：把自己的名称、端口、令牌和全部地址交过去，对方同意后回它的 */
        suspend fun pair(host: String, port: Int, announcing: LocalConfig, ownAddresses: List<String> = emptyList()): PairResponse {
            val trimmed = host.trim()
            val bytes = Wire.encode(PairRequest(announcing.deviceName, announcing.port, announcing.token, ownAddresses))
            // 对方最多让用户想 60 秒，再多留一点余量
            val client = HTTPClient(trimmed, port, readTimeout = 75.seconds)
            return translated(trimmed, port) {
                val reply = client.call("POST", Endpoint.PAIR.path, bytes, Wire.contentType, timeout = 75.seconds)
                HTTPClient.decode<PairResponse>(reply.status, reply.body)
            }
        }

        /**
         * 发起配对。对方同意后这边存下对端，返回存下的那条。回的端口或令牌不完整时抛 IncompleteReply，不入库。
         * [others] 是配对码里带的全部地址：先问再选，只向选中的那个发起配对（SPEC §3.6）
         */
        suspend fun initiate(
            host: String,
            port: Int,
            announcing: LocalConfig,
            peers: PeerStore,
            others: List<String> = emptyList(),
            routes: PeerRoutes = PeerRoutes(),
        ): Peer = withContext(Dispatchers.IO) {
            val candidates = PeerAddresses.candidates(host, others)
            val chosen = if (candidates.size == 1) host.trim() else translated(host, port) { routes.host(candidates, port) }
            val response = pair(chosen, port, announcing, routes.ownAddresses())
            if (response.port !in 1..65_535 || !Tokens.looksValid(response.token)) throw SendFailure.IncompleteReply()
            // 解析不了就照旧只记域名：对方那边已经存下了这边，这边不能因为查不到地址就不存
            val known = runCatching { NameLookup.addresses(chosen) }.getOrDefault(emptyList())
            val addresses = (known + PeerAddresses.accepted(others + response.addresses)).distinct()
            peers.upsert(Peer(newId(), response.deviceName, chosen, response.port, response.token, addresses = addresses))
        }
    }
}

/**
 * 地址先过输入那一关，不合法规格的请求根本不发。连接层只说得出「被拒了」，连不上它照原样抛，
 * 都在这里翻成 RemoteSync 自己的失败。2xx 的正文解不开也照原样抛，和 Mac 一样
 */
private suspend fun <T> translated(host: String, port: Int, request: suspend () -> T): T {
    AddressInput.problem(host, port)?.let { throw SendFailure.Transport("地址「$host」或端口 $port 不合法，请检查后重试。") }
    return try {
        request()
    } catch (rejected: HTTPClient.Rejected) {
        throw SendFailure.Rejected(rejected.status, rejected.code, rejected.message)
    } catch (broken: IOException) {
        throw SendFailure.Unreachable(broken)
    }
}
