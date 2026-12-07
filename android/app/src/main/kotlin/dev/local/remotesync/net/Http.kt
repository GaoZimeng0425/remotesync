package dev.local.remotesync.net

import dev.local.remotesync.data.ErrorResponse
import dev.local.remotesync.data.ProtocolError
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
) {
    val bearerToken: String?
        get() {
            val value = headers["authorization"] ?: return null
            if (!value.startsWith("bearer ", ignoreCase = true)) return null
            return value.substring("bearer ".length).trim()
        }
}

class Response(val status: Int, val headers: Map<String, String>, val body: ByteArray) {
    companion object {
        fun json(bytes: ByteArray, status: Int = 200) = Response(
            status = status,
            headers = mapOf("content-type" to Wire.contentType, "content-length" to bytes.size.toString()),
            body = bytes,
        )

        fun error(error: ProtocolError) = json(Wire.encode(ErrorResponse(error.code, error.message)), error.status)
    }
}
