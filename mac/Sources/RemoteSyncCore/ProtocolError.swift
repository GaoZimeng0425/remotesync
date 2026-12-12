import Foundation

/// 接收方按协议返回的错误：每个都对应一个 HTTP 状态码和一个稳定的错误码（SPEC §3.5）
public enum ProtocolError: Error, Sendable, Hashable {
    case unauthorized
    case forbiddenNetwork(ConnectionMode)
    case declined
    case notInForeground
    case busy
    case pairTimeout
    case badRequest(String)
    case tooLarge
    case notFound
    case internalError(String)

    public var status: Int {
        switch self {
        case .unauthorized: 401
        case .forbiddenNetwork, .declined: 403
        case .notInForeground, .busy: 409
        case .pairTimeout: 504
        case .badRequest: 400
        case .tooLarge: 413
        case .notFound: 404
        case .internalError: 500
        }
    }

    public var code: String {
        switch self {
        case .unauthorized: "unauthorized"
        case .forbiddenNetwork: "forbidden_network"
        case .declined: "declined"
        case .notInForeground: "not_in_foreground"
        case .busy: "busy"
        case .pairTimeout: "pair_timeout"
        case .badRequest: "bad_request"
        case .tooLarge: "too_large"
        case .notFound: "not_found"
        case .internalError: "internal"
        }
    }

    /// 给对方设备上的用户看的说明
    public var message: String {
        switch self {
        case .unauthorized: "配对已失效"
        case .forbiddenNetwork(let mode): mode == .feilian ? "只接受来自飞连或局域网的连接" : "只接受来自 Tailscale 网络的连接"
        case .declined: "对方拒绝了配对"
        case .notInForeground: "对方需要先打开 RemoteSync"
        case .busy: "对方正忙"
        case .pairTimeout: "对方没有响应"
        case .badRequest(let detail): "请求无效：\(detail)"
        case .tooLarge: "内容超过大小上限"
        case .notFound: "接口不存在"
        case .internalError(let detail): "对方处理失败：\(detail)"
        }
    }

    public var response: HTTPResponse {
        .error(self)
    }
}

public enum SendFailure: Error, Sendable, Hashable {
    case rejected(status: Int, code: String?, message: String?)
    case transport(String)
    /// 配对那头回了，但端口或令牌用不了
    case incompleteReply
}

public enum FailureText {
    public static func describe(_ error: any Error) -> String {
        describe(error, host: nil, status: nil)
    }

    /// 连接没走通时，[status] 是此刻本机的 Tailscale 状态，[host] 是对端记的地址。有它们才能把「谁没连上」说准
    public static func describe(_ error: any Error, host: String?, status: TailscaleStatus?) -> String {
        describe(error, host: host, status: status, mode: .tailscale, hasPrivateAddress: true)
    }

    /// 飞连方式下不问 Tailscale：[hasPrivateAddress] 是本机此刻有没有私网地址，一张都没有就说明没连上飞连
    public static func describe(
        _ error: any Error,
        host: String?,
        status: TailscaleStatus?,
        mode: ConnectionMode,
        hasPrivateAddress: Bool
    ) -> String {
        switch error {
        case let failure as SendFailure:
            describe(failure)
        case let error as ProtocolError:
            error.message
        case let urlError as URLError:
            transport(
                urlError.errorCode, fallback: urlError.localizedDescription, host: host,
                status: mode == .tailscale ? status : nil, mode: mode, hasPrivateAddress: hasPrivateAddress
            )
        default:
            error.localizedDescription
        }
    }

    /// 这一类失败是在连对方的路上断的，问一下 Tailscale 能说得更准
    public static func isConnectionTrouble(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return connectionCodes.contains(urlError.errorCode)
    }

    private static let connectionCodes: Set<Int> = [
        NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
        NSURLErrorDNSLookupFailed, NSURLErrorTimedOut,
    ]

    public static func describe(_ failure: SendFailure) -> String {
        switch failure {
        case let .rejected(_, code, message):
            switch code {
            case "unauthorized": pairingExpired
            case "declined": "对方拒绝了配对"
            case "not_in_foreground": "请在对方设备打开 RemoteSync 后重试"
            case "busy": "对方正忙，稍后再试"
            case "pair_timeout": "对方没有响应"
            case "too_large": "内容超过对方的大小上限"
            default: message.map { "对方拒绝了请求：\($0)" } ?? "对方拒绝了请求"
            }
        case let .transport(detail):
            detail
        case .incompleteReply:
            "对方返回的配对信息不完整"
        }
    }

    /// 连接层面没走通。能确切分清的说清楚：本机的 Tailscale 没连着、要重新登录、对方在 Tailscale 上不在线、对方的名字解析不了。其余的不猜。
    /// 飞连方式下分得清的只剩两种：本机一张私网地址都没有、对方的名字解析不了（SPEC §5.1）
    private static func transport(
        _ code: Int,
        fallback: String,
        host: String?,
        status: TailscaleStatus?,
        mode: ConnectionMode,
        hasPrivateAddress: Bool
    ) -> String {
        if mode == .feilian {
            if !hasPrivateAddress { return feilianNotConnected }
            switch code {
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return nameNotResolved(host, mode: mode)
            case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut:
                return unreachable(mode)
            default:
                return fallback
            }
        }
        if let status {
            if let local = localTrouble(backendState: status.backendState) {
                return local
            }
            if let host, let device = status.device(forHost: host), !device.online {
                return "对方设备在 Tailscale 上不在线\(Formatters.lastSeen(device.lastSeen))。请在对方设备打开 Tailscale 后重试"
            }
        }
        switch code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return nameNotResolved(host, mode: mode)
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut:
            return unreachable(mode)
        default:
            return fallback
        }
    }

    /// 本机的 Tailscale 没在正常运行时该说的那一句。在运行，或者旧版本的输出里没有这个键，是 nil
    static func localTrouble(backendState: String?) -> String? {
        switch backendState {
        case "NeedsLogin": "这台设备的 Tailscale 需要重新登录。在菜单栏的 Tailscale 里登录后重试"
        case "Running", nil, "": nil
        default: "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试"
        }
    }

    static func nameNotResolved(_ host: String?, mode: ConnectionMode = .tailscale) -> String {
        let name = host.map { "「\($0)」" } ?? ""
        let rest = mode == .feilian ? "请确认这台设备的飞连已连接" : "请确认这台设备的 Tailscale 已连接"
        return "解析不了对方的名字\(name)。\(rest)，再检查地址有没有填对"
    }

    static func unreachable(_ mode: ConnectionMode = .tailscale) -> String {
        mode == .feilian
            ? "无法连接到对方设备，请确认对方已打开 RemoteSync 且飞连在线"
            : "无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线"
    }

    /// 本机一张私网地址都没有，飞连没连上
    static let feilianNotConnected = "这台设备没有连上飞连。请先连上飞连再重试"
    /// 对方那台机器是通的，端口上却没有程序在听。多半是 RemoteSync 没开，不敢说死，所以带「多半」
    static let notListening = "对方多半没有打开 RemoteSync。请在对方设备打开 RemoteSync 后重试"
    /// 401：对方在接收，只是不认这台设备
    static let pairingExpired = "配对已失效，请重新配对"
}
