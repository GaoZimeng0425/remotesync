import Foundation

/// 应用进程里的执行者：挑设备、入队、等结果，再把结果写成给 AI 看的一句话。
@MainActor
public final class AgentRunner: AgentBackend {
    private let peers: PeerStore
    private let sender: Sender

    public init(peers: PeerStore, sender: Sender) {
        self.peers = peers
        self.sender = sender
    }

    public func run(_ command: AgentCommand) async throws -> String {
        switch command {
        case .listDevices:
            return try listDevices()
        case .sendText(let device, let text):
            let peer = try pick(device)
            guard let id = try sender.sendText(text, to: peer.id) else {
                throw AgentFailure(reason: "要发送的文字去掉首尾空白后是空的")
            }
            return try await settled(id, what: "文字", to: peer)
        case .sendFile(let device, let path):
            let peer = try pick(device)
            let url = try Self.fileURL(path)
            let size = try FileMeta(for: url).fileSize
            let id = try sender.sendFile(at: url, to: peer.id)
            return try await settled(id, what: "「\(url.lastPathComponent)」（\(Formatters.fileSize(size))）", to: peer)
        }
    }

    private func listDevices() throws -> String {
        let peers = peers.peers
        guard !peers.isEmpty else {
            throw AgentFailure(reason: Self.nothingPaired)
        }
        return peers.map { peer in
            let platform = peer.platform.map { "（\($0)）" } ?? ""
            return "\(peer.displayName)\(platform) \(Peer.bracketed(peer.host)):\(peer.port)"
        }.joined(separator: "\n")
    }

    private func pick(_ query: String?) throws -> Peer {
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch DevicePicker.pick(query, among: peers.peers) {
        case .matched(let peer):
            return peer
        case .nonePaired:
            throw AgentFailure(reason: Self.nothingPaired)
        case .notFound(let candidates):
            throw AgentFailure(reason: "没有叫「\(trimmed)」的设备，已配对的是：\(Self.list(candidates))")
        case .ambiguous(let candidates):
            throw AgentFailure(
                reason: trimmed.isEmpty
                    ? "已配对的不止一台：\(Self.list(candidates))。请用 device 指定一台"
                    : "「\(trimmed)」对上了多台设备：\(Self.list(candidates))。请把 device 写得更具体一些"
            )
        }
    }

    private static func list(_ names: [String]) -> String {
        names.joined(separator: "、")
    }

    private func settled(_ id: UUID, what: String, to peer: Peer) async throws -> String {
        switch await sender.outcome(of: id) {
        case .delivered:
            return "已把\(what)发到「\(peer.displayName)」，消息 ID \(id.uuidString)"
        case .failed(let reason):
            throw AgentFailure(reason: "没发到「\(peer.displayName)」：\(reason)")
        }
    }

    /// 应用进程的当前目录不是 AI 的工作目录，相对路径找不到 AI 指的文件，所以只认绝对路径。开头的 ~ 会展开
    static func fileURL(_ path: String) throws -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw AgentFailure(reason: "path 要写绝对路径，收到的是「\(path)」")
        }
        let url = URL(filePath: expanded)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory) else {
            throw AgentFailure(reason: "找不到文件「\(path)」，请确认路径写对了")
        }
        guard !isDirectory.boolValue else {
            throw AgentFailure(reason: "「\(url.lastPathComponent)」是文件夹，暂不支持发送文件夹，可以先压缩成一个文件再发")
        }
        return url
    }

    private static let nothingPaired = "还没有已配对的设备，请先在 RemoteSync 里配对"
}
