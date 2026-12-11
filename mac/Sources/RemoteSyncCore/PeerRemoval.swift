import Foundation

/// 移除一台设备。顺序是文件、会话、对端：哪一步存不下来都停住，对端还留在列表里，再移除一次能接着做完
@MainActor
public enum PeerRemoval {
    /// 返回没删掉的文件所在的目录。文件删不掉不挡住移除，由界面告诉用户
    public static func remove(_ peer: Peer, peers: PeerStore, messages: MessageStore) throws -> [URL] {
        let left = try MessageRemoval.remove(messages.messages(for: peer.id), from: messages)
        try peers.remove(id: peer.id)
        return left
    }
}
