package dev.local.remotesync.net

import dev.local.remotesync.data.PeerChannel
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.SendFailure
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.net.ConnectException
import java.util.concurrent.ConcurrentHashMap
import kotlin.time.Duration.Companion.seconds

/**
 * 对端有几个地址时，挑这次走哪个（SPEC §4「挑地址」）。和 Mac 的 PeerRoutes.swift 同名同义。
 * 只有一个地址时直接用它，不问
 */
class PeerRoutes(
    /** 这台设备此刻的全部地址。报给对方，也拿来判断哪些地址不用问 */
    val ownAddresses: () -> List<String> = { emptyList() },
    /** 单调的毫秒数。只在单测里换 */
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
    /** 问一个地址上是不是 RemoteSync 在答话，不是就抛。问的时候不带任何令牌。只在单测里换 */
    private val knock: suspend (host: String, port: Int) -> Unit = ::ask,
) {
    private data class Target(val hosts: List<String>, val port: Int)

    private class Reached(val host: String, val at: Long)

    private sealed interface Event {
        class Answered(val index: Int) : Event
        class Silent(val index: Int, val error: Throwable) : Event
        data object GraceOver : Event
    }

    private val reached = ConcurrentHashMap<Target, Reached>()

    /** 这次走哪个地址。一个都没答话时抛排在最前面的那个失败的原因 */
    suspend fun host(hosts: List<String>, port: Int): String {
        if (hosts.size <= 1) return hosts.firstOrNull().orEmpty()
        val asked = connected(hosts)
        val recent = recentHost(Target(hosts, port))?.let(asked::indexOf)?.takeIf { it >= 0 }
        val tailscale = 0.takeIf { PeerChannel.of(asked[0])?.isPreferred == true }
        return firstAnswering(asked, recent ?: tailscale, port)
    }

    /** 走通了 [host]，三十秒以内优先走它。一直走它也不延长，Tailscale 恢复以后才换得回去 */
    fun remember(host: String, hosts: List<String>, port: Int) {
        val target = Target(hosts, port)
        if (recentHost(target) == host) return
        val time = now()
        reached.values.removeIf { time - it.at >= memory }
        reached[target] = Reached(host, time)
    }

    /** 没走通，不再优先走它 */
    fun forget(hosts: List<String>, port: Int) {
        reached.remove(Target(hosts, port))
    }

    private fun recentHost(target: Target): String? = reached[target]?.takeIf { now() - it.at < memory }?.host

    /** 本机没连着的那种网先去掉。去掉以后一个都不剩就全留着 */
    private fun connected(hosts: List<String>): List<String> {
        val own = ownAddresses().mapNotNull(PeerChannel::of).toSet()
        if (own.isEmpty()) return hosts
        return hosts.filter { host -> PeerChannel.of(host)?.let { it in own } ?: true }.ifEmpty { hosts }
    }

    /** 谁先答就用谁，只有 [preferred] 还没答时再等它一会儿 */
    private suspend fun firstAnswering(hosts: List<String>, preferred: Int?, port: Int): String {
        val events = Channel<Event>(Channel.UNLIMITED)
        // 阻塞的读取取消不了。问话放在自己的 scope 里，挑好了就走，不等还没答的
        val asking = CoroutineScope(Dispatchers.IO + SupervisorJob())
        try {
            hosts.forEachIndexed { index, host ->
                asking.launch {
                    val outcome = runCatching { knock(host, port) }
                    events.send(outcome.exceptionOrNull()?.let { Event.Silent(index, it) } ?: Event.Answered(index))
                }
            }
            var fallback: Int? = null
            val failures = mutableMapOf<Int, Throwable>()
            while (failures.size < hosts.size) {
                when (val event = events.receive()) {
                    is Event.Answered -> {
                        if (preferred == null || event.index == preferred || preferred in failures) return hosts[event.index]
                        if (fallback == null) {
                            fallback = event.index
                            asking.launch {
                                delay(grace)
                                events.send(Event.GraceOver)
                            }
                        }
                    }
                    is Event.Silent -> {
                        failures[event.index] = event.error
                        if (event.index == preferred) fallback?.let { return hosts[it] }
                    }
                    Event.GraceOver -> fallback?.let { return hosts[it] }
                }
            }
            throw failures.getValue(0)
        } finally {
            asking.cancel()
        }
    }

    companion object {
        /** 走通过的地址多久以内优先，毫秒 */
        private const val memory = 30_000L

        /** 别的先答了，再等优先的那个多久 */
        private val grace = 1.seconds

        /** 连上和等应答各最多这么久，一个地址最多问 10 秒 */
        private val patience = 5.seconds

        /** 回 401 unauthorized 的才是 RemoteSync。私网地址会换主人，答话的可能是别的程序 */
        private suspend fun ask(host: String, port: Int) {
            val reply = HTTPClient(host, port, connectTimeout = patience, readTimeout = patience).call("GET", Endpoint.INFO.path)
            val rejected = HTTPClient.rejected(reply.status, reply.body)
            if (rejected.status == 401 && rejected.code == ProtocolError.Unauthorized.code) return
            if (rejected.status in 200..299 || rejected.code == null) throw ConnectException("在这个地址上答话的不是 RemoteSync")
            throw SendFailure.Rejected(rejected.status, rejected.code, rejected.message)
        }
    }
}
