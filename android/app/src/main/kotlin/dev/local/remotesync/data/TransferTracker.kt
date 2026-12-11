package dev.local.remotesync.data

import kotlin.math.floor

/** 一次传输里陆续记下的样本，用来算最近几秒的速度 */
class TransferRate(startedAtMillis: Long) {
    private class Mark(val atMillis: Long, val sent: Long)

    // 开传的样本（起点 0 字节）在这里记下，之后每传完一块再记一个
    private val marks = mutableListOf(Mark(startedAtMillis, 0L))

    fun record(sent: Long, atMillis: Long) {
        marks.removeAll { it.atMillis < atMillis - 5000 }
        marks.add(Mark(atMillis, sent))
    }

    /** 每秒字节。开传不满 1 秒，或者窗口里样本的跨度不满 1 秒时是 null */
    fun bytesPerSecond(atMillis: Long): Double? {
        val oldest = marks.first()
        if (marks.size < 2) return null
        val newest = marks.last()
        val span = newest.atMillis - oldest.atMillis
        if (span < 1000) return null
        return (newest.sent - oldest.sent) / (span / 1000.0)
    }

    /** 还要多少秒；算不出速度时是 null */
    fun remainingSeconds(total: Long, atMillis: Long): Double? {
        val speed = bytesPerSecond(atMillis) ?: return null
        val left = total - marks.last().sent
        if (left <= 0) return 0.0
        return left / speed
    }
}

data class TransferSample(val fraction: Float, val bytesPerSecond: Double?, val remainingSeconds: Double?)

/** 一次传输的进度：收样本，决定什么时候值得惊动界面 */
class TransferTracker(startedAtMillis: Long) {
    private val rate = TransferRate(startedAtMillis)
    private var lastReportAtMillis = startedAtMillis
    private var lastPercent = 0L

    /** 每传完一块调一次。返回 null 表示不值得上报 */
    fun feed(sent: Long, total: Long, atMillis: Long): TransferSample? {
        if (total <= 0) return null
        rate.record(sent, atMillis)
        // 整百分比用整数算，浮点乘 100 会把 1% 算成 0.9999999
        val percent = sent * 100 / total
        if (percent <= lastPercent && atMillis - lastReportAtMillis < 1000) return null
        lastPercent = percent
        lastReportAtMillis = atMillis
        return TransferSample(
            fraction = (sent.toDouble() / total).toFloat().coerceIn(0f, 1f),
            bytesPerSecond = rate.bytesPerSecond(atMillis),
            remainingSeconds = rate.remainingSeconds(total, atMillis),
        )
    }
}

/** 进度那一行的文字，和 Mac 的 Formatters 是同一套规则 */
object TransferText {
    private val units = listOf("B", "KB", "MB", "GB")

    fun speed(bytesPerSecond: Double): String {
        var value = bytesPerSecond
        var unit = 0
        // 满 999.5 四舍五入就是 1000，这时换成大一号的单位
        while (value >= 999.5 && unit < units.lastIndex) {
            value /= 1000.0
            unit++
        }
        return when (unit) {
            0 -> "${floor(value + 0.5).toLong()} B/s"
            else -> {
                val tenth = floor(value * 10 + 0.5).toLong()
                if (tenth < 100) "${tenth / 10}.${tenth % 10} ${units[unit]}/s" else "${tenth / 10} ${units[unit]}/s"
            }
        }
    }

    fun remaining(seconds: Double): String {
        if (seconds.isInfinite()) return "还要 1 小时以上"
        val whole = floor(seconds + 0.5).toLong()
        return when {
            whole < 10 -> "还要几秒"
            whole < 60 -> "还要约 $whole 秒"
            whole < 3600 -> {
                val minutes = whole / 60
                val rest = whole % 60
                if (rest == 0L) "还要约 $minutes 分" else "还要约 $minutes 分 $rest 秒"
            }
            else -> "还要 1 小时以上"
        }
    }

    fun line(fraction: Float, bytesPerSecond: Double?, remainingSeconds: Double?): String {
        var text = "${(fraction.coerceIn(0f, 1f) * 100).toInt()}%"
        if (bytesPerSecond != null) text += " · ${speed(bytesPerSecond)}"
        if (remainingSeconds != null) text += " · ${remaining(remainingSeconds)}"
        return text
    }
}
