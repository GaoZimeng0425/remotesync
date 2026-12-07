import Foundation

/// control.json：转发进程靠它找到运行中的应用。pid 只用来判存活。
public struct ControlEndpoint: Codable, Sendable, Hashable {
    public var port: Int
    public var token: String
    public var pid: Int32

    public init(port: Int, token: String, pid: Int32) {
        self.port = port
        self.token = token
        self.pid = pid
    }
}

public struct ControlEndpointFile: Sendable {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// 原子写，之后把权限收到 0600（.atomic 会按默认权限重建文件）
    public func write(_ endpoint: ControlEndpoint) throws {
        let data = try Wire.encode(endpoint)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func delete() {
        try? FileManager.default.removeItem(at: url)
    }

    /// 缺失或损坏都是 nil：转发进程据此走「应用不可用」的应答
    public func read() -> ControlEndpoint? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Wire.decoder.decode(ControlEndpoint.self, from: data)
    }
}

public extension AppPaths {
    var controlFile: URL { root.appending(path: "control.json") }
}
