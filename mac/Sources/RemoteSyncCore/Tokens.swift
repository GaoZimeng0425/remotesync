import Foundation
import RemoteLinkCore
import Synchronization

/// 事件循环线程上同步可读的令牌快照。文件上传在请求头阶段就要验令牌，验不过的不落盘。
public final class BearerToken: Sendable {
    private let token: Mutex<String>

    public init(_ token: String) {
        self.token = Mutex(token)
    }

    public func update(_ newToken: String) {
        token.withLock { $0 = newToken }
    }

    /// 此刻的令牌。随 config 一起更新，读它不用碰主线程
    public var value: String {
        token.withLock { $0 }
    }

    public func accepts(_ candidate: String?) -> Bool {
        guard let candidate else { return false }
        return AccessToken.matches(Tokens.normalize(candidate), token.withLock { $0 })
    }
}

/// 线上令牌的格式。生成和比较在 remote-link 的 AccessToken 里
public enum Tokens {
    /// 粘贴来的令牌常带首尾空白或换行
    public static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 长度与字符集都对得上才算合法，用来在配对时挡掉明显损坏的令牌
    public static func looksValid(_ token: String) -> Bool {
        (20 ... 200).contains(token.count)
            && token.unicodeScalars.allSatisfy { scalar in
                scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_")
            }
    }
}
