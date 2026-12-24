package dev.local.remotesync.net

import dev.local.remotesync.data.PeerStore
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlin.time.Duration.Companion.seconds

/**
 * 打招呼（SPEC §4.3）：向每台对端发一次 GET /v1/info，带着这台设备此刻的全部地址，对方按 §3.1 记下来；
 * 应答里带着对方的，这边也记下来。失败一律忽略，不进会话、不弹通知。一轮里各对端并行。
 * 协程取消救不了阻塞读，超时靠打招呼专用的客户端自己：连接和读取都是 5 秒，一台连不上最多拖一轮 10 秒上下。
 * 触发在接收服务那边：前台服务一启动就注册默认网络的回调，系统对当前默认网络立刻回调一次，这就是启动那一轮，
 * 之后默认网络变了再各发一轮；回调注册不上时，启动那一轮由前台服务自己发
 */
class Announcer(
    private val peers: PeerStore,
    private val ownToken: () -> String,
    private val routes: PeerRoutes = PeerRoutes(),
) {
    /** 并行打一轮。一台连不上不影响别的，也不抛 */
    suspend fun announce() {
        val snapshot = peers.peers.value
        if (snapshot.isEmpty()) return
        coroutineScope {
            for (peer in snapshot) {
                launch {
                    runCatching {
                        val answer = PeerClient(peer, ownToken(), routes, connectTimeout = timeout, readTimeout = timeout).probe()
                        val reported = answer.info.addresses
                        if (reported.isNotEmpty()) peers.learn(peer.id, reported, seenAt = answer.host)
                    }
                }
            }
        }
    }

    private companion object {
        val timeout = 5.seconds
    }
}
