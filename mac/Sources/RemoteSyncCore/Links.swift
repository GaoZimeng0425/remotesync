import Foundation

/// 文字里的网址（SPEC §5.5）。和 Android 的 `data/Links.kt` 是同一套规则，单测也是同一组用例，改动要两边一起
public enum Links {
    public struct Match: Equatable, Sendable {
        /// 在原文字里的位置，气泡里画出来的还是原文的这一段
        public let range: Range<String.Index>
        /// 点了打开的地址
        public let url: URL
    }

    /// 紧挨在开头前面的这些字符说明它是别的名字里的一段，例如 somewww.png
    private static let glued: Set<Unicode.Scalar> = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/+-".unicodeScalars)
    private static let afterHost: Set<Unicode.Scalar> = Set("/?#".unicodeScalars)
    private static let tailPunctuation: Set<Unicode.Scalar> = Set(".,;:!?'".unicodeScalars)

    public static func find(in text: String) -> [Match] {
        guard mayHoldAddress(text) else { return [] }
        // 开头后面只认网址里放得下的字符：ASCII 是 RFC 3986 的那一份，其余只有文字，所以全角的标点和符号会断开。
        // 开头的字母把大小写一个个写出来，不用不区分大小写的开关：它开到字符类上，反引号会跟着 @ 一起被认进去
        // 按码点认，和 Android 的 Java 正则一样。按字素簇认，零宽的连接符会跟着前一个字一起被吞进网址
        let opener = #/(?:[hH][tT][tT][pP][sS]?://|[wW][wW][wW]\.)[A-Za-z0-9\-._~!$&'()*+,;=:@/?#\[\]%\p{L}\p{M}\p{N}]*/#.matchingSemantics(.unicodeScalar)
        var result: [Match] = []
        var cursor = text.startIndex
        while let found = text[cursor...].firstMatch(of: opener) {
            let start = found.range.lowerBound
            let scalars = text.unicodeScalars
            let gluedBefore = start > text.startIndex && glued.contains(scalars[scalars.index(before: start)])
            guard !gluedBefore, let (length, url) = target(of: text[found.range]) else {
                cursor = text.index(after: start)
                continue
            }
            // 留下来的末尾会断在一个字的中间，按 UTF-16 的码元数挪才落得准
            let end = text.utf16.index(start, offsetBy: length)
            result.append(Match(range: start ..< end, url: url))
            // 正则贪心的一口会把贴在后面、不属于网址的部分一起咬住，里面可能还有下一个网址。从留下的末尾接着找
            cursor = end
        }
        return result
    }

    /// 多数消息里没有网址，先用便宜的查找筛一遍，省得每条都建正则。按码点找：按字找的话，斜杠后面跟着组合符号，:// 就找不到
    private static func mayHoldAddress(_ text: String) -> Bool {
        func lower(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
            ("A"..."Z").contains(scalar) ? Unicode.Scalar(scalar.value + 32)! : scalar
        }
        var older: Unicode.Scalar = " ", old: Unicode.Scalar = " ", last: Unicode.Scalar = " "
        for scalar in text.unicodeScalars {
            if old == ":" && last == "/" && scalar == "/" { return true }
            if lower(older) == "w" && lower(old) == "w" && lower(last) == "w" && scalar == "." { return true }
            older = old
            old = last
            last = scalar
        }
        return false
    }

    /// 去掉贴在主机后面的文字和末尾的标点，补上 www. 的方案。返回留下来的长度（UTF-16 的码元数）和地址，没有主机的返回 nil
    private static func target(of found: Substring) -> (length: Int, url: URL)? {
        // 认出来的那一段全是码点级别的判断，和 Android 按码元判的结果一样
        let scalars = Array(found.unicodeScalars)
        // 开头是 www. 时主机在它之后，否则在方案后面的 // 之后
        let bare = scalars[0] == "w" || scalars[0] == "W"
        let hostOffset = bare ? 4 : scalars[4] == "s" || scalars[4] == "S" ? 8 : 7
        let kept = trimmingTail(cuttingGluedText(scalars, hostOffset: hostOffset))
        // 去末尾标点时开头那个点也可能被去掉，前缀都不完整就没有主机
        guard kept.count > hostOffset, !afterHost.contains(kept[kept.startIndex + hostOffset]) else { return nil }
        let body = String(String.UnicodeScalarView(kept[(kept.startIndex + (bare ? 0 : hostOffset - 3))...]))
        // 方案不分大小写，规范写法是小写。Android 的系统按小写的找应用，Mac 上系统也不会替它改，所以认出来就改成小写
        let address = bare ? "https://" + body : String(String.UnicodeScalarView(kept[..<(kept.startIndex + hostOffset - 3)])).lowercased() + body
        guard let url = URL(string: address) else { return nil }
        return (bare ? body.utf16.count : address.utf16.count, url)
    }

    /// 主机以 ASCII 开头时，贴在它后面的非 ASCII 文字不算网址；以非 ASCII 开头的是中文域名，不动
    private static func cuttingGluedText(_ scalars: [Unicode.Scalar], hostOffset: Int) -> ArraySlice<Unicode.Scalar> {
        let hostStart = scalars.startIndex + hostOffset
        var hostEnd = hostStart
        while hostEnd < scalars.endIndex, !afterHost.contains(scalars[hostEnd]) { hostEnd += 1 }
        guard hostStart < hostEnd, scalars[hostStart].isASCII else { return scalars[...] }
        var end = hostStart
        while end < hostEnd, scalars[end].isASCII { end += 1 }
        return end == hostEnd ? scalars[...] : scalars[..<end]
    }

    /// 末尾的 . , ; : ! ? ' 和不成对的右括号不是网址的一部分
    private static func trimmingTail(_ scalars: ArraySlice<Unicode.Scalar>) -> ArraySlice<Unicode.Scalar> {
        var end = scalars.endIndex
        while end > scalars.startIndex {
            let last = scalars[end - 1]
            if last == ")" || last == "]" {
                // 成对的括号是网址的一部分，只去多出来的那一个右括号
                let opener: Unicode.Scalar = last == ")" ? "(" : "["
                var balance = 0
                for scalar in scalars[..<end] {
                    if scalar == last { balance -= 1 } else if scalar == opener { balance += 1 }
                }
                if balance >= 0 { break }
            } else if !tailPunctuation.contains(last) {
                break
            }
            end -= 1
        }
        return scalars[..<end]
    }
}
