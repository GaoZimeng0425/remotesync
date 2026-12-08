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
    private static let glued: Set<Character> = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/+-")

    public static func find(in text: String) -> [Match] {
        // 多数消息里没有网址，先用便宜的查找筛一遍
        guard text.range(of: "://", options: .caseInsensitive) != nil
            || text.range(of: "www.", options: .caseInsensitive) != nil else { return [] }
        // 开头后面只认网址里放得下的字符：ASCII 是 RFC 3986 的那一份，其余只有文字，所以全角的标点和符号会断开
        let opener = #/(?i)(?:https?://|www\.)[A-Za-z0-9\-._~!$&'()*+,;=:@/?#\[\]%\p{L}\p{M}\p{N}]*/#
        var result: [Match] = []
        var cursor = text.startIndex
        while let found = text[cursor...].firstMatch(of: opener) {
            let start = found.range.lowerBound
            let gluedBefore = start > text.startIndex && glued.contains(text[text.index(before: start)])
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

    /// 去掉贴在主机后面的文字和末尾的标点，补上 www. 的方案。返回留下来的长度（UTF-16 的码元数）和地址，没有主机的返回 nil
    private static func target(of found: Substring) -> (length: Int, url: URL)? {
        // 裁开的末尾断在一个字的中间，这样的位置不能拿来按字取。另起一个字符串，主机那一段按码点走
        let head = String(cuttingFormatCharacters(found))
        // 开头是正则认出来的三种之一，全是 ASCII，前缀里有几个字就有几个码点。
        // 只拿不会带组合符号的字母去比是哪一种：方案后面直接跟着组合符号时，它算在最后一个斜杠身上
        let bare = head.prefix(3).caseInsensitiveCompare("www") == .orderedSame
        let hostOffset = bare ? 4 : head.prefix(5).caseInsensitiveCompare("https") == .orderedSame ? 8 : 7
        let kept = trimmingTail(cuttingGluedText(head, hostOffset: hostOffset))
        let scalars = kept.unicodeScalars
        // 去末尾标点时开头那个点也可能被去掉，前缀都不完整就没有主机
        guard scalars.count > hostOffset else { return nil }
        let host = scalars.index(scalars.startIndex, offsetBy: hostOffset)
        guard !"/?#".unicodeScalars.contains(scalars[host]) else { return nil }
        guard let url = URL(string: bare ? "https://" + kept : kept) else { return nil }
        return (kept.utf16.count, url)
    }

    /// Swift 的 Regex 按字素簇认字符类，零宽的 ZWJ、ZWNJ 会跟着前一个字一起被吞进网址。
    /// Java 的正则按码点认，在它们那里就断了。两端要认得一样，所以也在第一个格式字符前面断开
    private static func cuttingFormatCharacters(_ text: Substring) -> Substring {
        var boundary = text.startIndex
        for scalar in text.unicodeScalars {
            if scalar.properties.generalCategory == .format { return text[..<boundary] }
            boundary = text.unicodeScalars.index(after: boundary)
        }
        return text
    }

    /// 主机以 ASCII 开头时，贴在它后面的非 ASCII 文字不算网址；以非 ASCII 开头的是中文域名，不动。
    /// 按码点判，和 Android 按码元判的结果一样。按字判不行：分解的组合符号会带着前一个字母算成一个非 ASCII 的字
    private static func cuttingGluedText(_ text: String, hostOffset: Int) -> String {
        let scalars = text.unicodeScalars
        let hostStart = scalars.index(scalars.startIndex, offsetBy: hostOffset)
        var hostEnd = hostStart
        while hostEnd < scalars.endIndex, !"/?#".unicodeScalars.contains(scalars[hostEnd]) { hostEnd = scalars.index(after: hostEnd) }
        guard hostStart < hostEnd, scalars[hostStart].isASCII else { return text }
        var end = hostStart
        while end < hostEnd, scalars[end].isASCII { end = scalars.index(after: end) }
        return end == hostEnd ? text : String(text[..<end])
    }

    /// 末尾的 . , ; : ! ? ' 和不成对的右括号不是网址的一部分
    private static func trimmingTail(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let last = text[text.index(before: end)]
            if last == ")" || last == "]" {
                // 成对的括号是网址的一部分，只去多出来的那一个右括号
                let opener: Character = last == ")" ? "(" : "["
                var balance = 0
                for character in text[..<end] {
                    if character == last { balance -= 1 } else if character == opener { balance += 1 }
                }
                if balance >= 0 { break }
            } else if !".,;:!?\'".contains(last) {
                break
            }
            end = text.index(before: end)
        }
        return String(text[..<end])
    }
}
