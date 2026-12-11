import Foundation

/// Dock 图标上的发送结果角标（SPEC §4.3）。只记现在该标什么；标多久由 AppModel 定时，时间到了问它一句
public struct SendBadge: Equatable, Sendable {
    public enum Mark: Equatable, Sendable {
        case delivered
        case failed

        public var label: String {
            switch self {
            case .delivered: "✓"
            case .failed: "!"
            }
        }

        /// 在路上的消息还没有结果
        public init?(_ state: DeliveryState) {
            switch state {
            case .delivered: self = .delivered
            case .failed: self = .failed
            case .queued, .sending: return nil
            }
        }
    }

    public private(set) var mark: Mark?
    /// 发失败的那条消息所在的会话。用户打开它就是看到了，角标不用再留
    public private(set) var failedPeerID: UUID?

    public init() {}

    /// 有了一个结果，回 true 表示角标要跟着变。[watching] 是用户正开着这个会话，结果已经在眼前。
    /// 同一个结果再来一次也回 true：「✓」要重新计时
    @discardableResult
    public mutating func settle(_ new: Mark, peerID: UUID, watching: Bool) -> Bool {
        guard !watching else { return false }
        mark = new
        failedPeerID = new == .failed ? peerID : nil
        return true
    }

    /// 用户切回了 RemoteSync
    @discardableResult
    public mutating func appActivated() -> Bool {
        clear()
    }

    /// 用户打开了某个会话，nil 是一台设备都没选中
    @discardableResult
    public mutating func openedConversation(_ peerID: UUID?) -> Bool {
        guard let peerID, failedPeerID == peerID else { return false }
        return clear()
    }

    /// 「✓」留够了时间。「!」不受影响
    @discardableResult
    public mutating func lingerEnded() -> Bool {
        guard mark == .delivered else { return false }
        return clear()
    }

    private mutating func clear() -> Bool {
        guard mark != nil else { return false }
        mark = nil
        failedPeerID = nil
        return true
    }
}
