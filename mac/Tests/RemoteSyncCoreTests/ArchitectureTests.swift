import Foundation
import Testing

/// 守住连接层的边界（SPEC §4）。连接层只认请求、来源、准入、拒绝和协议自己的词汇，搬进别的项目不用改，
/// 不提到 RemoteSync 的消息、对端和设置。和 Android 的 ArchitectureTest 是同一组规矩 */
@Suite struct ArchitectureTests {
    private static let mac = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// 连接层的文件 */
    private static let transport = ["HTTP", "HTTPServer", "RouteTable", "Endpoint", "Admission", "NetPolicy", "Tokens"]

    /// 连接层唯一许用的外部名字：线上的 JSON 配置、错误信封、错误码，和挑网的登记（它只许在 Admission 里，见下面一条） */
    private static let outsideAllowed = ["Wire", "ErrorResponse", "ProtocolError", "ConnectionMode"]

    /// 一份源码：`RemoteSyncCore/HTTP` 这样的键和全文 */
    private static let sources: [(key: String, text: String)] = ["RemoteSyncCore", "RemoteSync"].flatMap { folder in
        let urls = (try? FileManager.default.contentsOfDirectory(at: mac.appending(path: "Sources/\(folder)"), includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "swift" }.map { url in
            (key: "\(folder)/\(url.deletingPathExtension().lastPathComponent)", text: (try? String(contentsOf: url, encoding: .utf8)) ?? "")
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
