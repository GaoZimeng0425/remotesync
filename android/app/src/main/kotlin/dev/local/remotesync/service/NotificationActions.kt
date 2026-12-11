package dev.local.remotesync.service

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import dev.local.remotesync.RemoteSyncApp
import dev.local.remotesync.data.MessageDirection
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

/** 新消息通知上的「复制」：把全文放进剪贴板并收掉通知，任何情况下都不启动界面 */
class NotificationActions : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_COPY) return
        val peerId = intent.getStringExtra(EXTRA_PEER_ID) ?: return
        val messageId = intent.getStringExtra(EXTRA_MESSAGE_ID) ?: return
        // 进程可能是为这次点击才拉起来的，装配和读库都不该压在主线程上，用 goAsync 把这次投递撑到读完
        val delivery = goAsync()
        CoroutineScope(Dispatchers.IO).launch {
            try {
                copy(context, peerId, messageId)
            } finally {
                delivery.finish()
            }
        }
    }

    /** 只认还收着的那条，对端和正文都要对得上；对不上就只收通知 */
    private suspend fun copy(context: Context, peerId: String, messageId: String) {
        val message = try {
            (context.applicationContext as RemoteSyncApp).graph.messages.find(messageId, MessageDirection.RECEIVED)
        } catch (stopped: CancellationException) {
            throw stopped
        } catch (broken: Exception) {
            // 读不出来就当这条消息已经不在了，别让点一下通知把应用带崩
            null
        }
        if (message != null && message.peerId == peerId && !message.text.isNullOrEmpty()) {
            // 接收器不在组合里，用不了 rememberTextCopier，这里直接写系统剪贴板
            context.getSystemService(ClipboardManager::class.java)
                .setPrimaryClip(ClipData.newPlainText("RemoteSync", message.text))
        }
        context.getSystemService(NotificationManager::class.java).cancel(messageId.hashCode())
    }

    companion object {
        const val ACTION_COPY = "dev.local.remotesync.action.NOTICE_COPY"
        const val EXTRA_PEER_ID = "peer_id"
        const val EXTRA_MESSAGE_ID = "message_id"
    }
}
