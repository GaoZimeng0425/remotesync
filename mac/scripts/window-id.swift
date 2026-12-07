// 列出某个应用的窗口编号与位置，供 screencapture -l 使用。用法：OWNER=RemoteSync swift mac/scripts/window-id.swift
import CoreGraphics
import Foundation

let owner = ProcessInfo.processInfo.environment["OWNER"] ?? "RemoteSync"
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
// 弹窗在列表里是单独的一行，和主窗口并列
for window in list where (window[kCGWindowOwnerName as String] as? String) == owner {
    let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let number = window[kCGWindowNumber as String] as? Int ?? 0
    let layer = window[kCGWindowLayer as String] as? Int ?? 0
    let onscreen = window[kCGWindowIsOnscreen as String] as? Bool ?? false
    print("\(number) \(layer) \(onscreen) \(bounds["X"] ?? 0) \(bounds["Y"] ?? 0) \(bounds["Width"] ?? 0) \(bounds["Height"] ?? 0)")
}
