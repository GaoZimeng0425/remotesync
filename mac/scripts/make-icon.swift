import AppKit

// 生成应用图标：圆角底 + 上下双向箭头。
//   swift mac/scripts/make-icon.swift mac/Resources/AppIcon.icns
// 用法：第一个参数是输出的 .icns 路径。
let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("用法: swift mac/scripts/make-icon.swift <输出.icns>\n".utf8))
    exit(2)
}
let output = URL(filePath: arguments[1])

func render(size: Int) -> Data? {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let side = CGFloat(size)
    let inset = side * 0.09
    let rect = NSRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.245, yRadius: rect.width * 0.245)
    let gradient = NSGradient(colors: [NSColor(calibratedRed: 0.20, green: 0.50, blue: 0.96, alpha: 1),
                                       NSColor(calibratedRed: 0.36, green: 0.30, blue: 0.90, alpha: 1)])!
    gradient.draw(in: shape, angle: -90)
    let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: side * 0.46, weight: .medium)
    guard let symbol = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: nil)?
        .withSymbolConfiguration(symbolConfiguration) else { return nil }
    let tinted = NSImage(size: symbol.size, flipped: false) { rect in
        NSColor.white.set()
        symbol.draw(in: rect)
        NSColor.white.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    let symbolRect = NSRect(x: (side - tinted.size.width) / 2, y: (side - tinted.size.height) / 2,
                            width: tinted.size.width, height: tinted.size.height)
    tinted.draw(in: symbolRect)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
}

let iconset = FileManager.default.temporaryDirectory.appending(path: "RemoteSync.iconset", directoryHint: .isDirectory)
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = base * scale
        guard let png = render(size: pixels) else { print("渲染 \(pixels)px 失败"); exit(1) }
        try png.write(to: iconset.appending(path: "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"))
    }
}
try? FileManager.default.removeItem(at: output)
let process = Process()
process.executableURL = URL(filePath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try process.run()
process.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
guard process.terminationStatus == 0 else { print("iconutil 失败"); exit(1) }
print(output.path)
