import Foundation

public enum Time {
    public static func nowMilliseconds() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}

public extension Date {
    init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }

    var milliseconds: Int64 {
        Int64(timeIntervalSince1970 * 1000)
    }
}

public enum Formatters {
    public static func fileSize(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    public static func fraction(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}

public enum TextPreview {
    /// 一行放不下的地方用的摘要：换行和连续空白折成一个空格，超过 limit 个字符就截短并加省略号
    public static func line(_ text: String, limit: Int = 80) -> String {
        guard limit > 0 else { return "" }
        var result = ""
        var pendingSpace = false
        for character in text {
            if isBlank(character) {
                if !result.isEmpty { pendingSpace = true }
            } else {
                if pendingSpace {
                    result.append(" ")
                    pendingSpace = false
                }
                result.append(character)
                if result.count > limit {
                    let kept = result.prefix(limit)
                    return (kept.last == " " ? kept.dropLast() : kept) + "…"
                }
            }
        }
        return result
    }

    /// 能放几行的地方用的节选：保留换行，超过 limit 个字符就截短并加省略号
    public static func excerpt(_ text: String, limit: Int = 400) -> String {
        guard limit > 0 else { return "" }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit)) + "…" : trimmed
    }

    private static func isBlank(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains)
    }
}
