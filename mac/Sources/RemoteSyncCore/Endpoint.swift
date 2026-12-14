/// RemoteSync 的端点（SPEC §3.2）。方法、路径、要不要令牌、请求体长什么样，每个端点只在这里写一次：
/// 接收端拿它登记路由，发送端拿它拼请求 */
public enum Endpoint: Hashable, Sendable {
    case info
    case pair
    case messages
    case files
    /// 取截图的三个端点只有 Android 提供（SPEC §3.4），Mac 只请求，收到也按未知路径回 404 */
    case screenshotList
    case screenshotThumbnail
    case screenshotFetch

    /// 文字消息体的上限，1 MiB（SPEC §3.4） */
    public static let textLimit = 1 << 20

    /// 协议的默认端口，两端一致（SPEC §3.1） */
    public static let defaultPort = 57_290

    public var method: String {
        switch self {
        case .info, .screenshotList, .screenshotThumbnail: "GET"
        case .pair, .messages, .files, .screenshotFetch: "POST"
        }
    }

    /// 带参数的路径写成模板，`{id}` 顶一段 */
    public var path: String {
        switch self {
        case .info: "/v1/info"
        case .pair: "/v1/pair"
        case .messages: "/v1/messages"
        case .files: "/v1/files"
        case .screenshotList: "/v1/screenshots"
        case .screenshotThumbnail: "/v1/screenshots/{id}/thumbnail"
        case .screenshotFetch: "/v1/screenshots/{id}/fetch"
        }
    }

    /// 配对还没换来令牌，是唯一不要令牌的端点（SPEC §3.1） */
    public var requiresToken: Bool { self != .pair }

    public var body: RouteTable.BodyShape {
        switch self {
        case .pair, .messages: .small
        case .files: .upload
        case .info, .screenshotList, .screenshotThumbnail, .screenshotFetch: .empty
        }
    }

    public static func screenshotThumbnailPath(id: String) -> String {
        screenshotThumbnail.path.replacingOccurrences(of: "{id}", with: id)
    }

    public static func screenshotFetchPath(id: String) -> String {
        screenshotFetch.path.replacingOccurrences(of: "{id}", with: id)
    }
}

public extension RouteTable {
    /// 按端点登记：方法、路径、要不要令牌、请求体形状都跟着端点走 */
    mutating func route(_ endpoint: Endpoint, handler: @escaping RouteTable.Handler) {
        route(endpoint.method, endpoint.path, requiresToken: endpoint.requiresToken, body: endpoint.body, handler: handler)
    }
}
