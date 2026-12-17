import Foundation
@testable import RemoteSyncCore

/// 测试里不特别指明时，用 RemoteSync 自己的那几种拒绝。产品代码里这个要显式传，连接层不给默认值
extension RouteTable {
    init(authorize: @escaping @Sendable (String) async -> Bool) {
        self.init(authorize: authorize, failures: ProtocolError.rejections)
    }
}
