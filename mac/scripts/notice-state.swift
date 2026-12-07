// 判断某个 RemoteSync 进程的到达提示条此刻在不在屏上。用法：PID=123 swift mac/scripts/notice-state.swift
// 输出三选一：locked（屏幕锁着，窗口服务器不反映提示条的变化，调用方要跳过）、shown、hidden。
import CoreGraphics
import Foundation

if let session = CGSessionCopyCurrentDictionary() as? [String: Any], session["CGSSessionScreenIsLocked"] as? Bool == true {
    print("locked")
    exit(0)
}
let pid = Int(ProcessInfo.processInfo.environment["PID"] ?? "") ?? 0
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
// 提示条在浮动层上、宽 320；菜单栏图标那一层很窄，不会撞上
let shown = list.contains { window in
    let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
    return (window[kCGWindowOwnerPID as String] as? Int) == pid
        && (window[kCGWindowLayer as String] as? Int ?? 0) != 0
        && (bounds["Width"] as? Double) == 320
        && (window[kCGWindowIsOnscreen as String] as? Bool ?? false)
}
print(shown ? "shown" : "hidden")
