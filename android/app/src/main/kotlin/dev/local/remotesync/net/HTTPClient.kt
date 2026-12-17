package dev.local.remotesync.net

import dev.local.remotesync.data.ErrorResponse
import dev.local.remotesync.data.Wire
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.HttpRetryException
import java.net.URL
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/**
 * 通用的 HTTP 客户端（SPEC §4）：带着对方的地址和每个请求都要带的头，发 JSON、收发原始字节、上传文件。
 * 它只认线上的错误信封，不认识 RemoteSync 的消息。和 Mac 的 HTTPClient.swift 是同一组能力。
 *
 * 主机名和端口合不合法它判不了：JDK 的 URL 带空格的主机名也照拼，要由调用方先验
 */
class HTTPClient(
    private val host: String,
    private val port: Int,
    /** 每个请求都带的头。每次发请求时现读，令牌换了立刻跟上 */
    private val headers: () -> Map<String, String> = { emptyMap() },
    /** 建立连接最多等多久 */
    private val connectTimeout: Duration = 15.seconds,
    /** 两次收到数据之间的最长等待。单个请求要的再久也压到这里 */
    private val readTimeout: Duration = requestTimeout,
) {
    /** 对方的一发应答 */
    class Reply(val status: Int, val body: ByteArray)

    /** 对方回的不是 2xx。正文解得出错误信封时带着错误码和那句话，解不出只有状态码 */
    data class Rejected(val status: Int, val code: String?, override val message: String?) : Exception("HTTP $status")

    fun url(path: String): URL = URL("http://${bracketed(host)}:$port$path")

    /** 发一个请求，2xx 的正文解成 T。不是 2xx 抛 Rejected；
     * 连不上、超时这类 IOException 和解不开内容的 SerializationException 照原样抛，说法由调用方给 */
    suspend inline fun <reified T> json(
        method: String,
        path: String,
        body: ByteArray? = null,
        contentType: String? = null,
        timeout: Duration = requestTimeout,
    ): T {
        val reply = call(method, path, body, contentType, emptyMap(), timeout)
        return decode(reply.status, reply.body)
    }

    /** 发一个请求，读回原始的应答，是不是 2xx 都原样给 */
    suspend fun call(
        method: String,
        path: String,
        body: ByteArray? = null,
        contentType: String? = null,
        headers: Map<String, String> = emptyMap(),
        timeout: Duration = requestTimeout,
    ): Reply {
        val connection = open(method, path, timeout, headers)
        val write: ((OutputStream) -> Unit)? = body?.let { bytes -> { output -> output.write(bytes) } }
        if (body != null) {
            if (contentType != null) connection.setRequestProperty("Content-Type", contentType)
            connection.setFixedLengthStreamingMode(body.size)
        }
        return exchange(connection, write)
    }

    /** 带进度地上传一个文件，读回原始的应答，不是 2xx 也不抛 */
    suspend fun upload(
        path: String,
        file: File,
        contentType: String,
        headers: Map<String, String> = emptyMap(),
        timeout: Duration = requestTimeout,
        progress: (sent: Long, total: Long) -> Unit = { _, _ -> },
        handle: UploadHandle? = null,
    ): Reply {
        val connection = open("POST", path, timeout, headers).apply {
            setRequestProperty("Content-Type", contentType)
            setFixedLengthStreamingMode(file.length())
        }
        handle?.install(connection)
        return exchange(connection) { output ->
            var sent = 0L
            val total = file.length().coerceAtLeast(1)
            file.inputStream().buffered(CHUNK).use { input ->
                val buffer = ByteArray(CHUNK)
                while (true) {
                    if (handle?.isCancelled() == true) throw IOException("上传已取消")
                    val count = input.read(buffer)
                    if (count < 0) break
                    output.write(buffer, 0, count)
                    sent += count
                    progress(sent, total)
                }
            }
        }
    }

    private fun open(method: String, path: String, timeout: Duration, extra: Map<String, String>): HttpURLConnection {
        val connection = url(path).openConnection() as HttpURLConnection
        connection.requestMethod = method
        connection.connectTimeout = connectTimeout.inWholeMilliseconds.toInt()
        connection.readTimeout = minOf(timeout, readTimeout).inWholeMilliseconds.toInt()
        // 对端地址不会跳转，跟着跳只会把令牌带给别人
        connection.instanceFollowRedirects = false
        connection.useCaches = false
        if (method == "POST") connection.doOutput = true
        for ((name, value) in headers()) connection.setRequestProperty(name, value)
        for ((name, value) in extra) connection.setRequestProperty(name, value)
        return connection
    }

    /** 把请求体写出去，读回状态码和正文 */
    private suspend fun exchange(connection: HttpURLConnection, write: ((OutputStream) -> Unit)?): Reply = withContext(Dispatchers.IO) {
        try {
            if (write != null) connection.outputStream.use(write)
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream ?: connection.inputStream
            Reply(status, stream.use { it.readBytes() })
        } catch (rejected: HttpRetryException) {
            // 流式请求收到 401 时 JDK 直接抛这个异常，不给读响应体。只和对端直连，401 是唯一的那种可能
            throw Rejected(401, "unauthorized", null)
        } finally {
            connection.disconnect()
        }
    }

    companion object {
        private const val CHUNK = 256 * 1024

        /** 两次收到数据之间的最长等待 */
        val requestTimeout = 30.seconds

        /** 上传等应答最多等这么久，实际还要压到 readTimeout 以内 */
        val uploadTimeout = 60.seconds

        /** IPv6 字面量进 URL 必须带方括号 */
        fun bracketed(host: String): String {
            val trimmed = host.trim()
            return if (trimmed.contains(':') && !trimmed.startsWith("[")) "[$trimmed]" else trimmed
        }

        /** 2xx 的正文解成 T，不是 2xx 抛 Rejected */
        inline fun <reified T> decode(status: Int, body: ByteArray): T {
            if (status !in 200..299) throw rejected(status, body)
            return Wire.decode(body)
        }

        /** 正文解不出错误信封时只有状态码 */
        fun rejected(status: Int, body: ByteArray): Rejected {
            val error = runCatching { Wire.decode<ErrorResponse>(body) }.getOrNull()
            return Rejected(status, error?.error, error?.message)
        }
    }
}

/**
 * 一次上传的把手：外面拿着它把上传停掉。和 Mac 的 UploadHandle 是同一个形状。
 * 上传还没建起来就被人取消了，记下来，写循环一块都没写就停
 */
class UploadHandle {
    private val lock = Any()
    private var connection: HttpURLConnection? = null
    private var cancelled = false

    internal fun install(connection: HttpURLConnection) {
        synchronized(lock) { this.connection = connection }
    }

    /** 连接还没连上时 disconnect() 不起作用，写循环每块写以前问这一次才停得下来 */
    internal fun isCancelled(): Boolean = synchronized(lock) { cancelled }

    fun cancel() {
        synchronized(lock) {
            cancelled = true
            connection?.disconnect()
        }
    }
}
