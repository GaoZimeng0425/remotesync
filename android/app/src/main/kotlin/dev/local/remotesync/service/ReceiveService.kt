package dev.local.remotesync.service

import android.app.Service
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.core.app.ServiceCompat
import dev.local.remotesync.Graph
import dev.local.remotesync.RemoteSyncApp
import dev.local.remotesync.net.ServerState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch

/** 常驻的前台服务。它本身不干活，只给进程换来不被系统随时回收的待遇，好让接收服务端一直听着 */
class ReceiveService : Service() {
    private val graph: Graph
        get() = (application as RemoteSyncApp).graph

    private var observer: Job? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        // 系统给的前台时限只有几秒，先把通知挂上
        updateStatus(graph.server.state.value)
        // startForeground 要在主线程调
        observer = graph.scope.launch(Dispatchers.Main) { graph.server.state.collect { updateStatus(it) } }
        // 默认网络的回调触发打招呼（SPEC §4.3）：注册时系统立刻对当前默认网络补发一次 onAvailable，
        // 就是服务起来那一轮，之后默认网络变了再各发一轮。注册不上时启动那一轮由 onStartCommand 补，服务销毁时注销
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                graph.announce()
            }
        }
        runCatching {
            val manager = getSystemService(ConnectivityManager::class.java)
            if (manager != null) {
                manager.registerDefaultNetworkCallback(callback)
                networkCallback = callback
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        graph.start()
        // 回调没注册上（拿不到 ConnectivityManager 或注册失败）就没有系统补发的那一次，启动那一轮在这里补
        if (networkCallback == null) graph.announce()
        return START_STICKY
    }

    private fun updateStatus(state: ServerState) {
        val label = if (state is ServerState.Stopped) "正在开始接收…" else state.label
        val notification = graph.notifications.status(label)
        // 服务类型是 Android 14 才引入的概念，更早的系统只认清单里的声明
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
        } else {
            0
        }
        ServiceCompat.startForeground(this, Notifications.STATUS_NOTIFICATION_ID, notification, type)
    }

    override fun onDestroy() {
        observer?.cancel()
        networkCallback?.let { callback -> runCatching { getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(callback) } }
        networkCallback = null
        // 服务被停就不再接收
        graph.stop()
        super.onDestroy()
    }
}
