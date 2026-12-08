package dev.local.remotesync.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/** 移除一台设备。顺序是文件、会话、对端：哪一步存不下来都停住，对端还留在列表里，再移除一次能接着做完 */
object PeerRemoval {
    /** 返回没删掉的文件所在的目录。文件删不掉不挡住移除，由界面告诉用户 */
    suspend fun remove(peer: Peer, peers: PeerStore, messages: MessageArchive): List<File> = withContext(Dispatchers.IO) {
        val left = ArrayList<File>()
        for (message in messages.messages(peer.id).filter { it.direction == MessageDirection.RECEIVED }) {
            val directory = message.filePath?.let(::File)?.parentFile ?: continue
            // 上一次没删掉的这一次已经不在了，不算
            if (!directory.deleteRecursively() && directory.exists()) left += directory
        }
        messages.removeAll(peer.id)
        peers.remove(peer.id)
        left
    }
}
