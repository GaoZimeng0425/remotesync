package dev.local.remotesync.net

import android.content.Context
import dev.local.remotesync.data.AppPaths
import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.FileName
import dev.local.remotesync.data.FailureText
import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.LinkAddresses
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageArchive
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageRemoval
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.SendFailure
import dev.local.remotesync.data.TextPayload
import dev.local.remotesync.data.Time
import dev.local.remotesync.data.TransferSample
import dev.local.remotesync.data.TransferTracker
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
import java.net.HttpURLConnection
import java.util.concurrent.ConcurrentHashMap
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
    /** 自己的令牌：发出去的每个请求都带 X-RemoteSync-From，对端靠它认出这台设备（SPEC §3.1） */
    private val ownToken: () -> String = { "" },
    /** 本机此刻的连接方式。失败原因按它说（SPEC §5.1）；单测里换成定死的 */
    private val connectionMode: () -> ConnectionMode = { ConnectionMode.Tailscale },
    /** 生产里是 Graph 的 app，读网卡和默认网络要用；单测里省略 */
    private val context: Context? = null,
    /** 本机在当前方式下连没连上。发送失败时靠它分清是本机没连上还是对方的事；单测里换成定死的 */
    private val connected: () -> Boolean? = {
        val links = LinkAddresses.read(context)
        if (connectionMode() == ConnectionMode.Tailscale) links.tailscale.isNotEmpty() else links.hasPrivate
    },
) {
    private val _progress = MutableStateFlow<Map<String, TransferSample>>(emptyMap())
    val progress: StateFlow<Map<String, TransferSample>> = _progress.asStateFlow()

    /** 还在路上的文件上传的把手，取消发送按消息 ID 找到它停掉。deliver 查得到对端就先登记，取消才不会赶在登记以前扑空 */
    private val uploads = ConcurrentHashMap<String, Upload>()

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
                // copyTo 只拷内容不拷修改时间，暂存文件带的原时间要在这里续上，deliver 拼头才读得到
                if (local.lastModified() > 0) stored.setLastModified(local.lastModified())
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
        val upload = Upload()
        if (message.kind == MessageKind.FILE) uploads[message.id] = upload
        try {
            // 发送的协程入队时就启动了，消息被取消发送以后记录已经没了，不能照旧发出去
            if (messages.find(message.id, MessageDirection.SENT) == null) return
            messages.update(message.copy(state = MessageState.SENDING, error = null))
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
                        modifiedAt = file.lastModified(),
                    )
                    client.sendFile(meta, file, throttle(message.id), onConnect = upload::attach, cancelled = { upload.cancelled })
                }
            }
            messages.update(message.copy(state = MessageState.DELIVERED))
        } catch (cancelled: CancellationException) {
            // 取消时留在发送中，下次启动会重投
            throw cancelled
        } catch (broken: Exception) {
            // 记录随取消发送删掉以后，迟到的失败不落地，重投也不会有
            if (messages.find(message.id, MessageDirection.SENT) == null) return
            messages.update(
                message.copy(state = MessageState.FAILED, error = FailureText.describe(broken, peer.host, connected(), connectionMode()))
            )
        } finally {
            _progress.update { it - message.id }
            uploads.remove(message.id, upload)
        }
    }

    /** 取消还在路上的一个文件（SPEC §4.3）。先删记录再停上传，迟到的失败落地时消息已经不在了 */
    suspend fun cancelSend(message: Message) {
        // 调用方手里那份是菜单弹出来时的样子，以库里的为准
        val current = messages.find(message.id, MessageDirection.SENT) ?: return
        if (current.kind != MessageKind.FILE || !current.isOnTheWay) return
        MessageRemoval.remove(listOf(current), messages)
        uploads[message.id]?.cancel()
    }

    /** 一次上传的把手。取消可能赶在连接建起来以前，先记下，写循环每块问一次才停得下来：连接没连上时 disconnect() 不起作用 */
    private class Upload {
        @Volatile
        var cancelled = false
            private set

        @Volatile
        private var connection: HttpURLConnection? = null

        fun attach(connection: HttpURLConnection) {
            this.connection = connection
        }

        fun cancel() {
            cancelled = true
            connection?.disconnect()
        }
    }

    /** X-RemoteSync-From 要带此刻的令牌，PeerClient 又不持有连接，每次新建没有代价 */
    private fun client(peer: Peer): PeerClient = PeerClient(peer, ownToken())

    /** 回调是发送的协程顺序调的，不需要加锁。起点用单调时钟，对时不会把时间拨回去 */
    private fun throttle(id: String): (sent: Long, total: Long) -> Unit {
        val tracker = TransferTracker(System.nanoTime() / 1_000_000)
        return { sent, total ->
            tracker.feed(sent, total, System.nanoTime() / 1_000_000)?.let { sample ->
                _progress.update { it + (id to sample) }
            }
        }
    }
}
