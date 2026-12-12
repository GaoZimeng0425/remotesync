package dev.local.remotesync.net

import dev.local.remotesync.data.AppPaths
import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.LocalConfigSource
import dev.local.remotesync.data.NetPolicy
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.newId
import io.ktor.http.ContentType
import io.ktor.http.HttpStatusCode
import io.ktor.server.application.ApplicationCall
import io.ktor.server.application.ApplicationCallPipeline
import io.ktor.server.application.call
import io.ktor.server.application.serverConfig
import io.ktor.server.cio.CIO
import io.ktor.server.cio.CIOApplicationEngine
import io.ktor.server.engine.EmbeddedServer
import io.ktor.server.engine.EngineConnectorBuilder
import io.ktor.server.request.httpMethod
import io.ktor.server.request.path
import io.ktor.server.request.receiveChannel
import io.ktor.server.response.respondBytes
import io.ktor.utils.io.ByteReadChannel
import io.ktor.utils.io.cancel
import io.ktor.utils.io.readBuffer
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.io.Buffer
import kotlinx.io.readByteArray
import kotlinx.io.transferFrom
import java.io.File
import java.io.IOException
import java.net.BindException
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

sealed interface ServerState {
    data object Stopped : ServerState
    data class Running(val port: Int) : ServerState
    data class Failed(val message: String) : ServerState

    val label: String
        get() = when (this) {
            ServerState.Stopped -> "未在接收"
            is ServerState.Running -> "接收中 · 端口 $port"
            is ServerState.Failed -> "接收失败：$message"
        }
}

/**
 * Ktor CIO 接收服务端。准入和文件上传的令牌校验在请求头阶段完成，没过的请求一个字节都不落盘。
 * 请求体边到边写进临时文件，大文件不占内存。
 */
