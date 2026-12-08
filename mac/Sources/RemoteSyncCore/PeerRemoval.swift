import Foundation

/// 移除一台设备。顺序是文件、会话、对端：哪一步存不下来都停住，对端还留在列表里，再移除一次能接着做完
@MainActor
public enum PeerRemoval {
    /// 返回没删掉的文件所在的目录。文件删不掉不挡住移除，由界面告诉用户
    public static func remove(_ peer: Peer, peers: PeerStore, messages: MessageStore) throws -> [URL] {
        var left = [URL]()
        for message in messages.messages(for: peer.id) where message.direction == .received {
            guard let url = message.fileURL else { continue }
            let directory = url.deletingLastPathComponent()
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // 上一次没删掉的这一次已经不在了，不算
                if FileManager.default.fileExists(atPath: directory.path) { left.append(directory) }
            }
        }
        try messages.removeAll(peerID: peer.id)
        try peers.remove(id: peer.id)
        return left
    }
}
