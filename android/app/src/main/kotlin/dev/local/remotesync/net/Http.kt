package dev.local.remotesync.net

import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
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

/**
 * 敲门的人：来源地址，它在 `X-RemoteSync-From` 里自报的令牌，和在 `X-RemoteSync-Addresses` 里自报的全部地址，原样没验过。
 * 没带头是 null（SPEC §3.1）
 */
class Remote(val address: String, val senderToken: String? = null, val reportedAddresses: List<String>? = null)

/** 处理器抛出的、要按状态码回给对方的拒绝（SPEC §3.5）。连接层只认这一个，错误码由业务定义 */
interface Rejection {
    val status: Int
    val code: String
    val message: String
}

/** 线上的错误信封（SPEC §3.5）：一个稳定的错误码和一句给对方用户看的话 */
@Serializable
data class ErrorResponse(val error: String, val message: String)

/** 连接层自己会回的几种拒绝（SPEC §3.5）：没登记的路径、令牌不对、请求体过大、请求体有问题、处理器出了错。
 *  状态码是连接层的事，错误码和那句话是线协议的一部分，由业务给 */
class Rejections(
    val notFound: Rejection,
    val unauthorized: Rejection,
    val tooLarge: Rejection,
    val badRequest: (detail: String) -> Rejection,
    val internalError: (detail: String) -> Rejection,
)

/** 收发 JSON 用的编解码（SPEC §3.3）。解的时候只认自己要的键，业务的消息也用这一套 */
object JSON {
    const val contentType = "application/json; charset=utf-8"

    val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    inline fun <reified T> encode(value: T): ByteArray = json.encodeToString(value).toByteArray(Charsets.UTF_8)

    /** 解不出目标类型时抛 [SerializationException]，照原样往上抛 */
    inline fun <reified T> decode(bytes: ByteArray): T = json.decodeFromString(bytes.decodeToString())
}

class Response(val status: Int, val headers: Map<String, String>, val body: ByteArray) {
    companion object {
        fun json(bytes: ByteArray, status: Int = 200) = Response(
            status = status,
            headers = mapOf("content-type" to JSON.contentType, "content-length" to bytes.size.toString()),
            body = bytes,
        )

        fun error(error: Rejection) = json(JSON.encode(ErrorResponse(error.code, error.message)), error.status)
    }
}
