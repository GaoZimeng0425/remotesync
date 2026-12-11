package dev.local.remotesync.data

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow

/** 消息库。界面靠 [changes] 的变化知道该重新读 */
interface MessageArchive {
    val changes: StateFlow<Long>

    /** 已有同 id、同方向的消息时不写入并返回 false */
    suspend fun append(message: Message): Boolean

    suspend fun update(message: Message)

    /** 发出的和收到的消息各用各的 id 空间，所以按 id 加方向找 */
    suspend fun find(id: String, direction: MessageDirection): Message?

    /** 按对方给的消息 ID 去重，重发的同一条不重复落库 */
    suspend fun existingReceipt(id: String): Receipt? = find(id, MessageDirection.RECEIVED)?.receipt

    suspend fun messages(peerId: String): List<Message>

    suspend fun latestForEachPeer(): Map<String, Message>

    suspend fun inState(state: MessageState): List<Message>

    /** 删掉列表里的这几条，按 id 加方向删，已经不在的跳过。要么都删掉，要么都留着 */
    suspend fun remove(messages: List<Message>)

    fun watch(peerId: String): Flow<List<Message>>
}
