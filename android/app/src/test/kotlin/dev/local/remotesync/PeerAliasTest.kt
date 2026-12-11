package dev.local.remotesync

import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.PeerAlias
import dev.local.remotesync.data.PeerStore
import dev.local.remotesync.data.displayName
import dev.local.remotesync.data.newId
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** 与 Mac 端是同一组：别名归一与显示名（SPEC §4.1、§5.5「设备改名」） */
class PeerAliasTest {
    private fun peer(alias: String?): Peer =
        Peer(id = "alias-peer", name = "麦Book", host = "100.64.1.8", port = 57290, token = "alias-token-0123456789-abcdefghij", alias = alias)

    @Test
    fun `没有别名时显示对方报的名字`() {
        assertEquals("麦Book", peer(null).displayName)
    }

    @Test
    fun `别名平板时显示平板`() {
        assertEquals("平板", PeerAlias.normalize("平板"))
        assertEquals("平板", peer(PeerAlias.normalize("平板")).displayName)
    }

    @Test
    fun `前后各两个空格的平板归一成平板`() {
        assertEquals("平板", PeerAlias.normalize("  平板  "))
        assertEquals("平板", peer(PeerAlias.normalize("  平板  ")).displayName)
    }

    @Test
    fun `三个空格归一成没有别名，显示对方报的名字`() {
        assertNull(PeerAlias.normalize("   "))
        assertEquals("麦Book", peer(PeerAlias.normalize("   ")).displayName)
    }

    @Test
    fun `空串归一成没有别名，显示对方报的名字`() {
        assertNull(PeerAlias.normalize(""))
        assertEquals("麦Book", peer(PeerAlias.normalize("")).displayName)
    }

    @Test
    fun `平板后面跟一个换行归一成平板`() {
        assertEquals("平板", PeerAlias.normalize("平板\n"))
        assertEquals("平板", peer(PeerAlias.normalize("平板\n")).displayName)
    }
}

/** 别名只落本机的 peers.json：旧文件解得出来、重新配对不动它、rename 落盘 */
class PeerStoreAliasTest {
    private fun peer(name: String = "麦Book"): Peer =
        Peer(id = "alias-peer", name = name, host = "100.64.1.8", port = 57290, token = "alias-token-0123456789-abcdefghij")

    @Test
    fun `旧文件没有 alias 键时解出来是 null，显示对方报的名字`() {
        val root = Files.createTempDirectory("peer-alias").toFile()
        try {
            val file = File(root, "peers.json")
            file.writeText(
                """[{"id": "alias-peer", "name": "麦Book", "host": "100.64.1.8", "port": 57290, """ +
                    """"token": "alias-token-0123456789-abcdefghij", "createdAt": 1000}]""",
            )
            val loaded = PeerStore(file).peers.value.single()
            assertNull(loaded.alias)
            assertEquals("麦Book", loaded.displayName)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `起了别名以后重新配对，别名还在，名字是新报上来的`() {
        val root = Files.createTempDirectory("peer-alias").toFile()
        try {
            val file = File(root, "peers.json")
            val store = PeerStore(file)
            store.upsert(peer())
            store.rename("alias-peer", "平板")
            val again = store.upsert(Peer(newId(), "麦Book 新名", "100.64.1.8", 57290, "alias-token-0123456789-abcdefghij"))
            assertEquals("alias-peer", again.id)
            assertEquals("麦Book 新名", again.name)
            assertEquals("平板", again.alias)
            assertEquals("平板", again.displayName)
            assertEquals("平板", store.peers.value.single().displayName)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `rename 落盘，新建 PeerStore 读出来还在；rename null 清掉`() {
        val root = Files.createTempDirectory("peer-alias").toFile()
        try {
            val file = File(root, "peers.json")
            val store = PeerStore(file)
            store.upsert(peer())
            store.rename("alias-peer", "平板")
            assertEquals("平板", PeerStore(file).peers.value.single().alias)
            store.rename("alias-peer", null)
            val cleared = PeerStore(file).peers.value.single()
            assertNull(cleared.alias)
            assertEquals("麦Book", cleared.displayName)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `rename 不存在的 ID 不抛错，列表不变`() {
        val root = Files.createTempDirectory("peer-alias").toFile()
        try {
            val store = PeerStore(File(root, "peers.json"))
            store.upsert(peer())
            val before = store.peers.value
            store.rename("no-such-peer", "平板")
            assertEquals(before, store.peers.value)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `存不下来时抛错，别名不动`() {
        val root = Files.createTempDirectory("peer-alias").toFile()
        try {
            val file = File(root, "peers.json")
            val store = PeerStore(file)
            store.upsert(peer())
            store.rename("alias-peer", "平板")
            // 把 peers.json 换成一个目录，写盘必失败
            assertTrue(file.delete())
            assertTrue(file.mkdirs())
            val broken = assertThrows(IllegalStateException::class.java) { store.rename("alias-peer", "平板二号") }
            assertEquals("无法保存对端列表：${file.path}", broken.message)
            assertEquals("平板", store.peers.value.single().alias)
            assertEquals("平板", store.peers.value.single().displayName)
        } finally {
            root.deleteRecursively()
        }
    }
}
