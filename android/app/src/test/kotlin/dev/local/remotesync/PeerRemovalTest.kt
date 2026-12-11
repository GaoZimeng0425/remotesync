package dev.local.remotesync

import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.PeerRemoval
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.newId
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException

/** 与 Mac 端 PeerRemovalTests.swift 是同一组情形：移除设备的每一步出错时停在哪 */
class PeerRemovalTest {
    /** 会话库删不下去时的替身 */
    private class RefusingArchive : MemoryArchive() {
        var refuseRemoval = false

        override suspend fun remove(messages: List<Message>) {
            if (refuseRemoval) throw IOException("磁盘满了")
            super.remove(messages)
        }
    }

    /** 造一份收到的文件，返回它所在的目录 */
    private fun receive(h: Harness, peerId: String, name: String): File {
        val directory = File(h.paths.receivedDirectory, newId()).apply { mkdirs() }
        val file = File(directory, name).apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
        runBlocking {
            h.messages.append(
                Message(
                    id = newId(), peerId = peerId, direction = MessageDirection.RECEIVED,
                    kind = MessageKind.FILE, fileName = name, filePath = file.path,
                    mimeType = "image/png", fileSize = 4, createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
                )
            )
        }
        return directory
    }

    private fun lock(directory: File) {
        directory.setReadable(false, false)
        directory.setWritable(false, false)
    }

    private fun unlock(directory: File) {
        directory.setWritable(true, true)
        directory.setReadable(true, true)
    }

    private fun remove(peer: dev.local.remotesync.data.Peer, h: Harness) =
        runBlocking { PeerRemoval.remove(peer, h.peers, h.messages) }

    @Test
    fun `移除干净时文件、会话、对端都没了`() {
        val h = Harness("甲")
        try {
            val peer = h.registerPeer("100.64.1.8")
            val first = receive(h, peer.id, "截图.png")
            val second = receive(h, peer.id, "纪要.pdf")
            runBlocking {
                h.messages.append(Message(id = newId(), peerId = peer.id, direction = MessageDirection.SENT, kind = MessageKind.TEXT, text = "收到", createdAt = 2, state = MessageState.DELIVERED))
            }

            assertEquals(emptyList<File>(), remove(peer, h))
            assertTrue(h.peers.peers.value.isEmpty())
            assertTrue(h.messages.all.isEmpty())
            assertFalse(first.exists())
            assertFalse(second.exists())
            assertTrue(PeerStore(h.paths.peersFile).peers.value.isEmpty())
        } finally {
            h.cleanup()
        }
    }

    @Test
    fun `文件删不掉不挡住移除，报出没删掉的目录`() {
        val h = Harness("甲")
        try {
            val peer = h.registerPeer("100.64.1.8")
            val loose = receive(h, peer.id, "截图.png")
            val stuck = receive(h, peer.id, "纪要.pdf")
            // 目录只读，里面的文件删不掉。以 root 跑的时候权限拦不住 root，这条用例不成立
            lock(stuck)
            try {
                assertEquals(listOf(stuck), remove(peer, h))
            } finally {
                unlock(stuck)
            }
            assertTrue(h.peers.peers.value.isEmpty())
            assertTrue(h.messages.all.isEmpty())
            assertFalse(loose.exists())
            assertTrue(stuck.exists())
        } finally {
            h.cleanup()
        }
    }

    @Test
    fun `移除设备时发出的文件副本也删掉`() {
        val h = Harness("甲")
        try {
            val peer = h.registerPeer("100.64.1.8")
            val receivedDirectory = receive(h, peer.id, "截图.png")
            val copy = File(File(h.paths.outgoingDirectory, "sent-copy").apply { mkdirs() }, "已经发出去.zip").apply { writeBytes(byteArrayOf(1, 2, 3)) }
            runBlocking {
                h.messages.append(
                    Message(
                        id = "sent-copy", peerId = peer.id, direction = MessageDirection.SENT, kind = MessageKind.FILE,
                        fileName = "已经发出去.zip", filePath = copy.path, mimeType = "application/zip",
                        fileSize = 3, createdAt = 2, state = MessageState.DELIVERED,
                    )
                )
            }

            assertEquals(emptyList<File>(), remove(peer, h))
            assertTrue(h.peers.peers.value.isEmpty())
            assertTrue(h.messages.all.isEmpty())
            assertFalse(receivedDirectory.exists())
            assertFalse(copy.parentFile.exists())
        } finally {
            h.cleanup()
        }
    }

    @Test
    fun `会话存不下来就停住，对端和会话都还在，再移一次能做完`() {
        val archive = RefusingArchive()
        val h = Harness("甲", archive)
        try {
            val peer = h.registerPeer("100.64.1.8")
            val file = receive(h, peer.id, "截图.png")
            archive.refuseRemoval = true

            assertEquals("磁盘满了", assertThrows(IOException::class.java) { remove(peer, h) }.message)
            assertTrue(h.peers.peers.value.contains(peer))
            assertEquals(1, archive.all.size)
            assertFalse(file.exists())

            archive.refuseRemoval = false
            assertEquals(emptyList<File>(), remove(peer, h))
            assertTrue(h.peers.peers.value.isEmpty())
            assertTrue(archive.all.isEmpty())
        } finally {
            h.cleanup()
        }
    }

    @Test
    fun `对端列表存不下来就停住，对端还在，再移一次能做完`() {
        val h = Harness("甲")
        try {
            val peer = h.registerPeer("100.64.1.8")
            val file = receive(h, peer.id, "截图.png")
            // 把 peers.json 换成一个目录，写盘必失败
            assertTrue(h.paths.peersFile.delete())
            assertTrue(h.paths.peersFile.mkdirs())

            assertEquals("无法保存对端列表：${h.paths.peersFile.path}", assertThrows(IllegalStateException::class.java) { remove(peer, h) }.message)
            assertTrue(h.peers.peers.value.contains(peer))
            assertTrue(h.messages.all.isEmpty())
            assertFalse(file.exists())

            assertTrue(h.paths.peersFile.delete())
            assertEquals(emptyList<File>(), remove(peer, h))
            assertTrue(h.peers.peers.value.isEmpty())
            assertTrue(PeerStore(h.paths.peersFile).peers.value.isEmpty())
        } finally {
            h.cleanup()
        }
    }
}
