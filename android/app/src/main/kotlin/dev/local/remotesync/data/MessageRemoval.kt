package dev.local.remotesync.data

import java.io.File

/** 删掉一组消息和它们带着的文件。顺序是文件、记录：记录存不下来就抛出去，文件已经删了的不恢复 */
object MessageRemoval {
    /** 返回没删掉的文件所在的目录。文件删不掉不挡住删除，由界面告诉用户 */
    suspend fun remove(messages: List<Message>, store: MessageArchive): List<File> {
        val left = ArrayList<File>()
        for (message in messages) {
            val directory = message.filePath?.let(::File)?.parentFile ?: continue
            // 上一次没删掉的这一次已经不在了，不算
            if (!directory.deleteRecursively() && directory.exists()) left += directory
        }
        store.remove(messages)
        return left
    }
}
