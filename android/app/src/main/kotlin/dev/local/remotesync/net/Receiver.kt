package dev.local.remotesync.net

import dev.local.remotesync.data.AppPaths
import dev.local.remotesync.data.FileName
import dev.local.remotesync.data.FetchResponse
import dev.local.remotesync.data.Ids
import dev.local.remotesync.data.InfoResponse
import dev.local.remotesync.data.LocalConfigSource
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageArchive
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.NetPolicy
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.PairResponse
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.Receipt
import dev.local.remotesync.data.Screenshot
import dev.local.remotesync.data.ScreenshotSource
import dev.local.remotesync.data.TextPayload
import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.Time
import dev.local.remotesync.data.Tokens
import dev.local.remotesync.data.newId
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withTimeout
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/** 配对时替用户做决定的人。实现方负责弹确认框；界面不在前台就抛 NotInForeground。[known] 是请求令牌对得上的已有记录，没有是 null。 */
interface PairApprover {
    suspend fun approve(request: PairRequest, remoteAddress: String, known: Peer?): Boolean
}

/** 接收方的业务逻辑：鉴权、配对、把文字和文件变成会话里的消息 */
class Receiver(
    private val config: LocalConfigSource,
    private val peers: PeerStore,
    private val messages: MessageArchive,
    private val paths: AppPaths,
) {
    /** 等用户决定配对的时长 */
    var pairTimeout: Duration = 60.seconds

    /** 没有它就没人能替用户点「同意」 */
    var pairApprover: PairApprover? = null

    /** 每收到一条消息调用一次，界面用它提醒用户 */
    var onReceived: ((Message) -> Unit)? = null

    /** 截图三个端点能不能用：设置里的开关开着，并且有读照片的权限。由 Graph 接上 */
    var screenshotsEnabled: () -> Boolean = { false }

    var screenshotSource: ScreenshotSource? = null

    /** 把一张截图发给对端，返回那条文件消息的 ID。由 Graph 接上 */
    var sendScreenshot: (suspend (Screenshot, String) -> String)? = null

    private val pairing = Mutex()

    /** 回本机信息。/v1/info 也要认对端（SPEC §3.1） */
    fun info(fromToken: String?, remoteAddress: String): InfoResponse {
        identify(fromToken, remoteAddress)
        return InfoResponse(deviceName = config.config.deviceName, port = config.config.port)
    }

    fun authorize(token: String): Boolean =
        Tokens.constantTimeEquals(Tokens.normalize(token), config.config.token)

    /** 认对端（SPEC §3.1）：先认 X-RemoteSync-From 里的令牌，认不出再按来源地址。两条路都不中就是 401 */
    private fun identify(fromToken: String?, remoteAddress: String): Peer =
        peers.identify(fromToken, remoteAddress) ?: throw ProtocolError.Unauthorized

    suspend fun pair(request: PairRequest, remoteAddress: String): PairResponse {
        if (!pairing.tryLock()) throw ProtocolError.Busy
        try {
            if (!Tokens.looksValid(request.token) || request.port !in 1..65535 || request.deviceName.isBlank()) {
                throw ProtocolError.BadRequest("配对信息不完整")
            }
            val approver = pairApprover ?: throw ProtocolError.NotInForeground
            // 请求里的令牌和一条已有记录相同，就是配对过的设备换了地址（SPEC §3.4）：确认框要把新旧地址都说出来
            val known = peers.peerByToken(request.token)
            val approved = try {
                withTimeout(pairTimeout) { approver.approve(request, remoteAddress, known) }
            } catch (timeout: TimeoutCancellationException) {
                throw ProtocolError.PairTimeout
            }
            if (!approved) throw ProtocolError.Declined

            val address = NetPolicy.canonicalAddress(remoteAddress)
            peers.upsert(
                Peer(
                    id = newId(),
                    name = request.deviceName,
                    host = address,
                    port = request.port,
                    token = request.token,
                    addresses = listOf(address),
                )
            )
            return PairResponse(
                deviceName = config.config.deviceName,
                port = config.config.port,
                token = config.config.token,
            )
        } finally {
            pairing.unlock()
        }
    }

    suspend fun receiveText(payload: TextPayload, fromToken: String?, remoteAddress: String): Receipt {
        if (!Ids.isUuid(payload.id)) throw ProtocolError.BadRequest("内容无法解析")
        if (payload.kind != "text" || payload.text.isEmpty()) throw ProtocolError.BadRequest("文字消息为空")
        // 先认对端再去重：被移除的设备即使重发旧消息也拿不到回执
        val peer = identify(fromToken, remoteAddress)
        val id = Ids.canonical(payload.id)
        messages.existingReceipt(id)?.let { return it }
        val message = Message(
            id = id,
            peerId = peer.id,
            direction = MessageDirection.RECEIVED,
            kind = MessageKind.TEXT,
            text = payload.text,
            createdAt = payload.createdAt,
            receivedAt = Time.nowMilliseconds(),
            state = MessageState.DELIVERED,
        )
        if (messages.append(message)) onReceived?.invoke(message)
        return messages.existingReceipt(id) ?: message.receipt
    }

    suspend fun receiveFile(meta: FileMeta, temporary: File, fromToken: String?, remoteAddress: String): Receipt {
        meta.validate()
        val peer = identify(fromToken, remoteAddress)
        val id = Ids.canonical(meta.id)
        messages.existingReceipt(id)?.let { return it }
        val directory = File(paths.receivedDirectory, id)
        val destination = File(directory, FileName.forDisk(FileName.sanitized(meta.fileName)))
        try {
            directory.mkdirs()
            Files.move(temporary.toPath(), destination.toPath(), StandardCopyOption.REPLACE_EXISTING)
        } catch (broken: IOException) {
            throw ProtocolError.InternalError("保存文件失败")
        }
        // 对方读不到修改时间（0）时保持现在；设不上（假的返回值）不算错，文件照常算收到
        if (meta.modifiedAt > 0) destination.setLastModified(meta.modifiedAt)
        val message = Message(
            id = id,
            peerId = peer.id,
            direction = MessageDirection.RECEIVED,
            kind = MessageKind.FILE,
            fileName = meta.fileName,
            filePath = destination.path,
            mimeType = meta.mimeType,
            // 以实际落盘的字节数为准，不信任对方报的数
            fileSize = destination.length(),
            createdAt = meta.createdAt,
            receivedAt = Time.nowMilliseconds(),
            state = MessageState.DELIVERED,
        )
        if (messages.append(message)) onReceived?.invoke(message)
        return messages.existingReceipt(id) ?: message.receipt
    }

    suspend fun recentScreenshots(fromToken: String?, remoteAddress: String): List<Screenshot> {
        identify(fromToken, remoteAddress)
        if (!screenshotsEnabled()) throw ProtocolError.ScreenshotsOff
        return screenshotSource?.recent().orEmpty()
    }

    suspend fun screenshotThumbnail(id: String, fromToken: String?, remoteAddress: String): ByteArray? {
        identify(fromToken, remoteAddress)
        if (!screenshotsEnabled()) throw ProtocolError.ScreenshotsOff
        return screenshotSource?.thumbnail(id)
    }

    suspend fun fetchScreenshot(id: String, fromToken: String?, remoteAddress: String): FetchResponse {
        val peer = identify(fromToken, remoteAddress)
        if (!screenshotsEnabled()) throw ProtocolError.ScreenshotsOff
        val screenshot = screenshotSource?.find(id) ?: throw ProtocolError.NotFound
        val send = sendScreenshot ?: throw ProtocolError.InternalError("取截图没有准备好")
        return FetchResponse(send(screenshot, peer.id))
    }
}
