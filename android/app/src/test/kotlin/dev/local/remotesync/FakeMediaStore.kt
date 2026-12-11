package dev.local.remotesync

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.pm.ProviderInfo
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import org.robolectric.shadows.ShadowContentResolver
import java.io.File
import java.io.FileNotFoundException

/**
 * 假的媒体库：只实现截图查询用得到的那部分。条件和排序照实求值，认不出的形状直接让用例失败。
 * registerProviderInternal 之后必须 attachInfo 挂上清单信息，openInputStream 才认这个 authority。
 */
internal class FakeMediaStore(private val host: Context) : ContentProvider() {

    data class Row(
        val id: Long,
        val file: File,
        val name: String,
        val mime: String,
        val size: Long,
        val dateTaken: Long,
        val dateAdded: Long,
        val path: String,
        val width: Int,
        val height: Int,
        /** 库里的修改时间，秒。0 是没有这一列 */
        val dateModified: Long = 0,
    )

    private val rows = mutableListOf<Row>()

    fun add(row: Row) {
        rows.add(row)
    }

    fun attach() {
        ShadowContentResolver.registerProviderInternal("media", this)
        attachInfo(
            host,
            ProviderInfo().apply {
                authority = "media"
                packageName = host.packageName
                exported = true
                name = "media"
            },
        )
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor {
        val columns = projection ?: arrayOf(MediaStore.MediaColumns._ID)
        val matched = rows.filter { it.matches(selection, selectionArgs.orEmpty().iterator()) }.sortedWith(order(sortOrder))
        val cursor = MatrixCursor(columns)
        for (row in matched) cursor.addRow(columns.map { valueOf(row, it) })
        return cursor
    }

    /** 只认「列 运算符 ?」用 AND、OR 连起来、括号最多一层的条件 */
    private fun Row.matches(selection: String?, args: Iterator<String>): Boolean {
        if (selection == null) return true
        return selection.split(" AND ").all { side ->
            side.trim().removePrefix("(").removeSuffix(")").split(" OR ").any { clause ->
                val parts = clause.trim().split(' ')
                require(parts.size == 3 && parts[2] == "?" && '(' !in clause && ')' !in clause) {
                    "假媒体库不认得这个条件：$selection"
                }
                compareWith(parts[0], parts[1], args.next())
            }
        }
    }

    /** 运算符只认等号和「前缀加 %」的 LIKE */
    private fun Row.compareWith(column: String, operator: String, arg: String): Boolean {
        val value = valueOf(this, column) ?: return false
        return when (operator) {
            "=" -> value.toString() == arg
            "LIKE" -> {
                require(arg.endsWith("%")) { "假媒体库只认前缀匹配：$arg" }
                value.toString().startsWith(arg.dropLast(1))
            }
            else -> throw IllegalArgumentException("假媒体库不认得这个运算符：$operator")
        }
    }

    private val sortable = setOf(MediaStore.Images.Media.DATE_TAKEN, MediaStore.MediaColumns._ID)

    /** 排序照字面执行。没给排序就按入库的先后，和真的媒体库一样不保证顺序 */
    private fun order(sortOrder: String?): Comparator<Row> {
        var result = Comparator<Row> { _, _ -> 0 }
        for (step in sortOrder?.split(", ").orEmpty()) {
            val parts = step.trim().split(' ')
            require(parts.size == 2 && parts[1] == "DESC" && parts[0] in sortable) { "假媒体库不认得这个排序：$sortOrder" }
            val column = parts[0]
            result = result.then(Comparator<Row> { a, b -> (valueOf(b, column) as Long).compareTo(valueOf(a, column) as Long) })
        }
        return result
    }

    private fun valueOf(row: Row, column: String): Any? = when (column) {
        MediaStore.MediaColumns._ID -> row.id
        MediaStore.MediaColumns.DISPLAY_NAME -> row.name
        MediaStore.MediaColumns.SIZE -> row.size
        MediaStore.Images.Media.DATE_TAKEN -> row.dateTaken
        MediaStore.MediaColumns.DATE_ADDED -> row.dateAdded
        MediaStore.MediaColumns.DATE_MODIFIED -> row.dateModified.takeIf { it != 0L }
        MediaStore.MediaColumns.WIDTH -> row.width
        MediaStore.MediaColumns.HEIGHT -> row.height
        MediaStore.MediaColumns.MIME_TYPE -> row.mime
        MediaStore.MediaColumns.RELATIVE_PATH -> row.path
        else -> null
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val id = uri.lastPathSegment?.toLongOrNull() ?: throw FileNotFoundException("没有这一行：$uri")
        val row = rows.firstOrNull { it.id == id } ?: throw FileNotFoundException("没有这一行：$uri")
        return ParcelFileDescriptor.open(row.file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun onCreate(): Boolean = true

    override fun getType(uri: Uri): String? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
}
