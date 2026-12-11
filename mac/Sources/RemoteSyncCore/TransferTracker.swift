import Foundation

/// 一次传输里陆续记下的样本，用来算最近几秒的速度
public struct TransferRate: Sendable, Equatable {
    public struct Sample: Sendable, Equatable {
        public let at: TimeInterval
        public let sent: Int64

        public init(at: TimeInterval, sent: Int64) {
            self.at = at
            self.sent = sent
        }
    }

    public let window: TimeInterval
    public private(set) var samples: [Sample]

    /// 开传时记下第一个样本：当时的时刻，0 字节
    public init(startedAt: TimeInterval, window: TimeInterval = 5) {
        self.window = window
        samples = [Sample(at: startedAt, sent: 0)]
    }

    /// 只按最近几秒算速度，窗口外的样本留下会拖低结果
    public mutating func record(sent: Int64, at time: TimeInterval) {
        samples.removeAll { $0.at < time - window }
        samples.append(Sample(at: time, sent: sent))
    }

    /// 每秒字节。开传不满 1 秒，或者窗口里样本的跨度不满 1 秒时是 nil
    public func bytesPerSecond(at time: TimeInterval) -> Double? {
        guard let oldest = samples.first, let newest = samples.last else { return nil }
        guard samples.count >= 2, newest.at - oldest.at >= 1 else { return nil }
        return Double(newest.sent - oldest.sent) / (newest.at - oldest.at)
    }

    /// 还要多少秒；算不出速度时是 nil
    public func remainingSeconds(total: Int64, at time: TimeInterval) -> TimeInterval? {
        guard let speed = bytesPerSecond(at: time) else { return nil }
        let left = total - (samples.last?.sent ?? 0)
        guard left > 0 else { return 0 }
        return Double(left) / speed
    }
}

/// 一次传输的进度：收样本，决定什么时候值得惊动界面
public struct TransferTracker: Sendable, Equatable {
    private var rate: TransferRate
    private var reportedPercent: Int
    private var reportedAt: TimeInterval

    public init(startedAt: TimeInterval) {
        rate = TransferRate(startedAt: startedAt)
        reportedPercent = 0
        reportedAt = startedAt
    }

    /// 每传完一块调一次。返回 nil 表示不值得上报；返回的时候里面是比例、速度和剩余时间
    public mutating func feed(sent: Int64, total: Int64, at time: TimeInterval) -> TransferProgress.Entry? {
        guard total > 0 else { return nil }
        rate.record(sent: sent, at: time)
        // 用整数算整百分比，浮点乘 100 再取整会把 1% 算成 0.9999999
        let percent = Int(sent * 100 / total)
        guard percent > reportedPercent || time - reportedAt >= 1 else { return nil }
        reportedPercent = percent
        reportedAt = time
        return TransferProgress.Entry(
            fraction: Double(sent) / Double(total),
            bytesPerSecond: rate.bytesPerSecond(at: time),
            remainingSeconds: rate.remainingSeconds(total: total, at: time)
        )
    }
}
