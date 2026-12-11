package dev.local.remotesync.data

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File

class PeerStore(val file: File) {
    // createdAt 的默认值是「现在」，不强制写默认值的话它根本不会落盘，每次读出来都变成当前时间
    private val disk = Json {
        prettyPrint = true
        ignoreUnknownKeys = true
        encodeDefaults = true
    }
    private val lock = Any()
    private val state = MutableStateFlow(load())

    val peers: StateFlow<List<Peer>> = state.asStateFlow()

    fun peer(id: String): Peer? = state.value.firstOrNull { it.id == id }

    /** 按连接来源认对端：来源是 IP 时按规范形式比较，对上的可能是它的地址，也可能是它登记过的任一 Tailscale IP */
    fun peerByAddress(address: String): Peer? = state.value.firstOrNull { peer ->
        NetPolicy.sameAddress(peer.host, address) || peer.addresses.any { NetPolicy.sameAddress(it, address) }
    }

    /**
     * 同一地址只留一条；重新配对会更新名字与令牌。返回最终留下的那条。
     * 地址相同的判据放宽到 IP：一次配对记的是 MagicDNS 名、另一次记的是 IP 时也认作同一台
     */
    fun upsert(peer: Peer): Peer = synchronized(lock) {
        val host = Peer.normalized(peer.host)
        val index = state.value.indexOfFirst { existing ->
            Peer.normalized(existing.host) == host || peer.addresses.any { address ->
                NetPolicy.sameAddress(existing.host, address) ||
                    existing.addresses.any { NetPolicy.sameAddress(it, address) }
            }
        }
        val stored = if (index < 0) {
            peer
        } else {
            val previous = state.value[index]
            // 两边知道的 IP 都留下，之后换一种地址配对也还认得
            val known = previous.addresses.toMutableSet().also { it.addAll(peer.addresses) }
            if (NetPolicy.isIPAddress(previous.host)) known += NetPolicy.canonicalAddress(previous.host)
            peer.copy(id = previous.id, createdAt = previous.createdAt, addresses = known.sorted(), alias = previous.alias)
        }
        val next = state.value.toMutableList()
        if (index < 0) next += stored else next[index] = stored
        persist(next)
        state.value = next
        stored
    }

    fun update(peer: Peer): Unit = synchronized(lock) {
        val index = state.value.indexOfFirst { it.id == peer.id }
        if (index < 0) return@synchronized
        val next = state.value.toMutableList()
        next[index] = peer
        persist(next)
        state.value = next
    }

    /** 改本机的别名，null 是清掉。别名不上线，只在 peers.json 里 */
    fun rename(id: String, alias: String?): Unit = synchronized(lock) {
        val index = state.value.indexOfFirst { it.id == id }
        if (index < 0) return@synchronized
        val next = state.value.toMutableList()
        next[index] = next[index].copy(alias = alias)
        persist(next)
        state.value = next
    }

    fun remove(id: String): Unit = synchronized(lock) {
        val next = state.value.filterNot { it.id == id }
        persist(next)
        state.value = next
    }

    private fun load(): List<Peer> {
        if (!file.exists()) return emptyList()
        return try {
            disk.decodeFromString<List<Peer>>(file.readText())
        } catch (broken: SerializationException) {
            // 内容损坏：另存一份留底，再从空开始，不覆盖用户数据也不卡住启动
            file.renameTo(File(file.parentFile, "${file.name}.corrupt-${Time.nowMilliseconds()}"))
            emptyList()
        }
    }

    private fun persist(peers: List<Peer>) {
        val temporary = File(file.parentFile, "${file.name}.tmp")
        temporary.writeText(disk.encodeToString(peers))
        check(temporary.renameTo(file)) { "无法保存对端列表：${file.path}" }
    }
}
