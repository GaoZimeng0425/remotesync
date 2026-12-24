package dev.local.remotesync.data

import dev.local.remotelink.core.AccessToken
import dev.local.remotelink.core.HostName
import dev.local.remotelink.core.NetAddress
import dev.local.remotesync.net.Remote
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

    /** 按连接来源认对端：来源是 IP 时按规范形式比较，对上的可能是它的地址，也可能是它登记过的任一地址 */
    fun peerByAddress(address: String): Peer? = state.value.firstOrNull { peer ->
        HostName.same(peer.host, address) || peer.addresses.any { HostName.same(it, address) }
    }

    /** 按发送方自报的令牌认对端（SPEC §3.1 的 X-RemoteSync-From）。逐条常量时间比较，不用 == */
    fun peerByToken(token: String): Peer? = state.value.firstOrNull { AccessToken.matches(it.token, token) }

    /**
     * 认对端（SPEC §3.1）：先看请求头里发送方自报的令牌，对上哪条记录就是那台，把它报的地址记下。
     * 旧版本不报，来源地址它自己也不认得时，把它的地址挪成这次的来源（飞连的地址每次重连都会变）。
     * 没带这个头或者对不上，再按来源地址找。两条路都不中返回 null
     */
    fun identify(remote: Remote): Peer? {
        val address = remote.address
        val peer = remote.senderToken?.takeIf { it.isNotBlank() }?.let { peerByToken(it.trim()) } ?: return peerByAddress(address)
        val reported = remote.reportedAddresses
        if (reported != null) {
            learn(peer.id, reported, seenAt = address)
        } else if (!HostName.same(peer.host, address) && peer.addresses.none { HostName.same(it, address) }) {
            reattach(peer.id, address)
        }
        return peer(peer.id) ?: peer
    }

    /**
     * 记下对端报来的全部地址（SPEC §3.1）。[seenAt] 是和它打通的那个地址。host 是 IP 又不在名单里了就换成它，
     * 是名字就留着。没有变化不写盘，写不下来时内存不变
     */
    fun learn(id: String, reported: List<String>, seenAt: String): Unit = synchronized(lock) {
        val index = state.value.indexOfFirst { it.id == id }
        if (index < 0) return@synchronized
        val previous = state.value[index]
        val known = PeerAddresses.accepted(reported, seenAt)
        val first = known.firstOrNull() ?: return@synchronized
        val gone = NetAddress.parse(previous.host) != null && HostName.canonical(previous.host) !in known
        val host = if (gone) HostName.canonical(seenAt).takeIf { it in known } ?: first else previous.host
        val updated = previous.copy(host = host, addresses = known)
        if (updated == previous) return@synchronized
        val next = state.value.map { if (it.id == id) updated else it }
        persist(next)
        state.value = next
    }

    /** 把一台对端的地址挪成新地址：host 和 addresses 都换成规范形式的新地址，落盘（SPEC §3.1） */
    fun reattach(id: String, address: String): Unit = synchronized(lock) {
        val canonical = HostName.canonical(address)
        val index = state.value.indexOfFirst { it.id == id }
        if (index < 0) return@synchronized
        val next = state.value.toMutableList()
        next[index] = next[index].copy(host = canonical, addresses = listOf(canonical))
        persist(next)
        state.value = next
    }

    /**
     * 同一台设备只留一条；重新配对会更新名字与令牌。返回最终留下的那条。
     * 查找分两步（SPEC §3.4）：先在全部记录里按令牌找，找不到再按地址找。
     * 合在一起找的话，列表里第一条地址碰巧命中的记录会吞掉换了地址的那台（飞连的地址池会复用旧地址）。
     * 令牌命中就是同一台重新配对：host、port、name、addresses 照新的换，id、createdAt、别名留着；
     * 地址命中的判据放宽到 IP：一次配对记的是 MagicDNS 名、另一次记的是 IP 时也认作同一台，
     * 两边知道的 IP 都留下，之后换一种地址配对也还认得。私网地址只比两边的 host：
     * 两个局域网里会有同一个 192.168.1.5，它们是两台设备
     */
    fun upsert(peer: Peer): Peer = synchronized(lock) {
        val tokenIndex = state.value.indexOfFirst { AccessToken.matches(it.token, peer.token) }
        val index = if (tokenIndex >= 0) {
            tokenIndex
        } else {
            state.value.indexOfFirst { existing ->
                HostName.same(existing.host, peer.host) || peer.addresses.any { address ->
                    PeerChannel.of(address)?.isReused != true &&
                        (HostName.same(existing.host, address) || existing.addresses.any { HostName.same(it, address) })
                }
            }
        }
        val stored = if (index < 0) {
            peer
        } else {
            val previous = state.value[index]
            if (tokenIndex >= 0) {
                peer.copy(id = previous.id, createdAt = previous.createdAt, alias = previous.alias)
            } else {
                val known = previous.addresses.toMutableSet().also { it.addAll(peer.addresses) }
                if (NetAddress.parse(previous.host) != null) known += HostName.canonical(previous.host)
                peer.copy(id = previous.id, createdAt = previous.createdAt, addresses = known.sorted(), alias = previous.alias)
            }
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
