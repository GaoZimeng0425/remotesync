package dev.local.remotesync

import android.app.Service
import android.content.Intent
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.newId
import dev.local.remotesync.net.ServerState
import dev.local.remotesync.service.ReceiveService
import dev.local.remotesync.ui.testGraph
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import androidx.test.core.app.ApplicationProvider
import org.robolectric.annotation.Config
import java.net.ServerSocket
import java.util.concurrent.atomic.AtomicInteger
import kotlin.time.Duration.Companion.seconds

/** 回到前台会把前台服务再拉起一次，Graph.start() 跟着再走一遍。这一遍不能有副作用 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class GraphStartTest {

    @Test
    fun relaunchingTheServiceDoesNotRedeliverWhatIsStillSending() = runBlocking {
        val graph = testGraph()
        // 默认端口本机真在跑的 RemoteSync 占着
        val port = ServerSocket(0).use { it.localPort }
        assertTrue(graph.settings.update { it.copy(port = port) })

        val gate = CompletableDeferred<Unit>()
        val reachedPeer = HoldingArchive(gate)
        val host = Harness("对端", reachedPeer)
        try {
            val server = host.startServer()
            host.registerPeer("127.0.0.1")
            val peer = graph.peers.upsert(
                Peer(newId(), "对端", "127.0.0.1", server.port!!, host.config.config.token, addresses = listOf("127.0.0.1")),
            )
            // 上次退出时留下的现场：一条还在传
            val inFlight = Message(
                id = newId(), peerId = peer.id, direction = MessageDirection.SENT, kind = MessageKind.TEXT,
                text = "传到一半", createdAt = 1, state = MessageState.SENDING,
            )
            graph.messages.append(inFlight)

            graph.start()
            waitUntil("对端收到这条消息", 15.seconds) { reachedPeer.arrivals.get() >= 1 }

            // 人回到前台，前台服务又被拉起一次
            graph.start()
            // 多等一会儿再放行：对端要是还会被要求收一次，得让它先记上。第一次存完它就被去重挡在外面，数不出来了
            withTimeoutOrNull(2.seconds) { waitUntil { reachedPeer.arrivals.get() >= 2 } }

            gate.complete(Unit)
            waitUntil("消息发完", 15.seconds) { settled(graph.messages, inFlight.id) }
            assertEquals(MessageState.DELIVERED, graph.messages.sent(inFlight.id)!!.state)
            assertEquals(1, reachedPeer.arrivals.get())
        } finally {
            gate.complete(Unit)
            graph.stop()
            waitUntil("接收服务端停下", 15.seconds) { graph.server.state.value == ServerState.Stopped }
            host.stop()
            host.cleanup()
        }
    }

    /** 前台服务被系统停掉以后靠 START_STICKY 回来，回来时意图是空的。停了就不再接收，再拉起一次重新开始听 */
    @Test
    fun theServiceListensAgainAfterBeingStoppedAndRelaunched() = runBlocking {
        val graph = testGraph()
        // 默认端口本机真在跑的 RemoteSync 占着
        val port = ServerSocket(0).use { it.localPort }
        assertTrue(graph.settings.update { it.copy(port = port) })
        val intent = Intent(ApplicationProvider.getApplicationContext(), ReceiveService::class.java)

        val first = Robolectric.buildService(ReceiveService::class.java, intent).create()
        try {
            assertEquals(Service.START_STICKY, first.get().onStartCommand(null, 0, 0))
            waitUntil("接收服务端起来", 15.seconds) { graph.server.state.value is ServerState.Running }
        } finally {
            first.destroy()
        }
        waitUntil("接收服务端停下", 15.seconds) { graph.server.state.value == ServerState.Stopped }

        val second = Robolectric.buildService(ReceiveService::class.java, intent).create()
        try {
            second.get().onStartCommand(null, 0, 0)
            waitUntil("接收服务端重新起来", 15.seconds) { graph.server.state.value is ServerState.Running }
        } finally {
            second.destroy()
        }
        waitUntil("接收服务端再停下", 15.seconds) { graph.server.state.value == ServerState.Stopped }
    }
}

/** 对端的消息库。每条到达的消息先记一笔、扣住不存，测试数完再放行。数在去重之前，同一条并发再传一份也看得见 */
private class HoldingArchive(private val gate: CompletableDeferred<Unit>) : MemoryArchive() {
    val arrivals = AtomicInteger()

    override suspend fun append(message: Message): Boolean {
        arrivals.incrementAndGet()
        gate.await()
        return super.append(message)
    }
}
