package dev.local.remotesync.net

import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.ProtocolError
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** 收到配对请求时挂起，等界面上的用户点头或摇头；超时和取消都等于没同意 */
class PairingCoordinator(private val isForeground: () -> Boolean) : PairApprover {
    /** [known] 是请求令牌对得上的已有记录：它之前配对过、这次换了地址，确认框要把新旧地址都说出来（SPEC §3.4） */
    data class Pending(val request: PairRequest, val remoteAddress: String, val known: Peer? = null)

    private val lock = ReentrantLock()
    private val state = MutableStateFlow<Pending?>(null)
    val pending: StateFlow<Pending?> = state.asStateFlow()
    private var decision: CompletableDeferred<Boolean>? = null

    override suspend fun approve(request: PairRequest, remoteAddress: String, known: Peer?): Boolean {
        val answer = CompletableDeferred<Boolean>()
        lock.withLock {
            if (!isForeground()) throw ProtocolError.NotInForeground
            // Receiver 已经用互斥锁挡住并发配对，这里是最后一道防线
            if (state.value != null) throw ProtocolError.Busy
            decision = answer
            state.value = Pending(request, remoteAddress, known)
        }
        return try {
            answer.await()
        } finally {
            lock.withLock { if (state.value != null) clear() }
        }
    }

    /** 用户点了「同意」或「拒绝」。超时或对方断开后 pending 已经清空，这里什么都不做。 */
    fun resolve(approved: Boolean) = lock.withLock {
        val answer = decision ?: return@withLock
        clear()
        answer.complete(approved)
    }

    private fun clear() {
        state.value = null
        decision = null
    }
}
