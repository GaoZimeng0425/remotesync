package dev.local.remotesync

import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageRemoval
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.newId
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException

/** 删一组消息：文件先删、记录后删，哪一步出问题停在哪 */
class MessageRemovalTest {
    /** 记录删不下去时的替身 */
    private class RefusingArchive : MemoryArchive() {
        override suspend fun remove(messages: List<Message>) {
            throw IOException("磁盘满了")
        }
    }

    /** 造一份收到的文件，返回消息和它所在的目录 */
    private fun receive(h: Harness, peerId: String, name: String): Pair<Message, File> {
        val directory = File(h.paths.receivedDirectory, newId()).apply { mkdirs() }
        val file = File(directory, name).apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
        val message = Message(
            id = newId(), peerId = peerId, direction = MessageDirection.RECEIVED,
            kind = MessageKind.FILE, fileName = name, filePath = file.path,
            mimeType = "image/png", fileSize = 4, createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
        )
        runBlocking { h.messages.append(message) }
        return message to directory
    }

    /** 造一份发送用的文件副本，返回消息和副本所在的目录。Sender.sendFile 就是这么放的 */
    private fun sentCopy(h: Harness, peerId: String, name: String): Pair<Message, File> {
        val id = newId()
        val directory = File(h.paths.outgoingDirectory, id).apply { mkdirs() }
        val file = File(directory, name).apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
        val message = Message(
            id = id, peerId = peerId, direction = MessageDirection.SENT,
            kind = MessageKind.FILE, fileName = name, filePath = file.path,
            mimeType = "application/zip", fileSize = 4, createdAt = 1, state = MessageState.DELIVERED,
        )
        runBlocking { h.messages.append(message) }
        return message to directory
    }

    private fun remove(message: Message, h: Harness): List<File> =
        runBlocking { MessageRemoval.remove(listOf(message), h.messages) }

    @Test
    fun `删一条收到的文件消息，目录和记录都没了`() {
        val h = Harness("甲")
        try {
            val peer = h.registerPeer("100.64.1.8")
            val (message, directory) = receive(h, peer.id, "截图.png")

            assertEquals(emptyList<File>(), remove(message, h))
            assertFalse(directory.exists())
            assertTrue(h.messages.all.isEmpty())
        } finally {
            h.cleanup()
        }
    }

    @Test
    fun `删一条自己发的文件消息，发送副本的目录和记录都没了`() {
        val h = Harness("甲")
        try {
            val peer = h.registerPeer("100.64.1.8")
            val (message, directory) = sentCopy(h, peer.id, "已经发出去.zip")

            assertEquals(emptyList<File>(), remove(message, h))
            assertFalse(directory.exists())
            assertTrue(h.messages.all.isEmpty())
        } finally {
            h.cleanup()
        }
    }

    @Test
    fun `删一条文字消息只删记录，一个目录都不少`() {
        val h = Harness("甲")
        try {
            val peer = h.registerPeer("100.64.1.8")
            val (kept, keptDirectory) = receive(h, peer.id, "截图.png")
            val text = Message(
                id = newId(), peerId = peer.id, direction = MessageDirection.SENT,
                kind = MessageKind.TEXT, text = "收到", createdAt = 2, state = MessageState.DELIVERED,
            )
            runBlocking { h.messages.append(text) }

            assertEquals(emptyList<File>(), remove(text, h))
            assertTrue(keptDirectory.exists())
            assertTrue(File(requireNotNull(kept.filePath)).exists())
            assertEquals(listOf(kept), h.messages.all)
        } finally {
            h.cleanup()
        }
    }

    @Test
    fun `文件删不掉时记录照样删掉，返回值里是那个目录`() {
        val h = Harness("甲")
        try {
            val peer = h.registerPeer("100.64.1.8")
            val (message, directory) = receive(h, peer.id, "截图.png")
            // 目录只写保护，里面的文件删不掉。以 root 跑的时候权限拦不住 root，这条用例不成立
            directory.setReadable(false, false)
            directory.setWritable(false, false)
            try {
                assertEquals(listOf(directory), remove(message, h))
                assertTrue(directory.exists())
                assertTrue(h.messages.all.isEmpty())
            } finally {
                directory.setWritable(true, true)
                directory.setReadable(true, true)
            }
        } finally {
            h.cleanup()
        }
    }

    @Test
    fun `记录存不下来时异常抛出来，文件已经删了`() {
        val archive = RefusingArchive()
        val h = Harness("甲", archive)
        try {
            val peer = h.registerPeer("100.64.1.8")
            val (message, directory) = receive(h, peer.id, "截图.png")

            assertEquals("磁盘满了", assertThrows(IOException::class.java) { remove(message, h) }.message)
            assertFalse(directory.exists())
            assertEquals(1, archive.all.size)
        } finally {
            h.cleanup()
        }
    }

    @Test
    fun `空列表什么都不发生`() {
        val h = Harness("甲")
        try {
            assertEquals(emptyList<File>(), runBlocking { MessageRemoval.remove(emptyList(), h.messages) })
            assertTrue(h.messages.all.isEmpty())
        } finally {
            h.cleanup()
        }
    }

    @Test
    fun `消息已经不在库里时再删一次也不报错`() {
        val h = Harness("甲")
        try {
            val peer = h.registerPeer("100.64.1.8")
            val (message, directory) = receive(h, peer.id, "截图.png")
            remove(message, h)

            assertEquals(emptyList<File>(), remove(message, h))
            assertTrue(h.messages.all.isEmpty())
            assertFalse(directory.exists())
        } finally {
            h.cleanup()
        }
    }
}
