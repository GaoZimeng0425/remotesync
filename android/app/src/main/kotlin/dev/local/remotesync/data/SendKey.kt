package dev.local.remotesync.data

/** 回车这一下是不是发送（SPEC §5.5「发送键」）。[command] 是 Ctrl 或 ⌘ 按着，[composing] 是输入法还在组字 */
object SendKey {
    fun sends(enterToSend: Boolean, command: Boolean, shift: Boolean, composing: Boolean): Boolean =
        !composing && (command || (enterToSend && !shift))

    /** 开关开着时的 Shift+回车是换行。系统的多行输入框对这一下没有动作，换行得由应用自己插 */
    fun breaksLine(enterToSend: Boolean, command: Boolean, shift: Boolean, composing: Boolean): Boolean =
        !composing && !command && enterToSend && shift
}
