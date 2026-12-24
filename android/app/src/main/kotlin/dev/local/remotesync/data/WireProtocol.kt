package dev.local.remotesync.data

import dev.local.remotesync.net.JSON
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import java.util.Base64

/** 线上 DTO。字段名必须与 Mac 端 WireProtocol.swift 逐字一致，时间一律是 Unix 毫秒（SPEC §3.3）。 */

@Serializable
data class InfoResponse(
    val app: String = APP_NAME,
    @SerialName("protocol") val protocolVersion: Int = PROTOCOL_VERSION,
    val deviceName: String,
    val port: Int,
    /** 这台设备此刻的全部地址。后加的字段，旧版本不带，是空的（SPEC §3.3） */
    val addresses: List<String> = emptyList(),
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
    /** 后加的字段，旧版本不带，是空的 */
    val addresses: List<String> = emptyList(),
)

@Serializable
data class PairResponse(
    val deviceName: String,
    val port: Int,
    val token: String,
    /** 后加的字段，旧版本不带，是空的 */
    val addresses: List<String> = emptyList(),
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

/** 业务消息用的编解码。和连接层是同一套（SPEC §3.3），这里只是业务这边的叫法 */
object Wire {
    const val contentType = JSON.contentType

    val json = JSON.json

    inline fun <reified T> encode(value: T): ByteArray = JSON.encode(value)

    inline fun <reified T> decode(bytes: ByteArray): T = JSON.decode(bytes)
}
