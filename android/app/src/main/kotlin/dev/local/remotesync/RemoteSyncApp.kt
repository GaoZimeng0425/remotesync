package dev.local.remotesync

import android.app.Application
import android.content.Context
import dev.local.remotesync.data.AppPaths
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageArchive
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.SettingsStore
import dev.local.remotesync.data.displayName
import dev.local.remotesync.data.SqliteMessageStore
import dev.local.remotesync.data.newId
import dev.local.remotesync.data.anyLink
import dev.local.remotesync.data.systemLink
import dev.local.remotesync.media.MediaStoreScreenshots
import dev.local.remotesync.media.PhotoPermission
import dev.local.remotesync.net.Announcer
import dev.local.remotesync.net.PairingCoordinator
import dev.local.remotesync.net.PeerRoutes
import dev.local.remotesync.net.ReceiveServer
import dev.local.remotesync.net.Receiver
import dev.local.remotesync.net.Sender
import dev.local.remotesync.service.Notifications
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

class RemoteSyncApp : Application() {
    val graph: Graph by lazy { Graph(this) }
}

/** 进程级的装配：界面和前台服务共用同一份存储、同一个接收服务端 */
class Graph(context: Context) {
    val app: Context = context.applicationContext
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    val paths = AppPaths(app.filesDir).also { it.prepare() }

    /** 界面挑进来还没发出的文件先放这里，进程没了它们也就没用了 */
    private val pendingDirectory = File(app.cacheDir, "pending").apply {
        deleteRecursively()
        mkdirs()
    }

    fun newPendingFile(): File = File(pendingDirectory, newId())
    val settings = SettingsStore(app)
    val peers = PeerStore(paths.peersFile)
    val messages: MessageArchive = SqliteMessageStore(app)
    val notifications = Notifications(app)
    val link = systemLink(app)

    /** 发送、打招呼和配对共用一份，刚走通的地址大家都接着用 */
    val peerRoutes = PeerRoutes(ownAddresses = { link.ownAddresses.map { it.address } })

    /** 界面在前台时才可能弹配对确认框 */
    private val foregroundActivities = AtomicInteger()
    val pairing = PairingCoordinator { foregroundActivities.get() > 0 }
    val receiver = Receiver(settings, peers, messages, paths).apply {
        pairApprover = pairing
        ownAddresses = peerRoutes.ownAddresses
    }
    val server = ReceiveServer(
        listenPort = { settings.config.port },
        routes = receiver.routes,
        incomingDirectory = paths.incomingDirectory,
        admission = { anyLink },
    )
    val sender = Sender(
        peers,
        messages,
        paths,
        scope,
        ownToken = { settings.config.token },
        routes = peerRoutes,
        link = link,
    )
    val announcer = Announcer(peers, ownToken = { settings.config.token }, routes = peerRoutes)

    init {
        // 取截图的三个端点靠这三样干活，sender 建好了才能接
        receiver.screenshotsEnabled = { settings.screenshotsAllowed.value && PhotoPermission.granted(app) }
        receiver.screenshotSource = MediaStoreScreenshots(app.contentResolver)
        receiver.sendScreenshot = { screenshot, peerId ->
            val pending = newPendingFile()
            // 拷到一半出错时副本已经清掉了
            if (receiver.screenshotSource?.copyOriginal(screenshot.id, pending) != true) throw ProtocolError.NotFound
            sender.sendFile(pending, screenshot.fileName, screenshot.mimeType, peerId).id
        }
    }

    private val hooked = AtomicBoolean()

    fun onActivityStarted() = foregroundActivities.incrementAndGet()

    fun onActivityStopped() = foregroundActivities.decrementAndGet()

    val isForeground: Boolean
        get() = foregroundActivities.get() > 0

    /** 前台服务每次被拉起都会调用，重复调用没有副作用 */
    fun start() {
        val firstStart = hooked.compareAndSet(false, true)
        if (firstStart) {
            receiver.onReceived = { message ->
                scope.launch { if (!isForeground) notify(message) }
            }
        }
        scope.launch {
            server.start()
            // 重投只补进程重启前没发完的。服务每被拉起一次都投的话，还在传的会被并发再传一份
            if (firstStart) sender.requeueInterrupted()
        }
    }

    fun stop() {
        scope.launch { server.stop() }
    }

    /** 打招呼一轮（SPEC §4.3）。前台服务被拉起和默认网络恢复时各调一次，失败不用管 */
    fun announce() {
        scope.launch { announcer.announce() }
    }

    /** 改了端口之后调用 */
    fun restartServer() {
        scope.launch {
            server.stop()
            server.start()
        }
    }

    private fun notify(message: Message) {
        notifications.showMessage(peers.peer(message.peerId)?.displayName ?: "未知设备", message)
    }
}
