import AppKit

// 生成应用图标：圆角底加环形双箭头，底色和图形与 Android 的启动图标是同一份。
//   swift mac/scripts/make-icon.swift mac/Resources/AppIcon.icns
// 用法：第一个参数是输出的 .icns 路径。
let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("用法: swift mac/scripts/make-icon.swift <输出.icns>\n".utf8))
    exit(2)
}
let output = URL(filePath: arguments[1])

// pathData 与 android/app/src/main/res/drawable/ic_launcher_foreground.xml 是同一串，改了一端要改另一端
let syncGlyph = "M12,4V1L8,5l4,4V6c3.31,0 6,2.69 6,6 0,1.01 -0.25,1.97 -0.7,2.8l1.46,1.46C19.54,15.03 20,13.57 20,12c0,-4.42 -3.58,-8 -8,-8zM12,18c-3.31,0 -6,-2.69 -6,-6 0,-1.01 0.25,-1.97 0.7,-2.8L5.24,7.74C4.46,8.97 4,10.43 4,12c0,4.42 3.58,8 8,8v3l4,-4 -4,-4v3z"

// SVG 的路径数据，视口 24×24，y 轴朝下
func glyphPath(_ data: String) -> NSBezierPath {
    let tokens = data.matches(of: #/[A-Za-z]|-?[0-9.]+/#).map(\.output)
    let path = NSBezierPath()
    var command: Character = " "
    var point = CGPoint.zero
    var start = CGPoint.zero
    var index = 0
    func number() -> CGFloat {
        defer { index += 1 }
        return CGFloat(Double(tokens[index])!)
    }
    while index < tokens.count {
        if let letter = tokens[index].first, letter.isLetter { command = letter; index += 1 }
        let origin = command.isLowercase ? point : .zero
        switch command.uppercased() {
        case "M":
            point = CGPoint(x: origin.x + number(), y: origin.y + number())
            start = point
            path.move(to: point)
            command = command == "M" ? "L" : "l"
        case "L":
            point = CGPoint(x: origin.x + number(), y: origin.y + number())
            path.line(to: point)
        case "V":
            point.y = origin.y + number()
            path.line(to: point)
        case "C":
            let control1 = CGPoint(x: origin.x + number(), y: origin.y + number())
            let control2 = CGPoint(x: origin.x + number(), y: origin.y + number())
            point = CGPoint(x: origin.x + number(), y: origin.y + number())
            path.curve(to: point, controlPoint1: control1, controlPoint2: control2)
        case "Z":
            path.close()
            point = start
        default:
            fatalError("不认识的路径命令 \(command)")
        }
    }
    return path
}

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
    NSColor(srgbRed: 31 / 255, green: 78 / 255, blue: 161 / 255, alpha: 1).setFill()
    shape.fill()
    // 图形占画面的比例照抄 Android：24 格的图形在 108 格的前景层里占 62.4 格，启动器露出中间的 72 格
    let scale = rect.width * 62.4 / 72 / 24
    // m22 取负是把 SVG 里朝下的 y 轴翻回来
    let transform = AffineTransform(m11: scale, m12: 0, m21: 0, m22: -scale,
                                    tX: rect.midX - 12 * scale, tY: rect.midY + 12 * scale)
    let glyph = glyphPath(syncGlyph)
    glyph.transform(using: transform)
    NSColor.white.setFill()
    glyph.fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
}

let iconset = FileManager.default.temporaryDirectory.appending(path: "RemoteSync.iconset", directoryHint: .isDirectory)
try? FileManager.default.removeItem(at: iconset)
try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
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
