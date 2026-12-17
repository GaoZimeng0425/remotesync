import Foundation

/// 接收方按协议返回的错误：每个都对应一个 HTTP 状态码和一个稳定的错误码（SPEC §3.5）
public enum ProtocolError: Error, Sendable, Hashable, HTTPRejection {
    case unauthorized
    case forbiddenNetwork(String)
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
        case .forbiddenNetwork(let text): text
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
}

/// RemoteSync 给连接层的那几种拒绝，都是 ProtocolError，错误码和那句话见 SPEC §3.5
public extension ProtocolError {
    static var rejections: HTTPRejections {
        HTTPRejections(
            notFound: ProtocolError.notFound,
            unauthorized: ProtocolError.unauthorized,
            tooLarge: ProtocolError.tooLarge,
            badRequest: { ProtocolError.badRequest($0) },
            internalError: { ProtocolError.internalError($0) }
        )
    }
}

public enum SendFailure: Error, Sendable, Hashable {
    case rejected(status: Int, code: String?, message: String?)
    case transport(String)
    /// 配对那头回了，但端口或令牌用不了
    case incompleteReply
}

public enum FailureText {
    /// 把任意错误翻成一句给用户看的话。[host] 是对端记的地址，[link] 是本机此刻的链路。
    /// 连接层面没走通时问链路一句：本机这种网没连上、对端在 Tailscale 上确切不在线，它确切知道才说（SPEC §5.1）
    public static func describe(_ error: any Error, host: String? = nil, link: any NetworkLink = TailscaleLink()) async -> String {
        switch error {
        case let failure as SendFailure:
            return detail(failure)
        case let error as ProtocolError:
            return error.message
        case let urlError as URLError:
            let trouble = await link.trouble(reaching: host)
            return transport(urlError.errorCode, fallback: urlError.localizedDescription, host: host, link: link, trouble: trouble)
        default:
            return error.localizedDescription
        }
    }

    /// 对方怎么回的、自己这边哪里没做完，失败原因里带着的那一句
    private static func detail(_ failure: SendFailure) -> String {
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

    /// 连接层面没走通。链路确切知道的原因优先；其余能确切分清的只有对方的名字解析不了，别的不猜
    private static func transport(_ code: Int, fallback: String, host: String?, link: any NetworkLink, trouble: String?) -> String {
        if let trouble { return trouble }
        switch code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return nameNotResolved(host, link: link)
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut:
            return unreachable(link: link)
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

    static func nameNotResolved(_ host: String?, link: any NetworkLink) -> String {
        let name = host.map { "「\($0)」" } ?? ""
        return "解析不了对方的名字\(name)。请确认这台设备的\(link.inlineName)已连接，再检查地址有没有填对"
    }

    static func unreachable(link: any NetworkLink) -> String {
        "无法连接到对方设备，请确认对方已打开 RemoteSync 且\(link.inlineName)在线"
    }

    /// 本机一张私网地址都没有，飞连没连上
    static let feilianNotConnected = "这台设备没有连上飞连。请先连上飞连再重试"
    /// 对方那台机器是通的，端口上却没有程序在听。多半是 RemoteSync 没开，不敢说死，所以带「多半」
    static let notListening = "对方多半没有打开 RemoteSync。请在对方设备打开 RemoteSync 后重试"
    /// 401：对方在接收，只是不认这台设备
    static let pairingExpired = "配对已失效，请重新配对"
}
