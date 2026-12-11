package dev.local.remotesync.media

import android.Manifest
import android.content.ContentResolver
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import androidx.core.graphics.scale
import dev.local.remotesync.data.Screenshot
import dev.local.remotesync.data.ScreenshotQuery
import dev.local.remotesync.data.ScreenshotSource
import dev.local.remotesync.data.ScreenshotThumbnail
import dev.local.remotesync.data.modifiedTime
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream

/** 媒体库里 DCIM/Screenshots 与 Pictures/Screenshots 下的图片（SPEC §3.4 取截图） */
class MediaStoreScreenshots(private val resolver: ContentResolver) : ScreenshotSource {

    override suspend fun recent(): List<Screenshot> = withContext(Dispatchers.IO) {
        val screenshots = ArrayList<Screenshot>()
        resolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            projection,
            ScreenshotQuery.selection,
            ScreenshotQuery.arguments.toTypedArray(),
            ScreenshotQuery.sortOrder,
        )?.use { cursor ->
            while (screenshots.size < ScreenshotQuery.limit && cursor.moveToNext()) {
                screenshots.add(screenshotAt(cursor))
            }
        }
        screenshots
    }

    override suspend fun thumbnail(id: String): ByteArray? = withContext(Dispatchers.IO) {
        val uri = contentUri(lookup(id) ?: return@withContext null)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        openStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return@withContext null
        val sampled = BitmapFactory.Options().apply {
            inSampleSize = ScreenshotThumbnail.sampleSize(bounds.outWidth, bounds.outHeight)
        }
        val bitmap = openStream(uri)?.use { BitmapFactory.decodeStream(it, null, sampled) }
            ?: return@withContext null
        try {
            val scaled = scaledToMaxEdge(bitmap)
            try {
                val output = ByteArrayOutputStream()
                scaled.compress(Bitmap.CompressFormat.JPEG, 85, output)
                output.toByteArray()
            } finally {
                if (scaled !== bitmap) scaled.recycle()
            }
        } finally {
            bitmap.recycle()
        }
    }

    override suspend fun find(id: String): Screenshot? = withContext(Dispatchers.IO) { lookup(id) }

    override suspend fun copyOriginal(id: String, destination: File): Boolean = withContext(Dispatchers.IO) {
        val uri = contentUri(lookup(id) ?: return@withContext false)
        try {
            resolver.openInputStream(uri)?.use { input ->
                destination.outputStream().use { input.copyTo(it) }
            } ?: return@withContext false
            // 拷出来的副本带着原时间，按普通文件发出去以后对方看到的不变
            val modifiedAt = resolver.modifiedTime(uri)
            if (modifiedAt > 0) destination.setLastModified(modifiedAt)
            true
        } catch (unreadable: IOException) {
            destination.delete()
            false
        }
    }

    /** 采完最长边还大于 512 才等比缩到 512，短边四舍五入，至少 1 */
    private fun scaledToMaxEdge(source: Bitmap): Bitmap {
        val longest = maxOf(source.width, source.height)
        if (longest <= ScreenshotThumbnail.maxEdge) return source
        val scale = ScreenshotThumbnail.maxEdge.toFloat() / longest
        return source.scale(
            Math.round(source.width * scale).coerceAtLeast(1),
            Math.round(source.height * scale).coerceAtLeast(1),
            filter = true,
        )
    }

    /** 拍摄时间拿不到时用入库时间；宽高有一边不大于 0 时解一次边界补上 */
    private fun screenshotAt(cursor: Cursor): Screenshot {
        val id = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID).let(cursor::getLong)
        val dateTaken = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN).let(cursor::getLong)
        val dateAdded = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_ADDED).let(cursor::getLong)
        var width = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.WIDTH).let(cursor::getInt)
        var height = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.HEIGHT).let(cursor::getInt)
        if (width <= 0 || height <= 0) {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            openStream(ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id))?.use {
                BitmapFactory.decodeStream(it, null, bounds)
            }
            if (width <= 0) width = bounds.outWidth
            if (height <= 0) height = bounds.outHeight
        }
        return Screenshot(
            id = id.toString(),
            fileName = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME).let(cursor::getString) ?: "",
            mimeType = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.MIME_TYPE).let(cursor::getString) ?: "",
            fileSize = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE).let(cursor::getLong),
            createdAt = if (dateTaken > 0) dateTaken else dateAdded * 1000,
            width = width,
            height = height,
        )
    }

    /** 按编号找，而且只在两个截图目录里找。媒体库的编号是连着的整数，不设防的话报一个编号就取得到别的照片 */
    private fun lookup(id: String): Screenshot? {
        val mediaId = id.toLongOrNull() ?: return null
        return resolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            projection,
            "${MediaStore.MediaColumns._ID} = ? AND (${ScreenshotQuery.selection})",
            arrayOf(mediaId.toString()) + ScreenshotQuery.arguments,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) screenshotAt(cursor) else null
        }
    }

    private fun contentUri(screenshot: Screenshot): Uri =
        ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, screenshot.id.toLong())

    /** 库里的行可能指向已经删掉的文件，读不到就当没有这一张 */
    private fun openStream(uri: Uri): InputStream? = try {
        resolver.openInputStream(uri)
    } catch (unreadable: IOException) {
        null
    }

    private val projection = arrayOf(
        MediaStore.MediaColumns._ID,
        MediaStore.MediaColumns.DISPLAY_NAME,
        MediaStore.MediaColumns.SIZE,
        MediaStore.Images.Media.DATE_TAKEN,
        MediaStore.MediaColumns.DATE_ADDED,
        MediaStore.MediaColumns.WIDTH,
        MediaStore.MediaColumns.HEIGHT,
        MediaStore.MediaColumns.MIME_TYPE,
    )
}

/** 读照片的权限：Android 13 起按媒体类型分，读图片是 READ_MEDIA_IMAGES，更早的系统是 READ_EXTERNAL_STORAGE */
object PhotoPermission {
    val required: String
        get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }

    fun granted(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, required) == PackageManager.PERMISSION_GRANTED
}
