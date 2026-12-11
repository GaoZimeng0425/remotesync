package dev.local.remotesync

import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.service.NoticeButton
import dev.local.remotesync.service.noticeButton
import org.junit.Assert.assertEquals
import org.junit.Test

/** 新消息通知上那一个按钮的规则（SPEC §4.3） */
class NotificationActionsTest {

    private fun text() = Message(
        id = "notice-plain-text", peerId = "notice-peer", direction = MessageDirection.RECEIVED,
        kind = MessageKind.TEXT, text = "一段要复制的文字", createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
    )

    private fun file() = Message(
        id = "notice-plain-file", peerId = "notice-peer", direction = MessageDirection.RECEIVED,
        kind = MessageKind.FILE, fileName = "季度报表.pdf", mimeType = "application/pdf",
        createdAt = 1, receivedAt = 1, state = MessageState.DELIVERED,
    )

    @Test
    fun `文字消息的按钮是复制`() {
        assertEquals(NoticeButton.COPY, text().noticeButton())
    }

    @Test
    fun `文件消息的按钮是打开`() {
        assertEquals(NoticeButton.OPEN, file().noticeButton())
    }
}
