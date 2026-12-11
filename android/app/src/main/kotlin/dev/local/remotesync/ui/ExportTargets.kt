package dev.local.remotesync.ui

import android.content.ContentResolver
import android.content.ContentValues
import android.net.Uri
import android.provider.MediaStore
import dev.local.remotesync.data.ExportTarget
import java.io.IOException

/** 系统保存框选出来的位置。没写完就删掉这次新建的文件 */
fun documentTarget(resolver: ContentResolver, uri: Uri): ExportTarget = object : ExportTarget {
    override fun open() = resolver.openOutputStream(uri)

    override fun abort() {
        resolver.delete(uri, null, null)
    }
}

/** 相册里新建的一行，落在相册的 RemoteSync 文件夹。建好时先标成还在写，写完相册才看得到，写坏了就删掉这一行 */
fun galleryTarget(resolver: ContentResolver, name: String, mime: String): ExportTarget {
    val row = ContentValues().apply {
        put(MediaStore.MediaColumns.DISPLAY_NAME, name)
        put(MediaStore.MediaColumns.MIME_TYPE, mime)
        put(MediaStore.MediaColumns.RELATIVE_PATH, "Pictures/RemoteSync")
        put(MediaStore.MediaColumns.IS_PENDING, 1)
    }
    val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, row) ?: throw IOException("相册没有给出位置")
    return object : ExportTarget {
        override fun open() = resolver.openOutputStream(uri)

        override fun finish() {
            val written = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
            // 没改成「写完了」的行相册不显示，文件等于没存进去
            if (resolver.update(uri, written, null, null) == 0) throw IOException("相册没有记下这个文件")
        }

        override fun abort() {
            resolver.delete(uri, null, null)
        }
    }
}
