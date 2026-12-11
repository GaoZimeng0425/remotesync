import Foundation

/// 本机给设备起的别名（SPEC §4.1、§5.5「设备改名」）。去掉首尾空白；空的或者只有空白就是没有别名
public enum PeerAlias {
    public static func normalize(_ input: String?) -> String? {
        guard let trimmed = input?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

public extension Peer {
    /// 显示用的名字：有别名用它，没有用对方报的
    var displayName: String { PeerAlias.normalize(alias) ?? name }
}
