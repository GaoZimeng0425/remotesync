/// 回车这一下是不是发送（SPEC §5.5「发送键」）。command 是 ⌘ 按着；composing 是输入法还在组字
public enum SendKey {
    public static func sends(enterToSend: Bool, command: Bool, shift: Bool, composing: Bool) -> Bool {
        if composing { return false }
        if command { return true }
        return enterToSend && !shift
    }

    /// 主键盘的回车和小键盘的 Enter
    public static func isReturn(keyCode: Int64) -> Bool {
        keyCode == 36 || keyCode == 76
    }
}
