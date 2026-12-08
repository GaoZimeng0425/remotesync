import Foundation

/// 接收方按协议返回的错误：每个都对应一个 HTTP 状态码和一个稳定的错误码（SPEC §3.5）
public enum ProtocolError: Error, Sendable, Hashable {
    case unauthorized
    case forbiddenNetwork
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
        case .forbiddenNetwork: "只接受来自 Tailscale 网络的连接"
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
        switch error {
        case let failure as SendFailure:
            describe(failure)
        case let error as ProtocolError:
            error.message
        case let urlError as URLError:
            transport(urlError.errorCode, fallback: urlError.localizedDescription)
        default:
            error.localizedDescription
        }
    }

    public static func describe(_ failure: SendFailure) -> String {
        switch failure {
        case let .rejected(_, code, message):
            switch code {
            case "unauthorized": "配对已失效，请重新配对"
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

    private static func transport(_ code: Int, fallback: String) -> String {
        switch code {
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed, NSURLErrorTimedOut:
            "无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线"
        default:
            fallback
        }
    }
}
