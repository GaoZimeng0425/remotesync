/// 收到一条消息时怎么提醒（SPEC §4.3）。watching 是应用在前台、主窗口开着没最小化；sameConversation 是正开着这条消息所在的会话
public enum ArrivalAlert: Equatable {
    case nothing
    case banner
    case bannerWithSoundAndBounce

    /// 响铃和 Dock 弹跳跟着设置走，提示条不受它影响
    public static func decide(watching: Bool, sameConversation: Bool, soundAndBounce: Bool) -> ArrivalAlert {
        guard watching else { return soundAndBounce ? .bannerWithSoundAndBounce : .banner }
        return sameConversation ? .nothing : .banner
    }
}
