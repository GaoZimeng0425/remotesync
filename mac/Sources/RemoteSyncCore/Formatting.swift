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

    /// 速度按 1000 进位到 B、KB、MB、GB 里最合适的一档。系统的字节格式化器在中文环境下
    /// 把 1500 写成「2 KB」、把 0 写成「Zero KB」，和 Android 的写法对不上，所以自己算
    public static func speed(_ bytesPerSecond: Double) -> String {
        var value = bytesPerSecond
        var unit = 0
        while value >= 999.5, unit < 3 {
            value /= 1000
            unit += 1
        }
        let names = ["B", "KB", "MB", "GB"]
        // 一律加 0.5 再向下取整，和 Android 的四舍五入一致
        let tenths = Int((value * 10 + 0.5).rounded(.down))
        if unit > 0, tenths < 100 {
            return "\(tenths / 10).\(tenths % 10) \(names[unit])/s"
        }
        let whole = unit > 0 ? tenths / 10 : Int(value + 0.5)
        return "\(whole) \(names[unit])/s"
    }

    /// 剩余时间先四舍五入到整秒再分档
    public static func remaining(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "还要 1 小时以上" }
        let n = Int(seconds + 0.5)
        if n < 10 { return "还要几秒" }
        if n < 60 { return "还要约 \(n) 秒" }
        if n < 3600 {
            return n % 60 == 0 ? "还要约 \(n / 60) 分" : "还要约 \(n / 60) 分 \(n % 60) 秒"
        }
        return "还要 1 小时以上"
    }

    /// 最近一次在线距今多久，取整到最近的数，免得差几毫秒就少算一天。读不出时刻就不说
    public static func lastSeen(_ date: Date?) -> String {
        guard let date else { return "" }
        let minutes = max(0, Date().timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return "，最近一次在线是刚刚"
        case ..<60: return "，最近一次在线是 \(Int(minutes.rounded())) 分钟前"
        case ..<2_880: return "，最近一次在线是 \(Int((minutes / 60).rounded())) 小时前"
        default: return "，最近一次在线是 \(Int((minutes / 1_440).rounded())) 天前"
        }
    }

    public static func transferLine(fraction: Double, bytesPerSecond: Double?, remainingSeconds: TimeInterval?) -> String {
        var line = Self.fraction(fraction)
        if let bytesPerSecond { line += " · " + speed(bytesPerSecond) }
        if let remainingSeconds { line += " · " + remaining(remainingSeconds) }
        return line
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
