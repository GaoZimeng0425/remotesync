import Foundation
import Security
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
        return Tokens.constantTimeEquals(Tokens.normalize(candidate), token.withLock { $0 })
    }
}

public enum Tokens {
    private static let byteCount = 32

    /// 32 字节随机数，base64url 无填充，共 43 个字符
    public static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes 失败：\(status)")
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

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

    /// 不因内容不同而提前返回，避免用响应时间反推令牌
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        var difference = left.count ^ right.count
        for index in 0 ..< max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            difference |= Int(a ^ b)
        }
        return difference == 0
    }
}
