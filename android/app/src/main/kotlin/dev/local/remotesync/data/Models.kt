package dev.local.remotesync.data

import kotlinx.serialization.Serializable
import java.util.UUID

enum class MessageDirection { SENT, RECEIVED }

enum class MessageKind { TEXT, FILE }

/** 发送状态。收到的消息恒为 DELIVERED。传输进度只在内存里（见 Sender.progress），不进数据库。 */
enum class MessageState { QUEUED, SENDING, DELIVERED, FAILED }

data class Message(
    val id: String,
    val peerId: String,
    val direction: MessageDirection,
    val kind: MessageKind,
    val text: String? = null,
    val fileName: String? = null,
    /** 本机上的文件位置：发出的指待发送的副本，收到的指接收目录里的副本 */
    val filePath: String? = null,
    val mimeType: String? = null,
    val fileSize: Long? = null,
    /** 发送方创建的时刻，Unix 毫秒 */
    val createdAt: Long,
    /** 接收方收到的时刻，Unix 毫秒；只有收到的消息有 */
    val receivedAt: Long? = null,
    val state: MessageState = MessageState.QUEUED,
    val error: String? = null,
) {
    init {
        require(direction != MessageDirection.RECEIVED || state == MessageState.DELIVERED) {
            "收到的消息状态只能是 DELIVERED"
        }
    }

    val isImage: Boolean get() = mimeType?.startsWith("image/") == true

    val receipt: Receipt get() = Receipt(id, receivedAt ?: createdAt)

    companion object {
        /** 排序键与 Mac 端一致：先发送时刻，再接收时刻，最后 ID，两台设备时钟不一致时顺序也不抖 */
        fun precedes(lhs: Message, rhs: Message): Int {
            var order = lhs.createdAt.compareTo(rhs.createdAt)
            if (order == 0) order = (lhs.receivedAt ?: 0).compareTo(rhs.receivedAt ?: 0)
            if (order == 0) order = lhs.id.compareTo(rhs.id)
            return order
        }
    }
}

@Serializable
data class Peer(
    val id: String,
    val name: String,
    /** MagicDNS 名或 IP */
    val host: String,
    val port: Int,
    val token: String,
    /** 对端的系统，拿不到时为 null */
    val platform: String? = null,
    /** 对端已知的 Tailscale IP。收到消息时按来源地址认对端，host 是域名时靠它对上 */
    val addresses: List<String> = emptyList(),
    val createdAt: Long = Time.nowMilliseconds(),
) {
    val addressText: String get() = "${bracketed(host)}:$port"

    companion object {
        /** 比较地址用的规范形式 */
        fun normalized(host: String): String = host.trim().lowercase()

        /** IPv6 字面量进 URL 必须带方括号 */
        fun bracketed(host: String): String {
            val trimmed = host.trim()
            return if (trimmed.contains(':') && !trimmed.startsWith("[")) "[$trimmed]" else trimmed
        }
    }
}

data class LocalConfig(
    val deviceName: String,
    val port: Int,
    val token: String,
) {
    companion object {
        const val DEFAULT_PORT = 57290
    }
}

/** 用户手填的对方地址，进来之前先过这一关 */
object AddressInput {
    /** null 表示可用，否则是一句给用户看的原因 */
    fun problem(host: String, port: Int): String? {
        val trimmed = host.trim()
        if (trimmed.isEmpty()) return "请输入对方设备的地址"
        if (port !in 1..65_535) return "端口需在 1 到 65535 之间"
        val legal = trimmed.all {
            it.code < 0x80 && (it.isLetterOrDigit() && it.code < 0x80 || it in "-.:[]%_")
        }
        return if (legal) null else "地址里只能有字母、数字、点、冒号和短横线"
    }
}

/** 接收端读取本机配置的入口。生产环境是 SharedPreferences，单测里换成一个可改的对象。 */
interface LocalConfigSource {
    val config: LocalConfig
}

object Time {
    fun nowMilliseconds(): Long = System.currentTimeMillis()
}

fun newId(): String = UUID.randomUUID().toString()

object Ids {
    private val pattern = Regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

    /** 与 Foundation 的 UUID(uuidString:) 一样只认带连字符的 8-4-4-4-12 写法，大小写不限 */
    fun isUuid(raw: String): Boolean = pattern.matches(raw)

    /** Mac 端发出的大写 UUID 与本机生成的小写 UUID 在库里是同一个 id */
    fun canonical(raw: String): String = raw.lowercase()
}