class ReceiveServer(
    private val config: LocalConfigSource,
    private val receiver: Receiver,
    private val paths: AppPaths,
    private val maxFileBytes: Long = 100L shl 30,
    private val idleTimeout: Duration = 60.seconds,
    private val discardLimit: Long = 16L shl 20,
    /** 没有请求在进行时连接最多留多久。停发的上传要等到这个时间点才真正断开 */
    private val connectionIdle: Duration = 30.seconds,
    /** 本机此刻的连接方式。生产里每次都读 SettingsStore，换了设置立刻生效，接收服务不用重启（SPEC §3.1） */
    private val mode: () -> ConnectionMode = { ConnectionMode.Tailscale },
    /** 准入的判词。回环来源一律放行，单测把它换成一律拒绝，才走得到 403 那条路 */
    private val admits: (String) -> Boolean = { NetPolicy.isAllowed(it, mode()) },
) {
    private val lock = Mutex()
    private var engine: EmbeddedServer<CIOApplicationEngine, CIOApplicationEngine.Configuration>? = null
    private val _state = MutableStateFlow<ServerState>(ServerState.Stopped)
    val state: StateFlow<ServerState> = _state.asStateFlow()

    val port: Int?
        get() = (state.value as? ServerState.Running)?.port

    /** 监听失败不抛，写进 [state] 给界面看 */
    suspend fun start() = lock.withLock {
        if (engine != null) return@withLock
        val port = config.config.port
        val server = runCatching { bind(port) }.recoverCatching { first ->
            // 只有「这台设备不支持双栈」才值得退回只收 IPv4；端口冲突、没权限直接报给用户
            if (isPortInUse(first) || isPermissionDenied(first)) throw first
            bind(port, dualStack = false)
        }.getOrElse { failure ->
            _state.value = ServerState.Failed(describe(failure, port))
            return@withLock
        }
        engine = server
        _state.value = ServerState.Running(server.engine.resolvedConnectors().first().port)
    }

    suspend fun stop() = lock.withLock {
        engine?.stopSuspend(gracePeriodMillis = 300, timeoutMillis = 1_000)
        engine = null
        _state.value = ServerState.Stopped
    }

    private fun bind(port: Int, dualStack: Boolean = true): EmbeddedServer<CIOApplicationEngine, CIOApplicationEngine.Configuration> {
        val environment = serverConfig {
            module {
                intercept(ApplicationCallPipeline.Call) { call.serve() }
            }
        }
        return EmbeddedServer(environment, CIO) {
            connectors += EngineConnectorBuilder().apply {
                host = if (dualStack) "::" else "0.0.0.0"
                this.port = port
            }
            connectionIdleTimeoutSeconds = connectionIdle.inWholeSeconds.toInt()
        }.start(wait = false)
    }

    private suspend fun ApplicationCall.serve() {
        val method = request.httpMethod.value
        val path = request.path()
        val probe = Request(method, path, headers(), remoteAddress = request.local.remoteAddress)
        val isUpload = method == "POST" && path == Router.filesPath
        val isSmallBody = method == "POST" && (path == Router.pairPath || path == Router.messagesPath)

        val body = request.receiveChannel()
        // 来源不在准入网段：回 403 就完。剩下的请求体不能交给引擎丢，它丢起来没有上限
        if (!admits(probe.remoteAddress ?: "")) {
            respond(Response.error(ProtocolError.ForbiddenNetwork(mode())))
            discardLeftovers(body)
            return
        }
        // 文件上传在请求头阶段验令牌：不过就回 401，请求体照收但丢弃，一个字节都不落盘
        if (isUpload && !receiver.authorize(probe.bearerToken ?: "")) {
            respond(Response.error(ProtocolError.Unauthorized))
            discardLeftovers(body)
            return
        }

        var temporary: File? = null
        val response = try {
            val request: Request? = if (isUpload || isSmallBody) {
                when (val result = if (isUpload) saveUpload(body, probe.headers["content-length"]?.toLongOrNull()) else readSmall(body)) {
                    is BodyResult.Upload -> {
                        temporary = result.file
                        Request(method, path, probe.headers, upload = result.file, remoteAddress = probe.remoteAddress)
                    }
                    is BodyResult.Bytes -> Request(method, path, probe.headers, body = result.bytes, remoteAddress = probe.remoteAddress)
                    BodyResult.Unwritable -> {
                        respond(Response.error(ProtocolError.InternalError("保存上传文件失败")))
                        discardLeftovers(body)
                        return
                    }
                    BodyResult.TooLarge -> null
                    // 不回的话 Ktor 会补一个 404，对方会以为是路径错了
                    BodyResult.Stalled -> {
                        respond(Response(408, emptyMap(), ByteArray(0)))
                        return
                    }
                    BodyResult.Broken -> return
                }
            } else {
                probe
            }
            if (request == null) Response.error(ProtocolError.TooLarge) else Router.handle(request, receiver, mode = mode())
        } finally {
            // 接收方正常收尾会自己把文件挪走；没挪走的（被拒、出错）在这里清掉
            temporary?.delete()
        }
        respond(response)
        discardLeftovers(body)
    }

    private sealed interface BodyResult {
        data class Upload(val file: File) : BodyResult
        data class Bytes(val bytes: ByteArray) : BodyResult
        data object TooLarge : BodyResult
        /** 磁盘写不进去 */
        data object Unwritable : BodyResult
        /** 这么久没来过字节。请求体已经取消 */
        data object Stalled : BodyResult

        /** 对方断开了，不用回 */
        data object Broken : BodyResult
    }

    private suspend fun saveUpload(body: ByteReadChannel, expectedLength: Long?): BodyResult {
        val temporary = File(paths.incomingDirectory, "${newId()}.part")
        var keep = false
        var received = 0L
        try {
            temporary.outputStream().buffered(CHUNK).use { output ->
                when (consume(body, maxFileBytes) { chunk ->
                        received += chunk.size
                        output.write(chunk.readByteArray())
                    }) {
                    Outcome.COMPLETE -> Unit
                    Outcome.TOO_LARGE -> return BodyResult.TooLarge
                    Outcome.STALLED -> return BodyResult.Stalled
                    Outcome.BROKEN -> return BodyResult.Broken
                }
            }
            // 对方中途挂断时 Ktor 给的是干净的收尾，要自己数一遍才不会把半截文件当完整的收下（SPEC §3.4）
            if (expectedLength != null && received != expectedLength) return BodyResult.Broken
            keep = true
            return BodyResult.Upload(temporary)
        } catch (unwritable: IOException) {
            body.cancel()
            return BodyResult.Unwritable
        } finally {
            if (!keep) temporary.delete()
        }
    }

    private suspend fun readSmall(body: ByteReadChannel): BodyResult {
        val collected = Buffer()
        return when (consume(body, Router.textLimit.toLong()) { chunk -> collected.transferFrom(chunk) }) {
            Outcome.COMPLETE -> BodyResult.Bytes(collected.readByteArray())
            Outcome.TOO_LARGE -> BodyResult.TooLarge
            Outcome.STALLED -> BodyResult.Stalled
            Outcome.BROKEN -> BodyResult.Broken
        }
    }

    /** 被拒请求剩下的请求体：引擎收尾时会无条件读完丢弃，这里先设个上限，超过就把连接断掉 */
    private suspend fun discardLeftovers(body: ByteReadChannel) {
        if (body.isClosedForRead) return
        if (consume(body, discardLimit) {} != Outcome.COMPLETE) body.cancel()
    }

    private enum class Outcome { COMPLETE, TOO_LARGE, STALLED, BROKEN }

    /** 逐块消费请求体。每两块之间最多等 idleTimeout，超过 limit 就停 */
    private suspend fun consume(body: ByteReadChannel, limit: Long, sink: (Buffer) -> Unit): Outcome {
        var total = 0L
        while (true) {
            val chunk = try {
                withTimeoutOrNull(idleTimeout) { body.readBuffer(CHUNK) }
            } catch (closed: IOException) {
                body.cancel()
                return Outcome.BROKEN
            } ?: run {
                // 这么久没来过字节：断开连接，不让它一直占着
                body.cancel()
                return Outcome.STALLED
            }
            if (chunk.size == 0L) return if (body.closedCause == null) Outcome.COMPLETE else Outcome.BROKEN
            if (total + chunk.size > limit) return Outcome.TOO_LARGE
            total += chunk.size
            sink(chunk)
        }
    }

    private suspend fun ApplicationCall.respond(response: Response) {
        respondBytes(response.body, jsonType, HttpStatusCode.fromValue(response.status))
    }

    private fun ApplicationCall.headers(): Map<String, String> {
        val result = HashMap<String, String>()
        request.headers.forEach { name, values ->
            values.firstOrNull()?.let { result.putIfAbsent(name.lowercase(), it) }
        }
        return result
    }

    private fun describe(failure: Throwable, port: Int): String = when {
        isPortInUse(failure) -> "端口 $port 已被其他程序占用，请在设置里换一个端口。"
        isPermissionDenied(failure) -> "没有权限使用端口 $port，请换一个大于 1024 的端口。"
        else -> "无法开始接收：${failure.message ?: failure.javaClass.simpleName}"
    }

    private fun isPortInUse(failure: Throwable): Boolean =
        failure.chain().any { it is BindException && (it.message ?: "").contains("in use", ignoreCase = true) }

    private fun isPermissionDenied(failure: Throwable): Boolean =
        failure.chain().any { (it.message ?: "").contains("permission denied", ignoreCase = true) }

    private fun Throwable.chain(): Sequence<Throwable> = generateSequence(this) { it.cause }.take(8)

    companion object {
        private const val CHUNK = 64 * 1024
        private val jsonType = ContentType.parse(Wire.contentType)
    }
}
