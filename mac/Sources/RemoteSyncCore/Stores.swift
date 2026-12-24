import Foundation
import Observation
import RemoteLinkCore
import Synchronization

public struct AppPaths: Sendable, Hashable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// 设了 REMOTESYNC_DATA_DIR 就用它，自动化验证靠它和真实数据隔开
    public static func standard() -> AppPaths {
        resolve(
            applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
            override: ProcessInfo.processInfo.environment["REMOTESYNC_DATA_DIR"]
        )
    }

    public static func resolve(applicationSupport: URL, override: String?) -> AppPaths {
        if let override, !override.isEmpty {
            return AppPaths(root: URL(filePath: override, directoryHint: .isDirectory))
        }
        return AppPaths(root: applicationSupport.appending(path: "RemoteSync", directoryHint: .isDirectory))
    }

    public var configFile: URL { root.appending(path: "config.json") }
    public var peersFile: URL { root.appending(path: "peers.json") }
    public var messagesFile: URL { root.appending(path: "messages.json") }
    public var receivedDirectory: URL { root.appending(path: "Received", directoryHint: .isDirectory) }
    /// 文件上传过程中写一半的地方；上传完成会被挪进 receivedDirectory
    public var incomingDirectory: URL { root.appending(path: "Incoming", directoryHint: .isDirectory) }
    /// 粘贴进来的位图落在这里。它们只是剪贴板的副本，没发出去的不必留过这次运行
    public var pastedDirectory: URL { root.appending(path: "Pasted", directoryHint: .isDirectory) }

    public func prepare() throws {
        for directory in [root, receivedDirectory, incomingDirectory, pastedDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let incoming = (try? FileManager.default.contentsOfDirectory(at: incomingDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in incoming where url.pathExtension == "part" {
            try? FileManager.default.removeItem(at: url)
        }
        let pasted = (try? FileManager.default.contentsOfDirectory(at: pastedDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in pasted {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

@MainActor
enum JSONFile {
    static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            // 内容损坏：另存一份留底，再从空开始，不覆盖用户数据也不卡住启动
            let backup = url.appendingPathExtension("corrupt-\(Time.nowMilliseconds())")
            try? FileManager.default.moveItem(at: url, to: backup)
            return nil
        }
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

@MainActor @Observable
public final class ConfigStore {
    public private(set) var config: LocalConfig
    /// 给事件循环线程同步校验令牌用的快照，随 config 一起更新
    public let bearer: BearerToken
    private let fileURL: URL

    public init(fileURL: URL, fallbackDeviceName: String) {
        self.fileURL = fileURL
        let initial: LocalConfig
        if let saved = JSONFile.read(LocalConfig.self, from: fileURL) {
            initial = saved
        } else {
            // 首次启动就落盘：令牌从此固定，否则没改过设置前每次重启都会换一个，已配对的设备全部失效
            let fresh = LocalConfig(deviceName: fallbackDeviceName)
            try? JSONFile.write(fresh, to: fileURL)
            initial = fresh
        }
        config = initial
        bearer = BearerToken(initial.token)
    }

    public func update(_ edit: (inout LocalConfig) -> Void) throws {
        var next = config
        edit(&next)
        next.deviceName = next.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.deviceName.isEmpty, (1 ... 65_535).contains(next.port) else {
            throw ConfigError.invalid
        }
        try JSONFile.write(next, to: fileURL)
        config = next
        bearer.update(next.token)
    }

    /// 旧令牌全部作废：已配对的设备必须重新配对
    public func regenerateToken() throws {
        try update { $0.token = AccessToken.generate() }
    }
}

public enum ConfigError: Error {
    case invalid
}

@MainActor @Observable
public final class PeerStore {
    public private(set) var peers: [Peer] = []
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
        peers = JSONFile.read([Peer].self, from: fileURL) ?? []
    }

    public func peer(id: UUID) -> Peer? {
        peers.first { $0.id == id }
    }

    /// 按连接来源认对端：来源是 IP 时按规范形式比较，对上的可能是它的地址，也可能是它登记过的任一地址
    public func peer(matchingAddress address: String) -> Peer? {
        peers.first { peer in
            HostName.same(peer.host, address)
                || (peer.addresses ?? []).contains { HostName.same($0, address) }
        }
    }

    /// 按发送方令牌头认对端（SPEC §3.1）：对端记录里的 token 是配对时对方留下的它自己的令牌
    public func peer(matchingToken token: String) -> Peer? {
        peers.first { AccessToken.matches($0.token, token) }
    }

    /// 认对端（SPEC §3.1），发消息、传文件、取截图和 /v1/info 走同一条路：先按发送方令牌头认，认出来就把它报的地址记下；
    /// 旧版本不报，来源地址是没见过的就把它挪过去——飞连的地址每次重连都会变，靠这一条跟住对端；
    /// 没带头或对不上，再按来源地址认（旧版本的对端）；都对不上就是没配过对
    public func peer(from remote: RemoteHost) throws -> Peer {
        let address = remote.address
        if let token = remote.senderToken.map(Tokens.normalize), !token.isEmpty, let matched = peer(matchingToken: token) {
            if let reported = remote.reportedAddresses {
                return try learn(id: matched.id, addresses: reported, seenAt: address) ?? matched
            }
            let known = HostName.same(matched.host, address)
                || (matched.addresses ?? []).contains { HostName.same($0, address) }
            if !known {
                try move(id: matched.id, to: address)
                return peers.first { $0.id == matched.id } ?? matched
            }
            return matched
        }
        guard let byAddress = peer(matchingAddress: address) else { throw ProtocolError.unauthorized }
        return byAddress
    }

    /// 记下对端报来的全部地址（SPEC §3.1）。[source] 是和它打通的那个地址。host 是 IP 又不在名单里了就换成它，
    /// 是名字就留着。返回记完以后的那条；没有变化不写盘，写不下来时内存不变
    @discardableResult
    public func learn(id: UUID, addresses reported: [String], seenAt source: String) throws -> Peer? {
        guard let index = peers.firstIndex(where: { $0.id == id }) else { return nil }
        let known = PeerAddresses.accepted(reported, seenAt: source)
        guard let first = known.first else { return peers[index] }
        var updated = peers
        updated[index].addresses = known
        if NetAddress(peers[index].host) != nil, !known.contains(HostName.canonical(peers[index].host)) {
            let seen = HostName.canonical(source)
            updated[index].host = known.contains(seen) ? seen : first
        }
        guard updated != peers else { return peers[index] }
        try JSONFile.write(updated, to: fileURL)
        peers = updated
        return updated[index]
    }

    /// 把一条对端挪到新地址：host 换成规范形式的新地址，addresses 换成只有它
    public func move(id: UUID, to address: String) throws {
        guard let index = peers.firstIndex(where: { $0.id == id }) else { return }
        let canonical = HostName.canonical(address)
        peers[index].host = canonical
        peers[index].addresses = [canonical]
        try persist()
    }

    /// 同一地址只留一条；重新配对会更新名字与令牌。返回最终留下的那条。
    /// 地址相同的判据放宽到 IP：一次配对记的是 MagicDNS 名、另一次记的是 IP 时也认作同一台。
    /// 私网地址只比两边的 host：两个局域网里会有同一个 192.168.1.5，它们是两台设备。
    /// 令牌相等也是同一台（SPEC §3.4）：换地址再来配对时照新记录换，不并地址
    @discardableResult
    public func upsert(_ peer: Peer) throws -> Peer {
        if let index = peers.firstIndex(where: { AccessToken.matches($0.token, peer.token) }) {
            let previous = peers[index]
            var merged = peer
            merged.id = previous.id
            merged.createdAt = previous.createdAt
            // 别名只在本机，重新配对不改它
            merged.alias = previous.alias
            peers[index] = merged
            try persist()
            return merged
        }
        if let index = peers.firstIndex(where: { existing in
            HostName.same(existing.host, peer.host)
                || (peer.addresses ?? []).contains { address in
                    PeerChannel.of(address)?.isReused != true &&
                        (HostName.same(existing.host, address)
                            || (existing.addresses ?? []).contains { HostName.same($0, address) })
                }
        }) {
            let previous = peers[index]
            var merged = peer
            merged.id = previous.id
            merged.createdAt = previous.createdAt
            merged.alias = previous.alias
            // 两边知道的 IP 都留下，之后换一种地址配对也还认得
            var known = Set((previous.addresses ?? []) + (peer.addresses ?? []))
            if NetAddress(previous.host) != nil { known.insert(HostName.canonical(previous.host)) }
            merged.addresses = known.sorted()
            peers[index] = merged
            try persist()
            return merged
        }
        peers.append(peer)
        try persist()
        return peer
    }

    /// 本机给设备起别名：nil 是清掉。对端不存在时不动；先写盘再改内存，写不下来时内存不变
    public func rename(id: UUID, alias: String?) throws {
        guard let index = peers.firstIndex(where: { $0.id == id }) else { return }
        var updated = peers
        updated[index].alias = alias
        try JSONFile.write(updated, to: fileURL)
        peers = updated
    }

    /// 先写盘再改内存：写不下来时对端还留在列表里，移除设备的后半段靠它停在原地
    public func remove(id: UUID) throws {
        let remaining = peers.filter { $0.id != id }
        try JSONFile.write(remaining, to: fileURL)
        peers = remaining
    }

    private func persist() throws {
        try JSONFile.write(peers, to: fileURL)
    }
}

public extension Peer {
    static func normalized(_ host: String) -> String {
        host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

@MainActor @Observable
public final class MessageStore {
    public private(set) var messages: [Message] = []
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
        messages = JSONFile.read([Message].self, from: fileURL) ?? []
        messages.sort(by: Message.precedes)
    }

    public func messages(for peerID: UUID) -> [Message] {
        messages.filter { $0.peerID == peerID }
    }

    public func find(id: UUID) -> Message? {
        messages.first { $0.id == id }
    }

    public func lastMessage(for peerID: UUID) -> Message? {
        messages(for: peerID).last
    }

    /// 只看收到的消息：对端拿本机发过的消息 ID 来撞，不该被当成重发而悄悄丢弃
    public func existingReceipt(id: UUID) -> Receipt? {
        messages.first { $0.id == id && $0.direction == .received }?.receipt
    }

    /// 最近收到的几条，新的在前。按本机收到的时间排，不看发送方的时钟
    public func recentlyReceived(limit: Int) -> [Message] {
        guard limit > 0 else { return [] }
        // 库里的下标做平局裁决：同一毫秒收到的，排在后面的算更新
        return messages.indices
            .filter { messages[$0].direction == .received }
            .sorted(by: { lhs, rhs in
                (messages[lhs].receivedAt ?? 0, lhs) > (messages[rhs].receivedAt ?? 0, rhs)
            })
            .prefix(limit)
            .map { messages[$0] }
    }

    public func append(_ message: Message) throws {
        messages.append(message)
        messages.sort(by: Message.precedes)
        try persist()
    }

    public func update(_ message: Message) throws {
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        messages[index] = message
        try persist()
    }

    /// 先写盘再改内存：写不下来时消息原样留着，删到一半能停在原地。移除设备清掉整个会话也走这里
    public func remove(ids: Set<UUID>) throws {
        let remaining = messages.filter { !ids.contains($0.id) }
        try JSONFile.write(remaining, to: fileURL)
        messages = remaining
    }

    private func persist() throws {
        try JSONFile.write(messages, to: fileURL)
    }
}

public extension Message {
    var receipt: Receipt {
        Receipt(id: id, receivedAt: receivedAt ?? createdAt)
    }

    /// 两台设备的时钟不一致时，这个顺序也不会抖
    static func precedes(_ lhs: Message, _ rhs: Message) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        if lhs.receivedAt != rhs.receivedAt { return (lhs.receivedAt ?? 0) < (rhs.receivedAt ?? 0) }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

@MainActor @Observable
public final class TransferProgress {
    /// 不标 nonisolated 会跟着外面的类隔离到主线程，后台的 TransferTracker 就构造不了它
    nonisolated public struct Entry: Sendable, Equatable {
        public let fraction: Double
        public let bytesPerSecond: Double?
        public let remainingSeconds: TimeInterval?

        public init(fraction: Double, bytesPerSecond: Double?, remainingSeconds: TimeInterval?) {
            self.fraction = min(max(fraction, 0), 1)
            self.bytesPerSecond = bytesPerSecond
            self.remainingSeconds = remainingSeconds
        }
    }

    public private(set) var entries: [UUID: Entry] = [:]

    public init() {}

    public func update(_ entry: Entry, for id: UUID) {
        entries[id] = entry
    }

    public func clear(_ id: UUID) {
        entries[id] = nil
    }

    public func entry(for id: UUID) -> Entry? {
        entries[id]
    }
}
