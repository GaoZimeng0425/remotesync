package dev.local.remotesync.data

import java.io.File

/** 落在 filesDir 下的各个位置 */
class AppPaths(val root: File) {
    val peersFile = File(root, "peers.json")
    /** 文件上传过程中写一半的地方；上传完成会被挪进 receivedDirectory */
    val incomingDirectory = File(root, "incoming")
    val receivedDirectory = File(root, "received")
    /** 用户选进来的待发送文件先拷到这里，之后重试不依赖系统文件选择器给的临时授权 */
    val outgoingDirectory = File(root, "outgoing")

    /** 建目录，并清掉上次异常退出留下的半截文件 */
    fun prepare() {
        listOf(root, incomingDirectory, receivedDirectory, outgoingDirectory).forEach { it.mkdirs() }
        incomingDirectory.listFiles()
            ?.filter { it.isFile && it.name.endsWith(".part") }
            ?.forEach { it.delete() }
    }
}
