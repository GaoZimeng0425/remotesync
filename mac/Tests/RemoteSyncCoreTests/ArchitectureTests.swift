import Foundation
import Testing

/// 守住连接层的边界（SPEC §4）。连接层只认请求、来源、准入、拒绝和协议自己的词汇，搬进别的项目不用改，
/// 不提到 RemoteSync 的消息、对端和设置。和 Android 的 ArchitectureTest 是同一组规矩 */
@Suite struct ArchitectureTests {
    private static let mac = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// 连接层的文件 */
    private static let transport = ["HTTP", "HTTPServer", "HTTPClient", "RouteTable", "Endpoint", "Admission", "NetPolicy", "Tokens"]

    /// 连接层唯一许用的外部名字：线上的 JSON 配置、错误信封、错误码，和挑网的登记（它只许在 Admission 里，见下面一条） */
    private static let outsideAllowed = ["Wire", "ErrorResponse", "ProtocolError", "ConnectionMode"]

    /// 一份源码：`RemoteSyncCore/HTTP` 这样的键和只留代码的全文 */
    private static let sources: [(key: String, text: String)] = ["RemoteSyncCore", "RemoteSync"].flatMap { folder in
        let urls = (try? FileManager.default.contentsOfDirectory(at: mac.appending(path: "Sources/\(folder)"), includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "swift" }.map { url in
            (key: "\(folder)/\(url.deletingPathExtension().lastPathComponent)", text: code((try? String(contentsOf: url, encoding: .utf8)) ?? ""))
        }
    }

    /// 顶层声明的名字和声明它的文件。缩进的不算，嵌套类型跟着外层的名字走 */
    private static let declared: [(name: String, file: String)] = sources.flatMap { source in
        source.text.split(separator: "\n").compactMap { line in
            let name = line.firstMatch(of: /^(?:@[\w.]+(?:[(][^)]*[)])?\s+)*(?:public\s+|package\s+|private\s+|internal\s+|final\s+|indirect\s+)*(?:struct|class|enum|protocol|actor|typealias|func)\s+([A-Za-z_]\w*)/)?.1
            return name.map { (String($0), source.key) }
        }
    }

    private static func mentions(_ text: String, _ name: String) -> Bool {
        text.range(of: "\\b\(name)\\b", options: .regularExpression) != nil
    }

    private enum Frame {
        /// 一层字符串：开头带几个井号，是不是三个引号的多行写法 */
        case string(hashes: Int, multiline: Bool)
        /// 字符串插值里的表达式。括号合上就回到字符串 */
        case interpolation(depth: Int)
    }

    /// 只留代码：注释和字符串的字面部分不算提到，插值里的表达式还算。
    /// 引号怎么配对得从头扫一遍才知道：`"\(Peer.bracketed("x"))"` 里内层那个引号不是字符串的收尾 */
    private static func code(_ text: String) -> String {
        let source = Array(text)
        var out: [Character] = []
        var stack: [Frame] = []
        var blockComments = 0
        var index = 0

        /// [index] 起是不是字符串的开头。是的话给出井号数和写法 */
        func stringStart() -> (hashes: Int, multiline: Bool)? {
            var end = index
            while end < source.count, source[end] == "#" { end += 1 }
            guard end < source.count, source[end] == "\"" else { return nil }
            let multiline = end + 2 < source.count && source[end + 1] == "\"" && source[end + 2] == "\""
            return (end - index, multiline)
        }

        while index < source.count {
            let char = source[index]
            let next = index + 1 < source.count ? source[index + 1] : " "
            if blockComments > 0 {
                if char == "/", next == "*" { blockComments += 1; index += 2 }
                else if char == "*", next == "/" { blockComments -= 1; index += 2 }
                else { index += 1 }
                continue
            }
            if case let .string(hashes, multiline) = stack.last {
                if char == "\\" {
                    var end = index + 1
                    while end < source.count, source[end] == "#" { end += 1 }
                    if end - index - 1 == hashes, end < source.count, source[end] == "(" {
                        stack.append(.interpolation(depth: 1))
                        out.append("(")
                        index = end + 1
                    } else {
                        index += 2 // 转义
                    }
                    continue
                }
                if char == "\"" {
                    let end = index + (multiline ? 3 : 1)
                    let quotesClosed = !multiline || (index + 2 < source.count && source[index + 1] == "\"" && source[index + 2] == "\"")
                    let hashesClosed = (end ..< end + hashes).allSatisfy { $0 < source.count && source[$0] == "#" }
                    if quotesClosed, hashesClosed {
                        stack.removeLast()
                        out.append(" ")
                        index = end + hashes
                    } else {
                        index += 1
                    }
                    continue
                }
                index += 1 // 字面部分丢掉
                continue
            }
            if case let .interpolation(depth) = stack.last {
                if char == ")" {
                    if depth == 1 { stack.removeLast() } else { stack[stack.count - 1] = .interpolation(depth: depth - 1) }
                    out.append(char)
                    index += 1
                    continue
                }
                if char == "(" { stack[stack.count - 1] = .interpolation(depth: depth + 1) }
            }
            // 到这里是顶层代码，或者插值里的表达式
            if let start = stringStart() {
                stack.append(.string(hashes: start.hashes, multiline: start.multiline))
                out.append(" ")
                index += start.hashes + (start.multiline ? 3 : 1)
            } else if char == "/", next == "/" {
                while index < source.count, source[index] != "\n" { index += 1 }
            } else if char == "/", next == "*" {
                blockComments += 1
                index += 2
            } else {
                out.append(char)
                index += 1
            }
        }
        return String(out)
    }

