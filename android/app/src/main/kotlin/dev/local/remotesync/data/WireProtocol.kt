package dev.local.remotesync.data

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.util.Base64

/** 线上 DTO。字段名必须与 Mac 端 WireProtocol.swift 逐字一致，时间一律是 Unix 毫秒（SPEC §3.3）。 */

@Serializable
data class InfoResponse(
    val app: String = APP_NAME,
    @SerialName("protocol") val protocolVersion: Int = PROTOCOL_VERSION,
    val deviceName: String,
    val port: Int,
) {
    companion object {
        const val APP_NAME = "remotesync"
        const val PROTOCOL_VERSION = 1
    }
}

@Serializable
data class PairRequest(
    val deviceName: String,
    val port: Int,
    val token: String,
)

@Serializable
data class PairResponse(
    val deviceName: String,
    val port: Int,
    val token: String,
)

@Serializable
data class TextPayload(
    val id: String,
    val kind: String,
    val text: String,
    val createdAt: Long,
)

@Serializable
data class FileMeta(
    val id: String,
    val kind: String,
    val fileName: String,
    val mimeType: String,
    val fileSize: Long,
    val createdAt: Long,
    /** 文件在发送方的最后修改时间，Unix 毫秒；0 是发送方读不到。旧版本的请求不带它，按 0 处理 */
    val modifiedAt: Long = 0,
) {
    /** 文件名可能含非 ASCII 字符，不能直接进 HTTP 头：整段 JSON 走 base64 */
    val headerValue: String get() = Base64.getEncoder().encodeToString(Wire.encode(this))

    fun validate() {
        // ID 不是 UUID 时 Mac 端在解码阶段就报「文件信息无法解析」，这里保持同一句话
        if (!Ids.isUuid(id)) throw ProtocolError.BadRequest("文件信息无法解析")
        if (kind != "file") throw ProtocolError.BadRequest("未知的消息类型")
        if (fileName.isEmpty() || fileSize < 0) throw ProtocolError.BadRequest("文件信息不完整")
    }

    companion object {
        const val headerName = "X-RemoteSync-Meta"

        fun fromHeader(value: String): FileMeta {
            val bytes = try {
                Base64.getDecoder().decode(value)
            } catch (broken: IllegalArgumentException) {
                throw ProtocolError.BadRequest("文件信息无法解析")
            }
            val meta = try {
                Wire.decode<FileMeta>(bytes)
            } catch (broken: SerializationException) {
                throw ProtocolError.BadRequest("文件信息无法解析")
            }
            meta.validate()
            return meta.copy(modifiedAt = maxOf(0L, meta.modifiedAt))
        }
    }
}

@Serializable
data class Receipt(
    val id: String,
    val receivedAt: Long,
)

@Serializable
data class ErrorResponse(
    val error: String,
    val message: String,
)

/** [id] 是媒体库里这一行的编号，十进制数字串 */
@Serializable
data class Screenshot(
    val id: String,
    val fileName: String,
    val mimeType: String,
    val fileSize: Long,
    val createdAt: Long,
    val width: Int,
    val height: Int,
)

@Serializable
data class ScreenshotPage(val items: List<Screenshot>)

/** 取回的文件随后按普通的文件消息送达，[id] 就是那条消息的 ID */
@Serializable
data class FetchResponse(val id: String)

object Wire {
    const val contentType = "application/json; charset=utf-8"

    val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    inline fun <reified T> encode(value: T): ByteArray = json.encodeToString(value).toByteArray(Charsets.UTF_8)

    /** 解不出目标类型时抛 [SerializationException]，由调用方翻成 bad_request */
    inline fun <reified T> decode(bytes: ByteArray): T = json.decodeFromString(bytes.decodeToString())
}
