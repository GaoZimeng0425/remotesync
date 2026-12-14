package dev.local.remotesync.net

import dev.local.remotesync.data.ErrorResponse
import dev.local.remotesync.data.Rejection
import dev.local.remotesync.data.Wire
import java.io.File

/** 连接层解析好的一个请求：小体积的带 body，文件上传带临时文件 */
class Request(
    val method: String,
    val path: String,
    /** 头名统一小写 */
    val headers: Map<String, String>,
    val body: ByteArray? = null,
    val upload: File? = null,
    val remoteAddress: String? = null,
    /** 路径模板里 `{名字}` 那一段取出来的值，按名字给处理器 */
    val pathParameters: Map<String, String> = emptyMap(),
) {
    val bearerToken: String?
        get() {
            val value = headers["authorization"] ?: return null
            if (!value.startsWith("bearer ", ignoreCase = true)) return null
            return value.substring("bearer ".length).trim()
        }
}

/** 敲门的人：来源地址，和它在 `X-RemoteSync-From` 里自报的令牌。没带头是 null（SPEC §3.1） */
class Remote(val address: String, val senderToken: String?)

class Response(val status: Int, val headers: Map<String, String>, val body: ByteArray) {
    companion object {
        fun json(bytes: ByteArray, status: Int = 200) = Response(
            status = status,
            headers = mapOf("content-type" to Wire.contentType, "content-length" to bytes.size.toString()),
            body = bytes,
        )

        fun error(error: Rejection) = json(Wire.encode(ErrorResponse(error.code, error.message)), error.status)
    }
}
