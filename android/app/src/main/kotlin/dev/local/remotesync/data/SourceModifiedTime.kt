package dev.local.remotesync.data

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.MediaStore
import java.io.File

/** 一个地址上的内容最后是什么时候改的，Unix 毫秒；查不到是 0。文档提供方给毫秒，媒体库给秒 */
fun ContentResolver.modifiedTime(uri: Uri): Long {
    if (uri.scheme == "file") return File(uri.path ?: return 0).lastModified()
    columnValue(uri, DocumentsContract.Document.COLUMN_LAST_MODIFIED)?.let { return it }
    return columnValue(uri, MediaStore.MediaColumns.DATE_MODIFIED)?.let { it * 1000 } ?: 0
}

/** 游标第一行里这一列的值；没有这一列、行是空的、值不大于 0、查询抛错都算查不到 */
private fun ContentResolver.columnValue(uri: Uri, column: String): Long? = try {
    query(uri, arrayOf(column), null, null, null)?.use { cursor ->
        val index = cursor.getColumnIndex(column)
        if (index >= 0 && cursor.moveToFirst() && !cursor.isNull(index)) {
            cursor.getLong(index).takeIf { it > 0 }
        } else {
            null
        }
    }
} catch (broken: Exception) {
    null
}
