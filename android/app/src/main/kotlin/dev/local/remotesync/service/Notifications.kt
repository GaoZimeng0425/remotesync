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

internal enum class NoticeButton { COPY, OPEN }

/** 新消息通知上那一个按钮（SPEC §4.3）：文字是「复制」，文件是「打开」 */
internal fun Message.noticeButton(): NoticeButton =
    if (kind == MessageKind.TEXT) NoticeButton.COPY else NoticeButton.OPEN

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
        val builder = NotificationCompat.Builder(context, MESSAGE_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_remotesync)
            .setContentTitle(peerName)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setContentIntent(open(message.peerId, message.id.hashCode()))
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
        when (message.noticeButton()) {
            NoticeButton.COPY -> builder.addAction(
                R.drawable.ic_notification_copy, "复制", copy(message.peerId, message.id, message.id.hashCode()),
            )
            NoticeButton.OPEN -> builder.addAction(
                R.drawable.ic_notification_open, "打开", openFile(message.peerId, message.id, message.id.hashCode()),
            )
        }
        manager.notify(message.id.hashCode(), builder.build())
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

    /** 「打开」进主界面，由它按点气泡的同一条路把文件打开 */
    private fun openFile(peerId: String, messageId: String, request: Int): PendingIntent {
        val intent = Intent(MainActivity.ACTION_OPEN_FILE)
            .setClassName(context, MainActivity::class.java.name)
            .putExtra(MainActivity.EXTRA_PEER_ID, peerId)
            .putExtra(MainActivity.EXTRA_MESSAGE_ID, messageId)
            .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        return PendingIntent.getActivity(
            context, request, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    /** 「复制」走广播收场，不打开任何界面 */
    private fun copy(peerId: String, messageId: String, request: Int): PendingIntent {
        val intent = Intent(context, NotificationActions::class.java)
            .setAction(NotificationActions.ACTION_COPY)
            .putExtra(NotificationActions.EXTRA_PEER_ID, peerId)
            .putExtra(NotificationActions.EXTRA_MESSAGE_ID, messageId)
        return PendingIntent.getBroadcast(
            context, request, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    companion object {
        const val STATUS_CHANNEL = "status"
        const val MESSAGE_CHANNEL = "messages"
        const val STATUS_NOTIFICATION_ID = 1
    }
}
