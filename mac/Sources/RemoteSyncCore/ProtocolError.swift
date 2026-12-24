import Foundation
import RemoteLinkCore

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

    static func badAddress(host: String, port: Int) -> SendFailure {
        .transport("地址「\(host)」或端口 \(port) 不合法，请检查后重试。")
    }
}

public enum FailureText {
    /// 把任意错误翻成一句给用户看的话。[hosts] 是对端能走的地址，[link] 是本机此刻的链路。
    /// 连接层面没走通时问链路一句：本机没连上网、对端在 Tailscale 上确切不在线，它确切知道才说（SPEC §5.1）
    public static func describe(_ error: any Error, hosts: [String] = [], link: NetworkLink = NetworkLink()) async -> String {
        switch error {
        case let failure as SendFailure:
            return detail(failure)
        case let error as ProtocolError:
            return error.message
        case let urlError as URLError:
            if let trouble = await link.trouble(reaching: hosts) { return trouble }
            return transport(urlError.errorCode, fallback: urlError.localizedDescription, hosts: hosts)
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

    /// 连接层面没走通，链路也说不出原因。能确切分清的只有对方的名字解析不了，别的不猜
    private static func transport(_ code: Int, fallback: String, hosts: [String]) -> String {
        switch code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return nameNotResolved(hosts.first { NetAddress($0) == nil })
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut:
            return unreachable
        default:
            return fallback
        }
    }

    /// 本机的 Tailscale 没在正常运行时该说的那一句。在运行，或者旧版本的输出里没有这个键，是 nil
    static func localTrouble(backendState: String?) -> String? {
        switch backendState {
        case "NeedsLogin": "这台设备的 Tailscale 需要重新登录。在菜单栏的 Tailscale 里登录后重试"
        case "Running", nil, "": nil
        default: noTailscale
        }
    }

    static func nameNotResolved(_ host: String?) -> String {
        let name = host.map { "「\($0)」" } ?? ""
        return "解析不了对方的名字\(name)。请确认这台设备的 Tailscale 已连接，再检查地址有没有填对"
    }

    static let unreachable = "无法连接到对方设备，请确认对方已打开 RemoteSync，并且两台设备连着同一个网络"
    /// 本机一种网都没连上
    static let offline = "这台设备没有连上网络。请先打开 Tailscale、飞连，或者连上一个局域网再重试"
    static let noTailscale = "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试"
    /// 对端只有私网地址，本机没有私网地址
    static let noPrivateNetwork = "这台设备没有连上飞连或局域网。请先连上再重试"
    /// 对方那台机器是通的，端口上却没有程序在听。多半是 RemoteSync 没开，不敢说死，所以带「多半」
    static let notListening = "对方多半没有打开 RemoteSync。请在对方设备打开 RemoteSync 后重试"
    /// 401：对方在接收，只是不认这台设备
    static let pairingExpired = "配对已失效，请重新配对"
}
