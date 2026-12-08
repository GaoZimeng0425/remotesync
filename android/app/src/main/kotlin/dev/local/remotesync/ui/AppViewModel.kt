package dev.local.remotesync.ui

import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.text.format.Formatter
import androidx.core.content.FileProvider
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import dev.local.remotesync.Graph
import dev.local.remotesync.data.AddressInput
import dev.local.remotesync.data.FailureText
import dev.local.remotesync.data.LocalConfig
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.NetPolicy
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerRemoval
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.PairingCoordinator
import dev.local.remotesync.net.PeerClient
import dev.local.remotesync.data.SendFailure
import dev.local.remotesync.net.ServerState
import dev.local.remotesync.net.SenderError
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.net.NetworkInterface

/** 挑进来还没发出的附件 */
data class PendingAttachment(
    val id: String,
    val file: File,
    val name: String,
    val size: Long,
    val mimeType: String,
)

/** 设备列表里的一行 */
data class PeerRow(val peer: Peer, val latest: Message?)

class AppViewModel(private val graph: Graph) : ViewModel() {
    val peers: StateFlow<List<Peer>> = graph.peers.peers
    val settings: StateFlow<LocalConfig> = graph.settings.configFlow
    val serverState: StateFlow<ServerState> = graph.server.state
    val pendingPairing: StateFlow<PairingCoordinator.Pending?> = graph.pairing.pending
    val progress: StateFlow<Map<String, Float>> = graph.sender.progress

    // 附件按会话分桶：为甲挑的文件不会跟着切到乙的会话里被发出去
    private val attachmentBuckets = MutableStateFlow<Map<String, List<PendingAttachment>>>(emptyMap())
    private val composerErrors = MutableStateFlow<Map<String, String>>(emptyMap())
    // 分享进来待并入输入框的文字，同样按会话分桶，ChatPane 组合时取走
    private val sharedTexts = MutableStateFlow<Map<String, String>>(emptyMap())
    private val selectedPeerId = MutableStateFlow(graph.peers.peers.value.firstOrNull()?.id)
    private val pairingError = MutableStateFlow<String?>(null)
    private val isPairing = MutableStateFlow(false)

    /** 每成功配对一次加一，界面靠它关掉添加页 */
    private val pairedCount = MutableStateFlow(0)

    /** 移除设备没移除干净时，弹给用户看的一句话 */
    private val removalNoticeText = MutableStateFlow<String?>(null)

    val attachments: StateFlow<Map<String, List<PendingAttachment>>> = attachmentBuckets.asStateFlow()
    val sharedText: StateFlow<Map<String, String>> = sharedTexts.asStateFlow()
    val composerError: StateFlow<Map<String, String>> = composerErrors.asStateFlow()
    val selected: StateFlow<String?> = selectedPeerId.asStateFlow()
    val pairingFailure: StateFlow<String?> = pairingError.asStateFlow()
    val pairingInProgress: StateFlow<Boolean> = isPairing.asStateFlow()
    val paired: StateFlow<Int> = pairedCount.asStateFlow()
    val removalNotice: StateFlow<String?> = removalNoticeText.asStateFlow()

    val rows: StateFlow<List<PeerRow>> = combine(peers, graph.messages.changes) { list, _ ->
        val latest = graph.messages.latestForEachPeer()
        list.map { PeerRow(it, latest[it.id]) }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())

    fun messages(peerId: String): Flow<List<Message>> = graph.messages.watch(peerId)

    fun select(peerId: String) {
        selectedPeerId.value = peerId
    }

    // MARK: - 配对

    fun pair(host: String, port: Int) {
        AddressInput.problem(host, port)?.let {
            pairingError.value = it
            return
        }
        pairingError.value = null
        isPairing.value = true
        viewModelScope.launch {
            try {
                val stored = PeerClient.initiate(host, port, graph.settings.config, graph.peers)
                selectedPeerId.value = stored.id
                pairedCount.value++
            } catch (broken: Exception) {
                pairingError.value = if (broken is SendFailure) FailureText.describe(broken) else "无法发起配对：$broken"
            } finally {
                isPairing.value = false
            }
        }
    }

    fun resolvePairing(approved: Boolean) = graph.pairing.resolve(approved)

    // MARK: - 发送

    /** 分享进来的内容落到目标会话：文字待并入输入框，文件进待发送。没有已配对设备时返回 null */
    fun share(uris: List<Uri>, text: String?): String? {
        val target = selectedPeerId.value ?: peers.value.firstOrNull()?.id ?: return null
        if (!text.isNullOrBlank()) sharedTexts.update { it + (target to listOfNotNull(it[target], text).joinToString("\n")) }
        if (uris.isNotEmpty()) addAttachments(target, uris)
        return target
    }

    /** 取走并清掉那个会话待并入的文字，保证同一次分享只并入一遍 */
    fun takeSharedText(peerId: String): String? {
        val text = sharedTexts.value[peerId] ?: return null
        sharedTexts.update { it - peerId }
        return text
    }

    fun addAttachments(peerId: String, uris: List<Uri>) {
        composerErrors.update { it - peerId }
        viewModelScope.launch {
            val added = ArrayList<PendingAttachment>()
            for (uri in uris) {
                val attachment = withContext(Dispatchers.IO) { copyIntoPending(uri) }
                if (attachment == null) {
                    composerErrors.update { it + (peerId to "无法读取所选文件，可以换一个文件再试。") }
                    break
                }
                added.add(attachment)
            }
            attachmentBuckets.update { it + (peerId to (it[peerId].orEmpty() + added)) }
        }
    }

