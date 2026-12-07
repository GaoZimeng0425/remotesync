package dev.local.remotesync.service

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import dev.local.remotesync.MainActivity
import dev.local.remotesync.R
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageKind

class Notifications(private val context: Context) {
    private val manager = NotificationManagerCompat.from(context)

    init {
        val system = context.getSystemService(NotificationManager::class.java)
        system.createNotificationChannel(
            NotificationChannel(STATUS_CHANNEL, "接收状态", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) }
        )
        system.createNotificationChannel(NotificationChannel(MESSAGE_CHANNEL, "新消息", NotificationManager.IMPORTANCE_HIGH))
    }

    /** 前台服务常驻的那一条 */
    fun status(title: String): Notification = NotificationCompat.Builder(context, STATUS_CHANNEL)
        .setSmallIcon(R.drawable.ic_stat_remotesync)
        .setContentTitle(title)
        .setContentText("点开查看会话")
        .setContentIntent(open(peerId = null, request = 0))
        .setOngoing(true)
        .setOnlyAlertOnce(true)
        .setSilent(true)
        .setCategory(NotificationCompat.CATEGORY_SERVICE)
        .setPriority(NotificationCompat.PRIORITY_LOW)
        .build()

    fun showMessage(peerName: String, message: Message) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        if (!manager.areNotificationsEnabled()) return
        val text = if (message.kind == MessageKind.FILE) "发来一个文件：${message.fileName ?: "文件"}" else message.text.orEmpty()
        val notification = NotificationCompat.Builder(context, MESSAGE_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_remotesync)
            .setContentTitle(peerName)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setContentIntent(open(message.peerId, message.id.hashCode()))
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .build()
        manager.notify(message.id.hashCode(), notification)
    }

    private fun open(peerId: String?, request: Int): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            peerId?.let { putExtra(MainActivity.EXTRA_PEER_ID, it) }
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(
            context, request, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    companion object {
        const val STATUS_CHANNEL = "status"
        const val MESSAGE_CHANNEL = "messages"
        const val STATUS_NOTIFICATION_ID = 1
    }
}
