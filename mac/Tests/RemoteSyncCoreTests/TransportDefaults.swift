import Foundation
@testable import RemoteSyncCore

/// 测试里不特别指明时，用 RemoteSync 自己的那几种拒绝和 Tailscale 的网段。产品代码里这两样都显式传，连接层不给默认值
extension HTTPServer.Options {
    /// 转调时要把连接层那个构造函数的参数写全。少写一个，这一句就可能匹配回它自己，无限递归把栈撑爆（2026-12-17 崩过）
    init(
        port: Int = Endpoint.defaultPort,
        incomingDirectory: URL,
        bearer: BearerToken,
        admission: @escaping @Sendable () -> any Admission = { ConnectionMode.tailscale.network }
    ) {
        self.init(
            port: port, incomingDirectory: incomingDirectory, bearer: bearer, admission: admission,
            maxTextBytes: Endpoint.textLimit, maxFileBytes: 100 << 30, idleTimeout: .seconds(60), discardLimit: 16 << 20
        )
    }
}

extension RouteTable {
    init(authorize: @escaping @Sendable (String) async -> Bool) {
        self.init(authorize: authorize, failures: ProtocolError.rejections)
    }

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        await handle(request, admission: ConnectionMode.tailscale.network)
    }
}
