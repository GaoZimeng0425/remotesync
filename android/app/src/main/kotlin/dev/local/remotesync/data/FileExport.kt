package dev.local.remotesync.data

import java.io.File
import java.io.IOException
import java.io.OutputStream

/** 应用外面的一个能写的位置：系统保存框选的地方，或者相册里新建的一行 */
interface ExportTarget {
    /** 打开输出流。打不开就抛异常或者返回 null */
    fun open(): OutputStream?

    /** 写完以后的收尾。没写完不会调到它 */
    fun finish() {}

    /** 撤掉这个位置上写了的东西。写坏了才调 */
    fun abort()
}

/** 把 [source] 原样写进 [target]。哪一步断了都先撤掉写了一半的，再把异常抛给调用方去说给用户听 */
fun exportFile(source: File, target: ExportTarget) {
    try {
        // 流要在收尾之前关掉：系统给的位置有的要等流关了才算写完
        val out = target.open() ?: throw IOException("打不开要写入的位置")
        out.use { source.inputStream().use { it.copyTo(out) } }
        target.finish()
    } catch (broken: Exception) {
        runCatching { target.abort() }
        throw broken
    }
}
