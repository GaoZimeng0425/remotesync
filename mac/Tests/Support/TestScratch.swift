import Foundation
import Synchronization

/// 测试用的临时目录。用例跑完不删它，一个进程留下一两千个、上 GiB，2026-12-10 攒了 35 GiB 把盘占满。
/// 所以名字里记着建它的进程号，每个进程第一次建目录以前先把以前进程留下的清掉：进程已经不在的删，
/// 清理上线以前的老名字不带进程号，放了一个小时也删
public enum TestScratch {
    private static let hasSwept = Mutex(false)
    private static let prefixes = ["RemoteSync", "remotesync-"]
    private static let legacyAge: TimeInterval = 60 * 60

    public static func make(_ name: String) -> URL {
        if !hasSwept.withLock({ swept in
            defer { swept = true }
            return swept
        }) {
            sweep()
        }
        let url = FileManager.default.temporaryDirectory
            .appending(path: "\(name)-pid\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func sweep() {
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory
        let names = (try? manager.contentsOfDirectory(atPath: temporary.path)) ?? []
        for name in names where prefixes.contains(where: { name.hasPrefix($0) }) {
            let url = temporary.appending(path: name)
            var stale = false
            if let owner = owner(of: name) {
                stale = !isRunning(owner)
            } else if let date = try? manager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date {
                stale = Date().timeIntervalSince(date) > legacyAge
            }
            if stale {
                try? manager.removeItem(at: url)
            }
        }
    }

    /// 名字里 pid 后面那一串是建它的进程号，没有就是清理上线以前的老名字
    static func owner(of name: String) -> Int32? {
        for part in name.split(separator: "-") where part.hasPrefix("pid") {
            return Int32(part.dropFirst(3))
        }
        return nil
    }

    /// kill 传 0 只查进程在不在。在但属于别的用户时报 EPERM，也算在
    static func isRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
