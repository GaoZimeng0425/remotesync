package dev.local.remotesync

import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageAction
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.newId
import org.junit.Assert.assertEquals
import org.junit.Test

/** 一条消息长按出来有哪些操作。和 Mac 的 MessageActionTests 是同一组用例 */
class MessageActionTest {
    private fun message(
        kind: MessageKind,
        direction: MessageDirection,
        state: MessageState = MessageState.DELIVERED,
        fileName: String? = null,
        mimeType: String? = null,
    ) = Message(
        newId(), "peer", direction, kind, createdAt = 1, state = state, fileName = fileName, mimeType = mimeType,
    )

    @Test
    fun `收到的文字能复制和删除`() {
        assertEquals(listOf(MessageAction.COPY, MessageAction.DELETE), message(MessageKind.TEXT, MessageDirection.RECEIVED).actions(fileExists = false))
    }

    @Test
    fun `自己发的文字不管送达没有都能复制和删除`() {
        assertEquals(listOf(MessageAction.COPY, MessageAction.DELETE), message(MessageKind.TEXT, MessageDirection.SENT).actions(fileExists = false))
        assertEquals(
            listOf(MessageAction.COPY, MessageAction.DELETE),
            message(MessageKind.TEXT, MessageDirection.SENT, MessageState.FAILED).actions(fileExists = false),
        )
    }

    @Test
    fun `收到的文件还在时能打开分享另存和删除`() {
        assertEquals(
            listOf(MessageAction.OPEN, MessageAction.SHARE, MessageAction.SAVE_TO, MessageAction.DELETE),
            message(MessageKind.FILE, MessageDirection.RECEIVED, fileName = "纪要.pdf", mimeType = "application/pdf").actions(fileExists = true),
        )
    }

    @Test
    fun `收到的图片多一条存进相册，收到的安装包多一条安装`() {
        assertEquals(
            listOf(MessageAction.OPEN, MessageAction.SHARE, MessageAction.SAVE_TO, MessageAction.SAVE_TO_GALLERY, MessageAction.DELETE),
            message(MessageKind.FILE, MessageDirection.RECEIVED, fileName = "截图.png", mimeType = "image/png").actions(fileExists = true),
        )
        assertEquals(
            listOf(MessageAction.INSTALL, MessageAction.OPEN, MessageAction.SHARE, MessageAction.SAVE_TO, MessageAction.DELETE),
            message(MessageKind.FILE, MessageDirection.RECEIVED, fileName = "应用.apk", mimeType = "application/octet-stream").actions(fileExists = true),
        )
    }

    @Test
    fun `收到的文件已经不在时只能删`() {
        assertEquals(
            listOf(MessageAction.DELETE),
            message(MessageKind.FILE, MessageDirection.RECEIVED, fileName = "截图.png", mimeType = "image/png").actions(fileExists = false),
        )
    }

    @Test
    fun `自己发的文件只能删`() {
        assertEquals(
            listOf(MessageAction.DELETE),
            message(MessageKind.FILE, MessageDirection.SENT, fileName = "截图.png", mimeType = "image/png").actions(fileExists = true),
        )
    }

    @Test
    fun `还在路上的文件只有取消发送`() {
        for (state in listOf(MessageState.QUEUED, MessageState.SENDING)) {
            assertEquals(
                listOf(MessageAction.CANCEL_SEND),
                message(MessageKind.FILE, MessageDirection.SENT, state, "截图.png", "image/png").actions(fileExists = true),
            )
        }
    }

    @Test
    fun `还在路上的文字什么操作都没有`() {
        for (state in listOf(MessageState.QUEUED, MessageState.SENDING)) {
            assertEquals(emptyList<MessageAction>(), message(MessageKind.TEXT, MessageDirection.SENT, state).actions(fileExists = false))
        }
    }
}