    /// 守卫数的是代码里的提到：字符串和注释里出现的名字不算，字符串插值里的表达式才算。
    /// 起因是 Android 那边的 `Content-Type` 撞上了界面主题里的 `object Type`。和 Android 的 ArchitectureTest 是同一组用例 */
    @Test func itCountsCodeNotStringsOrComments() {
        let notCounted: [(source: String, name: String)] = [
            (##"let header = "Content-Type""##, "Type"),
            ("// 对端 Peer 的令牌", "Peer"),
            ("/* 外层 /* Peer */ 还在注释里 */ let count = 1", "Peer"),
            (##"let text = "\(take("Peer"))""##, "Peer"),
        ]
        for (source, name) in notCounted {
            #expect(!Self.mentions(Self.code(source), name), Comment(rawValue: source))
        }
        // 字符串里的 `//` 不能把同一行后面的代码当注释吞掉；插值里再套字符串、块注释里有奇数个引号，配对也不能错位
        let counted: [(source: String, name: String)] = [
            (##"let address = "http://host/\(path)"; let other = "闲置""##, "other"),
            (#"let peer = Peer(name: "名字", host: "host", port: 1, token: "token")"#, "Peer"),
            (##"let text = "地址是 \(Peer.bracketed(host))""##, "Peer"),
            (##"let text = "地址是 \(Peer.bracketed("host"))""##, "Peer"),
            (##"let text = #"对端 \#(Peer.name)"#"##, "Peer"),
            ("let text = \"\"\"\n对端 \\(Peer.name)\n\"\"\"", "Peer"),
            ("/* 它说 \" */ let peer = Peer(name: \"a\", host: \"b\", port: 1, token: \"c\")", "Peer"),
        ]
        for (source, name) in counted {
            #expect(Self.mentions(Self.code(source), name), Comment(rawValue: source))
        }
    }

    /// 搬得走：连接层的文件提到的东西，要么是连接层自己的，要么是名单上的协议词汇 */
    @Test(arguments: transport)
    func theTransportLayerNamesNothingButItselfAndTheProtocol(file: String) throws {
        let text = try #require(Self.sources.first { $0.key == "RemoteSyncCore/\(file)" }?.text)
        let transportFiles = Set(Self.transport.map { "RemoteSyncCore/\($0)" })
        for declaration in Self.declared where !transportFiles.contains(declaration.file) && !Self.outsideAllowed.contains(declaration.name) {
            #expect(!Self.mentions(text, declaration.name), "\(file).swift 提到了 \(declaration.name)（\(declaration.file).swift）")
        }
    }

    /// 连接方式是设置里的东西：它的定义、挑网的登记、存它的地方和选它的界面，只许在这几处出现。
    /// AppModel 只是把设置转给设置页；渠道和连接方式同有 Tailscale、飞连两个值，所以渠道的枚举和画渠道图标的 Theme 也在里面 */
    private static let modeBelongsIn = [
        "RemoteSyncCore/Admission", "RemoteSyncCore/Models", "RemoteSyncCore/NetworkLink", "RemoteSyncCore/PeerChannel", "RemoteSyncCore/Stores",
        "RemoteSync/AppModel", "RemoteSync/SettingsView", "RemoteSync/Theme",
    ]

    /// 其余还在按连接方式分叉的文件。每清掉一处就从这里删一行，空了就是全部收进了网络的类型 */
    private static let stillBranchingOnMode: [String] = []

    /// 按连接方式分叉的写法：类型名，和两个枚举值（写 `model.connectionMode == .feilian` 时不出现类型名）。
    /// 枚举值前面的点不是成员访问，所以 `model.tailscale` 这种缓存的设备列表不算 */
    private static let modePatterns = ["\\bConnectionMode\\b", "(?<![A-Za-z0-9_])\\.(?:feilian|tailscale)\\b"]

    private static func filesMentioningTheMode() -> [String] {
        sources.filter { text in modePatterns.contains { text.text.range(of: $0, options: .regularExpression) != nil } }.map(\.key)
    }

    /// 加一种网不该去改别的文件：连接方式只许在名单里的文件里出现 */
    @Test func theConnectionModeAppearsOnlyWhereItBelongs() {
        let allowed = Set(Self.modeBelongsIn + Self.stillBranchingOnMode)
        for key in Self.filesMentioningTheMode() {
            #expect(allowed.contains(key), "\(key) 按连接方式分叉，但不在名单里")
        }
    }

    /// 名单里的每一行都得还在分叉，不然这一行是过期的 */
    @Test(arguments: stillBranchingOnMode)
    func everyListedFileStillBranches(file: String) {
        #expect(Self.filesMentioningTheMode().contains(file), "\(file) 已经不按连接方式分叉了，从名单里删掉")
    }
}
