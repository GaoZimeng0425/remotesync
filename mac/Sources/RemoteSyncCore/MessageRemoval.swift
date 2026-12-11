import Foundation

/// 删掉一组消息和它们带着的文件。顺序是文件、记录：记录存不下来就抛出去，文件已经删了的不恢复
@MainActor
public enum MessageRemoval {
    /// 返回没删掉的文件所在的目录。文件删不掉不挡住删除，由界面告诉用户
    public static func remove(_ messages: [Message], from store: MessageStore) throws -> [URL] {
        var left = [URL]()
        for message in messages where message.direction == .received {
            guard let url = message.fileURL else { continue }
            let directory = url.deletingLastPathComponent()
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // 上一次没删掉的这一次已经不在了，不算
                if FileManager.default.fileExists(atPath: directory.path) { left.append(directory) }
            }
        }
        try store.remove(ids: Set(messages.map(\.id)))
        return left
    }
}
