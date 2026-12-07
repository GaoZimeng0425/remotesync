package dev.local.remotesync.net

import dev.local.remotesync.data.AppPaths
import dev.local.remotesync.data.FileName
import dev.local.remotesync.data.FailureText
import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageArchive
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.SendFailure
import dev.local.remotesync.data.TextPayload
import dev.local.remotesync.data.Time
import dev.local.remotesync.data.newId
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import kotlin.coroutines.cancellation.CancellationException

sealed class SenderError(message: String) : Exception(message) {
    data object UnknownPeer : SenderError("这台设备已被移除")

    class FolderUnsupported(val name: String) : SenderError("暂不支持发送文件夹")
}

/** 清理缓存的结果，数字给界面显示 */
data class CleanupResult(val deleted: Int, val bytes: Long)

/** 把文字和文件变成排队中的消息，在后台送出。传输进度只在内存里。 */
class Sender(
    private val peers: PeerStore,
    private val messages: MessageArchive,
    private val paths: AppPaths,
    private val scope: CoroutineScope,
) {
    private val _progress = MutableStateFlow<Map<String, Float>>(emptyMap())
    val progress: StateFlow<Map<String, Float>> = _progress.asStateFlow()

    /** 同一个对端复用客户端，连接可以接着用 */
    private val clients = Mutex()
    private val clientCache = HashMap<String, PeerClient>()

    /** 清理和拷贝共用 outgoing 目录，互相要隔离 */
    private val outgoingLock = Mutex()

    /** 空白文字不入队，返回 false */
    suspend fun sendText(raw: String, peerId: String): Boolean {
        val text = raw.trim()
        if (text.isEmpty()) return false
        val peer = peers.peer(peerId) ?: throw SenderError.UnknownPeer
        val message = Message(
            id = newId(),
            peerId = peerId,
            direction = MessageDirection.SENT,
            kind = MessageKind.TEXT,
            text = text,
            createdAt = Time.nowMilliseconds(),
        )
        if (!messages.append(message)) return false
        scope.launch { deliver(message, peer) }
        return true
    }

    /** 把调用方挑好的文件挪进发送目录再排队，之后重试不依赖它原来的位置。[fileName] 是给对方看的名字：挑进来的暂存文件在盘上叫 UUID */
    suspend fun sendFile(local: File, fileName: String, mimeType: String, peerId: String): Message = withContext(Dispatchers.IO) {
        val peer = peers.peer(peerId) ?: throw SenderError.UnknownPeer
        if (local.isDirectory) throw SenderError.FolderUnsupported(fileName)
        val id = newId()
        val directory = File(paths.outgoingDirectory, id)
        val stored = File(directory, FileName.forDisk(FileName.sanitized(fileName)))
        // 拷完到入库之间目录在库里还没有消息，不锁住会被清理当成没有对应消息的目录删掉
        val message = outgoingLock.withLock {
            try {
                directory.mkdirs()
                local.copyTo(stored, overwrite = true)
                local.delete()
            } catch (broken: IOException) {
                directory.deleteRecursively()
                throw broken
            }
            val message = Message(
                id = id,
                peerId = peerId,
                direction = MessageDirection.SENT,
                kind = MessageKind.FILE,
                fileName = fileName,
                filePath = stored.path,
                mimeType = mimeType,
                fileSize = stored.length(),
                createdAt = Time.nowMilliseconds(),
            )
            if (!messages.append(message)) {
                directory.deleteRecursively()
                throw IOException("消息没能保存下来")
            }
            message
        }
        scope.launch { deliver(message, peer) }
        message
    }

    /** 删掉已送达消息的文件副本和没有对应消息的目录。还没送达的要留着重试 */
    suspend fun purgeDeliveredCopies(): CleanupResult = withContext(Dispatchers.IO) {
        outgoingLock.withLock {
            val keep = (messages.inState(MessageState.QUEUED) + messages.inState(MessageState.SENDING) + messages.inState(MessageState.FAILED))
                .filter { it.direction == MessageDirection.SENT }
                .map { it.id }
                .toSet()
            var deleted = 0
            var bytes = 0L
            paths.outgoingDirectory.listFiles()?.forEach { directory ->
                if (directory.isDirectory && directory.name !in keep) {
                    val size = directory.walkBottomUp().filter { it.isFile }.sumOf { it.length() }
                    if (directory.deleteRecursively()) {
                        deleted++
                        bytes += size
                    }
                }
            }
            CleanupResult(deleted, bytes)
        }
    }

    /** 应用在传输中途退出后，这些消息会以排队或发送中的状态留在库里。对方按消息 ID 去重，所以直接重投是安全的 */
    suspend fun requeueInterrupted() {
        val stale = (messages.inState(MessageState.QUEUED) + messages.inState(MessageState.SENDING))
            .filter { it.direction == MessageDirection.SENT }
        for (message in stale) scope.launch { deliver(message, known = null) }
    }

    /** 把失败的消息重新送一次。对方按消息 ID 去重，所以重发是安全的 */
    suspend fun retry(id: String) {
        val message = messages.find(id, MessageDirection.SENT) ?: return
        if (message.state != MessageState.FAILED) return
        val queued = message.copy(state = MessageState.QUEUED, error = null)
        messages.update(queued)
        scope.launch { deliver(queued, known = null) }
    }

    private suspend fun deliver(message: Message, known: Peer?) {
        val peer = known ?: peers.peer(message.peerId)
        if (peer == null) {
            messages.update(message.copy(state = MessageState.FAILED, error = "对端已被移除"))
            return
        }
        messages.update(message.copy(state = MessageState.SENDING, error = null))
        try {
            val client = client(peer)
            when (message.kind) {
                MessageKind.TEXT ->
                    client.sendText(TextPayload(message.id, "text", message.text ?: "", message.createdAt))

                MessageKind.FILE -> {
                    val file = message.filePath?.let(::File)
                    // 文件被移走或删除时要说清楚，不能报成连不上对方
                    if (file == null || !file.isFile) throw SendFailure.Transport("找不到要发送的文件，它可能已被移走或删除")
                    val meta = FileMeta(
                        id = message.id,
                        kind = "file",
                        fileName = message.fileName ?: file.name,
                        mimeType = message.mimeType ?: "application/octet-stream",
                        fileSize = message.fileSize ?: file.length(),
                        createdAt = message.createdAt,
                    )
                    client.sendFile(meta, file, throttle(message.id))
                }
            }
            messages.update(message.copy(state = MessageState.DELIVERED))
        } catch (cancelled: CancellationException) {
            // 取消时留在发送中，下次启动会重投
            throw cancelled
        } catch (broken: Exception) {
            messages.update(message.copy(state = MessageState.FAILED, error = FailureText.describe(broken)))
        } finally {
            _progress.update { it - message.id }
        }
    }

    private suspend fun client(peer: Peer): PeerClient = clients.withLock {
        clientCache[peer.id]?.takeIf { it.peer == peer } ?: PeerClient(peer).also { clientCache[peer.id] = it }
    }

    /** 进度回调一秒来几十次，变化不到 1% 不值得惊动界面 */
    private fun throttle(id: String): (Float) -> Unit {
        var last = 0f
        return { fraction ->
            if (fraction - last >= 0.01f || fraction >= 1f) {
                last = fraction
                _progress.update { it + (id to fraction) }
            }
        }
    }
}
