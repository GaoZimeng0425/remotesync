package dev.local.remotesync.data

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteConstraintException
import android.database.sqlite.SQLiteOpenHelper
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext

class SqliteMessageStore(context: Context) : SQLiteOpenHelper(context, DATABASE_NAME, null, VERSION), MessageArchive {
    private val counter = MutableStateFlow(0L)

    override val changes: StateFlow<Long> get() = counter

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE messages (
                id TEXT NOT NULL,
                peer_id TEXT NOT NULL,
                direction TEXT NOT NULL,
                kind TEXT NOT NULL,
                text TEXT,
                file_name TEXT,
                file_path TEXT,
                mime_type TEXT,
                file_size INTEGER,
                created_at INTEGER NOT NULL,
                received_at INTEGER,
                state TEXT NOT NULL,
                error TEXT,
                PRIMARY KEY (id, direction)
            )
            """.trimIndent()
        )
        db.execSQL("CREATE INDEX messages_peer ON messages(peer_id, created_at, received_at, id)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit

    override suspend fun append(message: Message): Boolean = io {
        val inserted = try {
            writableDatabase.insertOrThrow(TABLE, null, message.toValues())
            true
        } catch (duplicate: SQLiteConstraintException) {
            false
        }
        if (inserted) counter.update { it + 1 }
        inserted
    }

    override suspend fun update(message: Message) = io {
        if (writableDatabase.update(TABLE, message.toValues(), "id = ? AND direction = ?", arrayOf(message.id, message.direction.name)) > 0) {
            counter.update { it + 1 }
        }
    }

    override suspend fun find(id: String, direction: MessageDirection): Message? = io {
        read("SELECT * FROM messages WHERE id = ? AND direction = ?", arrayOf(id, direction.name)).firstOrNull()
    }

    override suspend fun messages(peerId: String): List<Message> = io {
        read("SELECT * FROM messages WHERE peer_id = ? $ORDER", arrayOf(peerId))
    }

    override suspend fun latestForEachPeer(): Map<String, Message> = io {
        val sql = "SELECT * FROM messages AS m WHERE m.id = ($LAST_MESSAGE_OF_PEER)"
        read(sql, emptyArray()).associateBy { it.peerId }
    }

    override suspend fun inState(state: MessageState): List<Message> = io {
        read("SELECT * FROM messages WHERE state = ? $ORDER", arrayOf(state.name))
    }

    // 一个事务里删完，删掉了才让界面重读一次。清空会话有几百条，逐条通知会让界面重读几百遍
    override suspend fun remove(messages: List<Message>) = io {
        val db = writableDatabase
        var removed = 0
        db.beginTransaction()
        try {
            for (message in messages) {
                removed += db.delete(TABLE, "id = ? AND direction = ?", arrayOf(message.id, message.direction.name))
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        if (removed > 0) counter.update { it + 1 }
    }

    override fun watch(peerId: String): Flow<List<Message>> =
        counter.map { messages(peerId) }.distinctUntilChanged()

    private suspend fun <T> io(block: suspend () -> T): T = withContext(Dispatchers.IO) { block() }

    private fun read(sql: String, args: Array<String>): List<Message> =
        readableDatabase.rawQuery(sql, args).use { cursor ->
            buildList(cursor.count) {
                while (cursor.moveToNext()) add(cursor.toMessage())
            }
        }

    private fun Message.toValues(): ContentValues = ContentValues().apply {
        put("id", id)
        put("peer_id", peerId)
        put("direction", direction.name)
        put("kind", kind.name)
        put("text", text)
        put("file_name", fileName)
        put("file_path", filePath)
        put("mime_type", mimeType)
        if (fileSize == null) putNull("file_size") else put("file_size", fileSize)
        put("created_at", createdAt)
        if (receivedAt == null) putNull("received_at") else put("received_at", receivedAt)
        put("state", state.name)
        put("error", error)
    }

    private fun Cursor.toMessage(): Message {
        val sizeIndex = getColumnIndexOrThrow("file_size")
        val receivedIndex = getColumnIndexOrThrow("received_at")
        return Message(
            id = getString("id"),
            peerId = getString("peer_id"),
            direction = MessageDirection.valueOf(getString("direction")),
            kind = MessageKind.valueOf(getString("kind")),
            text = getStringOrNull("text"),
            fileName = getStringOrNull("file_name"),
            filePath = getStringOrNull("file_path"),
            mimeType = getStringOrNull("mime_type"),
            fileSize = if (isNull(sizeIndex)) null else getLong(sizeIndex),
            createdAt = getLong(getColumnIndexOrThrow("created_at")),
            receivedAt = if (isNull(receivedIndex)) null else getLong(receivedIndex),
            state = MessageState.valueOf(getString("state")),
            error = getStringOrNull("error"),
        )
    }

    private fun Cursor.getString(column: String): String = getString(getColumnIndexOrThrow(column))

    private fun Cursor.getStringOrNull(column: String): String? {
        val index = getColumnIndexOrThrow(column)
        return if (isNull(index)) null else getString(index)
    }

    companion object {
        private const val DATABASE_NAME = "messages.db"
        private const val VERSION = 1
        private const val TABLE = "messages"
        private const val ORDER = "ORDER BY created_at, received_at, id"
        private const val LAST_MESSAGE_OF_PEER =
            "SELECT id FROM messages WHERE peer_id = m.peer_id ORDER BY created_at DESC, received_at DESC, id DESC LIMIT 1"
    }
}
