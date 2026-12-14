package dev.local.remotesync.ui

import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.text.format.Formatter
import androidx.core.content.FileProvider
import androidx.compose.foundation.text.input.TextFieldState
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import dev.local.remotesync.Graph
import dev.local.remotesync.data.AddressInput
import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.NetworkLink
import dev.local.remotesync.data.link
import dev.local.remotesync.data.FailureText
import dev.local.remotesync.data.LinkAddresses
import dev.local.remotesync.data.LocalConfig
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageRemoval
import dev.local.remotesync.data.NetPolicy
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerAlias
import dev.local.remotesync.data.PeerRemoval
import dev.local.remotesync.data.TransferSample
import dev.local.remotesync.data.displayName
import dev.local.remotesync.data.exportFile
import dev.local.remotesync.data.modifiedTime
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.PairingCoordinator
import dev.local.remotesync.net.PeerClient
import dev.local.remotesync.data.SendFailure
import dev.local.remotesync.media.PhotoPermission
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
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException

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

/** 弹给用户看的一句话：做成了什么、还剩什么没做干净 */
data class ActionNotice(val title: String, val text: String)

class AppViewModel(
    private val graph: Graph,
    /** 本机网卡上的地址。生产里现读系统，测试里注入定死的 */
    private val links: () -> LinkAddresses = { LinkAddresses.read(graph.app) },
) : ViewModel() {
    val peers: StateFlow<List<Peer>> = graph.peers.peers
    val settings: StateFlow<LocalConfig> = graph.settings.configFlow
    val serverState: StateFlow<ServerState> = graph.server.state
    val pendingPairing: StateFlow<PairingCoordinator.Pending?> = graph.pairing.pending
    val progress: StateFlow<Map<String, TransferSample>> = graph.sender.progress
    val screenshotsAllowed: StateFlow<Boolean> = graph.settings.screenshotsAllowed
    val enterToSend: StateFlow<Boolean> = graph.settings.enterToSend
    val connectionMode: StateFlow<ConnectionMode> = graph.settings.connectionMode

    // 附件按会话分桶：为甲挑的文件不会跟着切到乙的会话里被发出去
    private val attachmentBuckets = MutableStateFlow<Map<String, List<PendingAttachment>>>(emptyMap())
    private val composerErrors = MutableStateFlow<Map<String, String>>(emptyMap())
    // 分享进来待并入输入框的文字，同样按会话分桶，ChatPane 组合时取走
    private val sharedTexts = MutableStateFlow<Map<String, String>>(emptyMap())
    // 输入到一半的文字按会话各留各的（SPEC §5.5），只在进程里，不落盘；只在主线程上读写
    private val drafts = mutableMapOf<String, TextFieldState>()
    private val selectedPeerId = MutableStateFlow(graph.peers.peers.value.firstOrNull()?.id)
    private val pairingError = MutableStateFlow<String?>(null)
    private val isPairing = MutableStateFlow(false)

    /** 每成功配对一次加一，界面靠它关掉添加页 */
    private val pairedCount = MutableStateFlow(0)

    /** 移除设备没移除干净时，弹给用户看的一句话 */
    private val removalNoticeText = MutableStateFlow<String?>(null)

    /** 改名没存下来时，弹给用户看的一句话 */
    private val renameNoticeText = MutableStateFlow<String?>(null)

    /** 删消息或清空会话没做干净时，弹给用户看的一句话 */
    private val deleteNoticeText = MutableStateFlow<ActionNotice?>(null)

    /** 「保存到…」在系统的保存框里选好位置以后，要写出去的那条消息 */
    private val exporting = MutableStateFlow<Message?>(null)

    /** 对收到的文件做完一件事以后说的一句提示。ChatPane 取走就清掉 */
    private val fileNotices = MutableStateFlow<String?>(null)

    val attachments: StateFlow<Map<String, List<PendingAttachment>>> = attachmentBuckets.asStateFlow()
    val sharedText: StateFlow<Map<String, String>> = sharedTexts.asStateFlow()
    val composerError: StateFlow<Map<String, String>> = composerErrors.asStateFlow()
    val selected: StateFlow<String?> = selectedPeerId.asStateFlow()
    val pairingFailure: StateFlow<String?> = pairingError.asStateFlow()
    val pairingInProgress: StateFlow<Boolean> = isPairing.asStateFlow()
    val paired: StateFlow<Int> = pairedCount.asStateFlow()
    val removalNotice: StateFlow<String?> = removalNoticeText.asStateFlow()
    val renameNotice: StateFlow<String?> = renameNoticeText.asStateFlow()
    val deleteNotice: StateFlow<ActionNotice?> = deleteNoticeText.asStateFlow()
    val fileNotice: StateFlow<String?> = fileNotices.asStateFlow()

    val rows: StateFlow<List<PeerRow>> = combine(peers, graph.messages.changes) { list, _ ->
        val latest = graph.messages.latestForEachPeer()
        list.map { PeerRow(it, latest[it.id]) }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())

    fun messages(peerId: String): Flow<List<Message>> = graph.messages.watch(peerId)

    fun select(peerId: String) {
        selectedPeerId.value = peerId
    }

    fun draft(peerId: String): TextFieldState = drafts.getOrPut(peerId) { TextFieldState() }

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
                pairingError.value =
                    if (broken is SendFailure) FailureText.describe(broken, host = host, link = graph.settings.connectionMode.value.link(links))
                    else "无法发起配对：$broken"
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
                drafts.remove(peer.id)
                if (selectedPeerId.value == peer.id) selectedPeerId.value = graph.peers.peers.value.firstOrNull()?.id
                if (left.isEmpty()) {
                    null
                } else {
                    "已移除「${peer.displayName}」，但有 ${left.size} 个收到的文件没删掉，仍占着一点存储空间，不影响使用。"
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (broken: Exception) {
                "没能移除「${peer.displayName}」：${broken.message ?: broken.javaClass.simpleName}。这台设备还留在列表里，可以稍后再试一次。"
            }
        }
    }

    fun dismissRemovalNotice() {
        removalNoticeText.value = null
    }

    /** 改本机别名，输入只有空白时清掉。存不下来时名字不动，只说一句（SPEC §5.5「设备改名」） */
    fun renamePeer(peer: Peer, input: String) {
        viewModelScope.launch {
            renameNoticeText.value = try {
                withContext(Dispatchers.IO) { graph.peers.rename(peer.id, PeerAlias.normalize(input)) }
                null
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (broken: Exception) {
                "名字没能保存下来：${broken.message ?: broken.javaClass.simpleName}。可以稍后再试一次。"
            }
        }
    }

    fun dismissRenameNotice() {
        renameNoticeText.value = null
    }

    /** 删掉一条消息和它带的文件。气泡消失就是反馈，只有没删干净才说一句。还在路上的不动 */
    fun deleteMessage(message: Message) {
        if (message.isOnTheWay) return
        viewModelScope.launch {
            deleteNoticeText.value = try {
                val left = withContext(Dispatchers.IO) { MessageRemoval.remove(listOf(message), graph.messages) }
                if (left.isEmpty()) {
                    null
                } else {
                    ActionNotice("删除消息", "消息已删除，但它的文件没删掉，仍占着一点存储空间，不影响使用。")
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (broken: Exception) {
                ActionNotice("删除消息", "没能删除这条消息：${broken.message ?: broken.javaClass.simpleName}。它还留在会话里，可以稍后再试一次。")
            }
        }
    }

    /** 取消还在路上的一个文件：记录删掉、传输停下，气泡消失就是反馈（SPEC §4.3）。没取消成才说一句 */
    fun cancelSend(message: Message) {
        if (message.kind != MessageKind.FILE || !message.isOnTheWay) return
        viewModelScope.launch {
            deleteNoticeText.value = try {
                withContext(Dispatchers.IO) { graph.sender.cancelSend(message) }
                null
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (broken: Exception) {
                ActionNotice("取消发送", "没能取消发送：${broken.message ?: broken.javaClass.simpleName}。它还在发送，可以稍后再试一次。")
            }
        }
    }

    /** 清空本机上这个会话：能删的消息和文件都删掉，还在路上的留着 */
    fun clearConversation(peerId: String) {
        viewModelScope.launch {
            deleteNoticeText.value = try {
                val removable = graph.messages.messages(peerId).filterNot { it.isOnTheWay }
                val left = withContext(Dispatchers.IO) { MessageRemoval.remove(removable, graph.messages) }
                if (left.isEmpty()) {
                    null
                } else {
                    ActionNotice("清空会话", "已清空会话，但有 ${left.size} 个文件没删掉，仍占着一点存储空间，不影响使用。")
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (broken: Exception) {
                ActionNotice("清空会话", "没能清空会话：${broken.message ?: broken.javaClass.simpleName}。消息还留在会话里，可以稍后再试一次。")
            }
        }
    }

    fun dismissDeleteNotice() {
        deleteNoticeText.value = null
    }

    // MARK: - 文件与设置

    /** 用系统应用打开一条消息里的文件。文件已经不在了就返回 null */
    fun openIntent(message: Message): Intent? {
        val file = fileOf(message) ?: return null
        return Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(contentUri(file), message.mimeType ?: "*/*")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
    }

    /** 文件还在不在。收到的文件没了以后，对它的操作都不给，只提示 */
    fun fileExists(message: Message): Boolean = fileOf(message) != null

    /** 系统放没放行「安装未知应用」。没放行时安装器会拒收 */
    fun canInstallApps(): Boolean = graph.app.packageManager.canRequestPackageInstalls()

    /** 把一条消息里的安装包交给系统安装器，装不装由它问用户。文件已经不在了就返回 null */
    fun installIntent(message: Message): Intent? {
        val file = fileOf(message) ?: return null
        return Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(contentUri(file), "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }

    /** 把一条消息里的文件交给别的应用去分享。文件已经不在了就返回 null */
    fun shareIntent(message: Message): Intent? {
        val file = fileOf(message) ?: return null
        return Intent(Intent.ACTION_SEND).apply {
            type = message.mimeType ?: "*/*"
            putExtra(Intent.EXTRA_STREAM, contentUri(file))
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }

    /** 「保存到…」：让系统问用户存在哪，选好以后由 [finishExport] 写出去。文件已经不在了就返回 null */
    fun startExport(message: Message): Intent? {
        val file = fileOf(message) ?: return null
        exporting.value = message
        return Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = message.mimeType ?: "*/*"
            putExtra(Intent.EXTRA_TITLE, file.name)
        }
    }

    /** 系统的保存框关掉了。[destination] 是用户选的位置，取消时是 null */
    fun finishExport(destination: Uri?) {
        val message = exporting.value
        exporting.value = null
        if (message == null || destination == null) return
        val file = fileOf(message) ?: return fileGone()
        val resolver = graph.app.contentResolver
        writeOut(
            success = "已保存「${file.name}」",
            failure = { "没能保存「${file.name}」：$it。可以换一个位置再试。" },
        ) { exportFile(file, documentTarget(resolver, destination)) }
    }

    /** 收到的图片存进相册 */
    fun saveToGallery(message: Message) {
        val file = fileOf(message) ?: return fileGone()
        val resolver = graph.app.contentResolver
        val mime = message.mimeType ?: "image/*"
        writeOut(
            success = "已存进相册",
            failure = { "没能存进相册：$it。可以再试一次。" },
        ) { exportFile(file, galleryTarget(resolver, file.name, mime)) }
    }

    /** 取走并清掉那句提示，保证同一句只说一遍 */
    fun takeFileNotice(): String? {
        val text = fileNotices.value
        fileNotices.value = null
        return text
    }

    /** 在后台把文件写出去，成没成都说一句 */
    private fun writeOut(success: String, failure: (String) -> String, write: () -> Unit) {
        viewModelScope.launch {
            val notice = try {
                withContext(Dispatchers.IO) { write() }
                success
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (broken: Exception) {
                failure(broken.message ?: broken.javaClass.simpleName)
            }
            fileNotices.value = notice
        }
    }

    private fun fileGone() {
        fileNotices.value = "文件已经不在了"
    }

    private fun fileOf(message: Message): File? = message.filePath?.let(::File)?.takeIf { it.isFile }

    private fun contentUri(file: File): Uri =
        FileProvider.getUriForFile(graph.app, "${graph.app.packageName}.files", file)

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

    fun setScreenshotsAllowed(allowed: Boolean) = graph.settings.setScreenshotsAllowed(allowed)

    fun setEnterToSend(allowed: Boolean) = graph.settings.setEnterToSend(allowed)

    fun setConnectionMode(mode: ConnectionMode) = graph.settings.setConnectionMode(mode)

    /** 有没有读照片的权限。没有它取截图的端点用不了 */
    fun canReadPhotos(): Boolean = PhotoPermission.granted(graph.app)

    /** 此刻的链路。设置页和添加页的本机地址、提示都问它；连接方式一换它就换（SPEC §3.6、§4「链路」） */
    val networkLink: StateFlow<NetworkLink> = graph.settings.connectionMode
        .map { it.link(links) }
        .stateIn(viewModelScope, SharingStarted.Eagerly, graph.settings.connectionMode.value.link(links))

    /** 本机在当前这种网上的地址，设置页提示用户对方该填什么 */
    fun ownAddresses(): List<String> =
        networkLink.value.ownAddresses.map { Peer.bracketed(NetPolicy.canonicalAddress(it)) + ":" + settings.value.port }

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
        // 暂存文件带着原来的修改时间，发出去以后对方看到的才不变；查不到就算了
        val modifiedAt = resolver.modifiedTime(uri)
        if (modifiedAt > 0) target.setLastModified(modifiedAt)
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