    fun removeAttachment(peerId: String, attachment: PendingAttachment) {
        attachment.file.delete()
        attachmentBuckets.update { current -> current + (peerId to (current[peerId].orEmpty() - attachment)) }
    }

    /** 发出输入框里的文字和待发送附件，先文字后文件。[onTextQueued] 为 true 表示文字已入队，输入框可以清空 */
    fun send(peerId: String, text: String, onTextQueued: (Boolean) -> Unit) {
        composerErrors.update { it - peerId }
        viewModelScope.launch {
            val textQueued = try {
                graph.sender.sendText(text, peerId)
            } catch (removed: SenderError.UnknownPeer) {
                composerErrors.update { it + (peerId to "这台设备已被移除，消息没有发出。") }
                false
            } catch (broken: Exception) {
                composerErrors.update { it + (peerId to "消息没能保存下来：$broken") }
                false
            }
            val batch = attachmentBuckets.value[peerId].orEmpty()
            attachmentBuckets.update { it - peerId }
            for (attachment in batch) {
                try {
                    graph.sender.sendFile(attachment.file, attachment.name, attachment.mimeType, peerId)
                } catch (removed: SenderError.UnknownPeer) {
                    composerErrors.update { it + (peerId to "这台设备已被移除，消息没有发出。") }
                } catch (broken: Exception) {
                    // 发送队列没接手，暂存文件还在，清掉
                    attachment.file.delete()
                    composerErrors.update { it + (peerId to "无法发送「${attachment.name}」，文件可能已被移走或删除。") }
                }
            }
            onTextQueued(textQueued)
        }
    }

    fun retry(messageId: String) {
        viewModelScope.launch { graph.sender.retry(messageId) }
    }

    fun removePeer(peer: Peer) {
        viewModelScope.launch {
            removalNoticeText.value = try {
                val left = PeerRemoval.remove(peer, graph.peers, graph.messages)
                val pending = attachmentBuckets.value[peer.id].orEmpty()
                withContext(Dispatchers.IO) { pending.forEach { it.file.delete() } }
                attachmentBuckets.update { it - peer.id }
                sharedTexts.update { it - peer.id }
                composerErrors.update { it - peer.id }
                if (selectedPeerId.value == peer.id) selectedPeerId.value = graph.peers.peers.value.firstOrNull()?.id
                if (left.isEmpty()) {
                    null
                } else {
                    "已移除「${peer.name}」，但有 ${left.size} 个收到的文件没删掉，仍占着一点存储空间，不影响使用。"
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (broken: Exception) {
                "没能移除「${peer.name}」：${broken.message ?: broken.javaClass.simpleName}。这台设备还留在列表里，可以稍后再试一次。"
            }
        }
    }

    fun dismissRemovalNotice() {
        removalNoticeText.value = null
    }

    // MARK: - 文件与设置

    /** 用系统应用打开一条消息里的文件。文件已经不在了就返回 null */
    fun openIntent(message: Message): Intent? {
        val file = message.filePath?.let(::File) ?: return null
        if (!file.isFile) return null
        val uri = FileProvider.getUriForFile(graph.app, "${graph.app.packageName}.files", file)
        return Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, message.mimeType ?: "*/*")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
    }

    /** 删掉已发出文件在本机留的副本，返回给用户看的一句话 */
    suspend fun cleanCache(): String {
        val result = graph.sender.purgeDeliveredCopies()
        return if (result.deleted == 0) {
            "没有可清理的内容"
        } else {
            "已清理 ${result.deleted} 个文件，释放 ${Formatter.formatShortFileSize(graph.app, result.bytes)}"
        }
    }

    /** 返回 null 表示已保存 */
    fun applySettings(deviceName: String, port: Int): String? {
        val portChanged = port != settings.value.port
        if (!graph.settings.update { it.copy(deviceName = deviceName, port = port) }) {
            return "设备名不能为空，端口需在 1 到 65535 之间。"
        }
        if (portChanged) graph.restartServer()
        return null
    }

    fun regenerateToken() = graph.settings.regenerateToken()

    /** 本机在 Tailscale 网络里的地址，设置页提示用户对方该填什么 */
    fun ownAddresses(): List<String> = runCatching {
        NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()
            .flatMap { it.inetAddresses.toList() }
            .filter { NetPolicy.isTailscaleAddress(it.hostAddress ?: "") }
            .map { Peer.bracketed(NetPolicy.canonicalAddress(it.hostAddress)) + ":" + settings.value.port }
    }.getOrDefault(emptyList())

    private fun copyIntoPending(uri: Uri): PendingAttachment? = try {
        val resolver = graph.app.contentResolver
        var name: String? = null
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (cursor.moveToFirst() && nameIndex >= 0 && !cursor.isNull(nameIndex)) name = cursor.getString(nameIndex)
        }
        val target = graph.newPendingFile()
        resolver.openInputStream(uri)?.use { input -> target.outputStream().use { input.copyTo(it) } }
            ?: throw IOException("打不开所选文件")
        PendingAttachment(
            id = newId(),
            file = target,
            name = name ?: uri.lastPathSegment ?: "文件",
            size = target.length(),
            mimeType = resolver.getType(uri) ?: "application/octet-stream",
        )
    } catch (unreadable: IOException) {
        null
    } catch (unreadable: SecurityException) {
        null
    }
}
