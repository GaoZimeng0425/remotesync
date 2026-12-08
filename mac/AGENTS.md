# AGENTS.md — Mac 端工作规则

先读仓库根目录的 `AGENTS.md`。这里只写 Mac 端特有的内容。

## 结构

```
Package.swift                     SwiftPM，swift-tools-version 6.0，macOS 15+
Sources/RemoteSyncCore/           全部逻辑，与界面无关，可单测
  Models.swift                    Message、Peer、LocalConfig、AddressInput
  WireProtocol.swift              线上 DTO 与 JSON 编解码
  ProtocolError.swift             错误码、发送失败的归因与给用户看的原因
  Router.swift                    端点路由、准入、鉴权
  HTTP.swift                      HTTPRequest、HTTPResponse、Receiving 协议
  HTTPServer.swift                SwiftNIO 接收服务端：请求头阶段做准入与验令牌，请求体流式写临时文件，空闲超时
  PeerClient.swift                URLSession 发送客户端，带上传进度；initiate 发起配对并把对端存下来
  ReceiveService.swift            配对、收文字、收文件的业务逻辑；PairingCoordinator
  Sender.swift                    把文字和文件变成排队中的消息并后台送出，入队返回消息 ID；outcome(of:) 等到送达或失败
  Stores.swift                    AppPaths、ConfigStore、PeerStore、MessageStore、TransferProgress
  Tokens.swift                    令牌生成、校验、BearerToken
  NetPolicy.swift                 Tailscale 网段准入与地址规范化
  TailscaleStatus.swift           读 `tailscale status --json`
  PairCode.swift                 配对二维码的内容与 JSON 拼装（SPEC §3.6）
  QrCode.swift                   CoreImage 出二维码
  Formatting.swift                时间与文件大小的格式化；TextPreview 给列表与提示条用的文字摘要与节选
  Links.swift                     文字里的网址：认出的范围和点了打开的地址（SPEC §5.5），与 Android 的 `data/Links.kt` 是同一套规则
  NameLookup.swift                域名换地址，发起配对时把对方的 IP 一起记进对端
  PeerRemoval.swift               移除一台设备：先删收到的文件，再删会话，最后删对端
  AgentServer.swift               给 AI 用的 MCP 入口（SPEC §4.4）：JSON-RPC 的编解码与分发，应用进程和转发进程共用
  AgentTools.swift                三个工具的清单、参数解析、按名字挑设备（DevicePicker）、AgentBackend 协议
  AgentRunner.swift               应用进程里的执行者：挑设备、入队、等结果，把结果写成给 AI 看的一句话
  ControlServer.swift             应用进程里的回环端点，只绑 127.0.0.1，验 X-RemoteSync-Token
  ControlEndpoint.swift           control.json 的读写（端口、令牌、进程号）
  AgentForwarder.swift            `RemoteSync --mcp` 转发进程：stdin 每行一条 JSON-RPC，POST 给应用
Sources/RemoteSync/               SwiftUI 界面，保持薄
  ArrivalNotice.swift             收到消息时弹在右上角的提示条，不抢焦点的 NSPanel
Tests/RemoteSyncCoreTests/        147 个单测，含真实 NIO 服务端加 URLSession 的回环全链路
Tests/RenderProbe/               界面离屏渲染探针，设了 REMOTESYNC_RENDER_DIR 才渲染、要经过 AppModel 的移除设备测试
Resources/Info.plist、AppIcon.icns
build.sh                          构建并组包
scripts/assemble-app.sh           把 SwiftPM 产物组进 .app
scripts/verify-app.sh             对真实应用做回归：接收端、到达提示条、给 AI 用的 MCP 入口
scripts/mock-peer.py              假对端，记录收到的请求，用来验证发送与重试
scripts/window-id.swift          列出某个应用的窗口编号，供截图用
scripts/notice-state.swift        判断到达提示条此刻在不在屏上，屏幕锁着时输出 locked
scripts/make-icon.swift           生成图标，底色和图形与 Android 的启动图标是同一份
```

## 命令

```sh
cd mac && swift build --product RemoteSync     # 编译
cd mac && swift test                           # 单测，当前 153 个（Core 的 147 个加 RenderProbe 的 6 个，汇总分两行打印）
cd mac && REMOTESYNC_RENDER_DIR=/tmp/remotesync-render swift test --filter RenderProbe   # 界面离屏渲成 PNG，浅色深色各一张
zsh mac/build.sh                               # Debug 组包，产物 mac/build/RemoteSync.app
zsh mac/build.sh --release                     # Release 组包
zsh mac/build.sh --release --install           # Release 构建并装进 /Applications，然后拉起
zsh mac/scripts/verify-app.sh                  # 真实应用回归，38 项；屏幕锁着时跳过其中 3 项
```

改完任何 `RemoteSyncCore` 或界面代码，按顺序跑 `swift test`、`zsh mac/build.sh`、`zsh mac/scripts/verify-app.sh`，三个都绿才算完。

`verify-app.sh` 固定用 57290 端口，真实的应用开着时会直接报「监听的不是刚启动的应用」。先退出它，跑完再拉起。`--install` 最后一步是不带 `-g` 的 `open`，会把应用带到前台；用户在用别的应用时改成自己装，再 `open -g -a RemoteSync`。

每整跑一次都要退出用户正在用的应用，所以改了这个脚本之后别拿整跑当调试手段。先 `zsh -n` 查语法，再用一次失败运行留下的数据目录（脚本失败时会把目录留在 `/tmp/remotesync-verify.*`）对着里面的输出文件离线演练新加的检查，全对了再整跑。

## 设计约束

- 逻辑只能进 `RemoteSyncCore` 并带单测。`Sources/RemoteSync/` 里只放视图和 `AppModel` 的界面胶水。
- `RemoteSyncCore` 用 Swift 6 严格并发。存储是 `@MainActor` 的 `@Observable` 类，界面直接观察它们。NIO 的连接处理器不是主线程的，收尾时跳进 `Task` 调 `Router.handle`，主线程只做落库。
- 传输进度放在 `TransferProgress` 的内存字典里，不进 `Message.state`。否则每来一个字节都要重写整个 `messages.json`。
- 消息和令牌的落盘文件在 `~/Library/Application Support/RemoteSync/`。文件内容损坏时另存成 `.corrupt-<时间戳>` 再从空开始，不崩溃也不覆盖。
- 设置 `REMOTESYNC_DATA_DIR` 可以换数据目录，自动化验证必须用它，不要碰真实数据。
- 端口改动后调用 `AppModel.restartServer()`。服务端先试监听 `"::"` 双栈，失败再退回 `"0.0.0.0"`。
- 准入和文件上传的令牌校验必须在请求头阶段做完（`ConnectionHandler.begin`），不能等请求体收完。没过的请求一个字节都不能落盘，`HardeningTests.swift` 守着这条。
- 手填的对方地址先过 `AddressInput.problem`，再建 `Peer`。`Peer.baseURL` 是可选值，不许强解包。
- 主窗口的 `NSWindow` 由 `ContentView` 背后的 `MainWindowAnchor` 报给 `AppModel`。收到消息时问它 `isMiniaturized`：最小化的窗口看不见，要照常弹提示条。
- `ConnectionHandler` 一个连接只有一个实例，逐请求的状态必须在每个请求头到来时清掉（`begin`）。Android 的 HTTP 客户端会复用连接，传完文件后下一个带请求体的请求还走这条连接。`HardeningTests.connectionStaysUsableAfterAnUpload` 守着这条。
- `PairCode.json` 是手工拼的。系统的 `JSONEncoder` 在这台机器上不保证键的输出顺序，而扫描方按固定字面量做 golden 测试。
- 文字里的网址两端用同一套认法（SPEC §5.5）。逻辑在 `RemoteSyncCore` 的 `Links.swift`，气泡在 `ChatView.swift` 的 `messageText` 里拼 `AttributedString`。改规则要连 Android 的 `data/Links.kt` 和两端的 `LinksTests`、`LinksTest` 一起改。Swift 的 `Regex` 不支持向后断言，也不是 `Sendable`，所以开头前面是不是紧挨着字母、数字或 `. / - _ +` 在代码里判，正则写在 `find(in:)` 里面现建。正则一律按码点认（`matchingSemantics(.unicodeScalar)`），预筛也按码点扫，和 Java 的一样：默认按字素簇认，零宽的 ZWJ、ZWNJ 会跟着前一个字一起被吞进网址，`://` 后面跟着组合符号时 `://` 本身都找不到。不区分大小写的开关不能用，它开到字符类上，`@` 会连反引号一起认进去，所以开头的字母把大小写一个个写出来。`hasPrefix` 一类按字比的也靠不住，前缀一律按码点比。正则是一口贪心咬到底的，裁掉不属于网址的部分以后要从留下的末尾接着找，否则 `https://a.com和https://b.com` 只认出前一个。裁开的末尾会断在一个字的中间，原字符串上这种位置的下标只能拿来切片，不能拿去按字取，所以后半段另起一个字符串做，长度按 UTF-16 的码元数折回去。主机那一段按码点判，不按字：分解的组合符号会带着前一个字母算成一个非 ASCII 的字，和 Android 按码元判的结果就不一样了。改了它就拿一批输入和 Android 对照一遍，2026-12-08 用 4054 条对照过：全部 ASCII 字符挨个放在网址的前后、组合符号、零宽字符、随机串都要有，剩下的差别只该是 Mac 上系统解析不了的地址。
- 发起配对走 `PeerClient.initiate`，不要调了 `PeerClient.pair` 再自己存。对方发来的消息按来源地址认对端，手填的是域名、或者列表里选的设备没带地址时，要把它的 IP 一起记进 `Peer.addresses`，否则一律 401。地址由 `NameLookup` 用 `getaddrinfo` 解析，它阻塞到有结果，所以放在 GCD 的队列上，不占 Swift 并发的协作线程；IP 字面量不查 DNS。解析不了就照旧只存域名，对方已经存下了这边，不能因为查不到地址就不存。这台 Mac 上 Tailscale 的 MagicDNS 名只解析出 IPv4（2026-12-08 实测，在线的设备也是），所以 `addresses` 里通常只有一条。`EndToEndTests.pairingByHostnameStillRecognizesThePeerLater` 和 `pairingResolvesTheNameWhenTheListHasNoAddress` 守着这条。
- 移除设备走 `PeerRemoval.remove`，顺序是文件、会话、对端。文件删不掉不挡住移除，返回没删掉的目录。`PeerStore.remove(id:)` 和 `MessageStore.removeAll(peerID:)` 先写盘再改内存，存不下来时抛错，对端还留在列表里，再移一次能接着做完；其余写盘的方法还是先改内存再落盘，没有动。结果由 `AppModel.removePeer` 翻成一句话存进 `removalNotice`，`ContentView` 用系统的提示框弹出来，排在确认框后面。`PeerRemovalTests` 守的是 `AppModel.removePeer` 到落盘这一段，它放在 `RenderProbe` 目标里，因为要经过 `AppModel`；提示框能不能在确认框后面弹出来它管不到，只能上真机看。Mac 的移除在主线程做，和其余落盘一样，只删文件、写两个 JSON。
- 弹窗的内容高度控制在 450 上下。窗口最小只有 460 高、默认 600，更高的弹窗会伸到窗口外面。
- `RemoteSync --mcp` 是 MCP 客户端经 stdio 拉起的转发进程，分流写在 `RemoteSyncApp.init()`。分流之前不许碰 `AppModel.shared`，那个实例会加载整个数据目录。转发进程只读 `control.json`，stdout 只许出协议行，日志一律不打。
- 给 AI 用的工具逻辑都进 `RemoteSyncCore`。加一个工具只改 `AgentTool`，清单和参数解析在一处；执行写在 `AgentRunner`，界面层只负责起 `ControlServer`。加完同步 `AgentServerTests` 里的 `tools/list` 字面值和 `verify-app.sh`。
- `ControlServer` 和接收服务端一样，靠 `configureHTTPServerPipeline(withPipeliningAssistance: true)` 保证一条连接一次只放行一个请求：响应写完之前 NIO 不让这条连接读下一个。所以慢请求跳进 `Task` 等待期间，处理器里逐请求的状态不会被踩。去掉这个选项或换 HTTP 引擎时要重新想清楚。
- 回环端点的令牌也在请求头阶段判：`ControlHandler` 收到请求头时就定下这个请求的结局。没过令牌的请求，请求体只计数不进内存，回 `401`。`ControlServerTests.unauthorizedOversizedBodyIs401Not413` 守着这条。
- `control.json` 里是本机通道的令牌，每次启动重新生成，与对端令牌无关，权限必须是 0600。应用被直接杀掉时它会留下，转发进程按进程号判存活。

## 这台机器上的 SwiftNIO 与 SDK 的坑

本机解析到的 swift-nio 是 2.105.x，它的 API 和网上多数示例不一样。照下面写，不要凭记忆改：

- 请求与响应的分片是 `HTTPPart<Head, Body>`。`HTTPServerRequestPart`、`HTTPServerResponsePart` 都是它的别名。`.end` 带一个尾随头参数，写 `.end(nil)`。
- 响应头要 `HTTPResponseStatus(statusCode:)`，不能直接传 `Int`。
- 从非事件循环线程写响应用 `channel.write(part, promise: nil)` 与 `channel.writeAndFlush(part, promise: nil)`。不带 `promise` 的版本是 `async throws`。`NIOAny` 的写法已弃用。
- 监听失败抛 `IOError`，错误码在 `errnoCode`，不是 `errno`。
- 套接字选项写 `ChannelOptions.socketOption(.so_reuseaddr)`。TCP_NODELAY 由 Bootstrap 默认打开。
- `ChannelHandlerContext` 不是 `Sendable`，跨线程只能带 `channel`。
- `SocketAddress.IPv4Address` 与 `IPv6Address` 的地址字符串在 `host`，`address` 字段是 libc 结构体。
- HTTP 版本写 `HTTPVersion.http1_1`，不是 `http11`。定时任务是 `eventLoop.scheduleTask(in: TimeAmount)`，一次性的，要周期检查就在回调里重排。
- `Synchronization.Mutex` 是 `~Copyable`。不能把它拷进局部变量，也不能夹在元组里传。跨线程要带的计数状态放进一个 `Sendable` 的小类，见 `BearerToken` 与 `HTTPServer.swift` 里的 `IdleWatchdog`。
- `@Sendable` 闭包里弱捕获非 `Sendable` 的 `self` 会有警告。闭包只捕 `Sendable` 的对象与 `channel`。
- `sort`、`sorted` 要写成 `sort(by:)` 带标签的形式。
- 编译失败的输出里有一整行 `swift-frontend -frontend -c …`，几万个字符。看输出时用 `grep -v 'swift-frontend -frontend'` 滤掉，否则一轮就把上下文占满。
- AppKit 的一些写法也和旧资料不同。`NSSound(named: "Pop")` 是初始化方法。`Host.current().localizedName` 带 `ized`。`UnevenRoundedRectangle` 的参数标签带 `Radius` 后缀。
- `NSBezierPath` 关闭子路径是 `close()`。`transform(using:)` 收的是 Foundation 的 `AffineTransform(m11:m12:m21:m22:tX:tY:)`，不是 `NSAffineTransform`。Swift 的正则字面量跟在参数标签后面会被当成除号，写成 `#/…/#`。
- 图标脚本跑成功不代表画对了，图要打开看。2026-12-07 纵向平移量的符号写反，图形画到了右下角，脚本照常退出。要一份独立渲染的结果做比对，用 `qlmanage -t -s 1024 -o <目录> <svg>`；`magick x.svg x.png` 会把弧线画成折线，不能当基准。
- `NSHostingView` 换了 `rootView` 之后马上读 `fittingSize`，拿到的是上一份内容的尺寸。内容每次都变的面板，每次新建一个承载视图。`fittingSize` 是 `NSHostingView` 上的，`sizeThatFits(in:)` 只有 `NSHostingController` 才有。
- 锁屏时窗口服务器不反映窗口的变化。新窗口的放大动画停在第一帧，`orderOut` 要等这个进程下一次窗口操作才生效。`CGSessionCopyCurrentDictionary()` 里 `CGSSessionScreenIsLocked` 为真时，界面只能验证到应用内的状态（`window.isVisible`），`System Events` 这时也列不出任何应用的窗口，`screencapture` 同样失败。解锁后再做界面验证。

## 真机验证

`scripts/verify-app.sh` 会用临时数据目录起真实的 `.app`，预置一条已配对的对端，然后用 curl 打一遍接收端点。它覆盖不了配对，因为配对要人在窗口上点「同意」。验证配对时手动做：

```sh
curl -X POST -H 'Content-Type: application/json' \
  -d '{"deviceName":"测试","port":57290,"token":"<43 个 base64url 字符>"}' \
  http://127.0.0.1:57290/v1/pair
```

窗口会弹出确认框并跳到前台，点「同意」后 curl 收到本机的名称、端口、令牌。

到达提示条不用手点。像 `verify-app.sh` 那样预置一条回环对端，往 `/v1/messages` 发一条，右上角就弹出提示条。`PID=<应用进程号> swift mac/scripts/notice-state.swift` 输出它此刻是 `shown` 还是 `hidden`。

界面效果用 `screencapture -x -o -l <窗口编号>` 截图检查，被别的窗口挡住时也能截。窗口编号用 `OWNER=RemoteSync swift mac/scripts/window-id.swift` 查，弹窗在列表里是单独的一行。

驱动界面用 System Events，下面几条是 2026-12-04 实测的：

- 按按钮用 `perform action "AXPress" of <元素>`。实测它在应用处于后台时也生效，不会把应用带到前台。
- SwiftUI 的按钮在辅助功能里没有名字，按位置找：「添加设备」是工具栏的第二个按钮；配对确认框是 `sheet 1 of window 1`，右边的按钮是「同意」。
- 弹窗开着时 `tell application … to quit` 不生效。先按弹窗里的「取消」再退出。
- 给 SwiftUI 的输入框 `set value` 是假值，要用 `set focused of text field … to true`，核对 `AXFocusedUIElement` 之后再 `keystroke`。
- 用户在用别的应用时不要抢焦点。发键盘事件前核对前台应用和焦点，做完把焦点还回去。

发送方向用 `python3 mac/scripts/mock-peer.py <端口> <记录文件> [--fail]` 起一个假对端，它把收到的每个请求记进文件并回执；加 `--fail` 一律回 500，用来验证失败态与「重试」。

给 AI 用的 MCP 入口由 `verify-app.sh` 覆盖。要手动看转发进程的应答，直接给它喂 JSON-RPC，每行一条：

```sh
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_devices"}}' \
  | /Applications/RemoteSync.app/Contents/MacOS/RemoteSync --mcp
```

应用没运行时第二条回「RemoteSync 没有运行」，`isError` 为 `true`。

## 界面离屏渲染

改了界面想先看版式，用 `Tests/RenderProbe`。它用临时数据目录造一个带各种消息状态的会话，把视图渲成 PNG，不开窗口、不截屏，锁屏时也能用。图在 `REMOTESYNC_RENDER_DIR` 指的目录里。

- 渲得出来的：会话页、输入区、空会话、无设备页、添加设备弹窗、设置页，浅色深色各一张。
- 渲不出来的：侧栏的系统列表、窗口工具栏、菜单栏菜单、提示条面板。这几处只能截图或上真机。
- 弹窗和设置页渲的时候会跑一次 `tailscale status`。
- 测试通过只说明没抛错，图要打开看。2026-12-05 把画和取位图的顺序写反过，图全黑而测试是绿的。
- `ScrollView` 离屏时滚不到底，要看全部消息用 `chat-full` 那张。

## 写测试时的坑

- 手写 HTTP 请求用 `joined(separator: "\r\n")` 拼。多行字符串字面量的行尾只有 `\n`，NIO 直接回 400。
- `NWConnection.receive` 不响应任务取消。读不到数据时要 `connection.cancel()`，否则任务组等子任务等到永远，测试进程挂死。
- 时序相关的测试用 `waitUntil` 轮询条件，不要用固定 `sleep`。请求体只发一半的用例在 `HardeningTests.swift`。
- 时序用例写完后做一次变异验证：把被测的修复临时改坏，确认用例会红，再改回来。
- `Group` 里两个条件都不成立时它里面没有视图，挂在它后面的 `frame` 和 `task` 都不生效。需要固定尺寸或者要在出现时干活，用 `ZStack` 这类真正的容器。
- 测试目标可以依赖可执行目标 `RemoteSync` 并 `@testable import`，界面里 internal 的类型访问得到，`private` 的不行。
- 单测里要一台「没人听」的对端时端口写 1。不要写 57290，那上面可能正跑着用户真实的应用，测试会真的打过去。
- `NSHostingView` 离屏渲染：`bitmapImageRepForCachingDisplay(in:)`，先 `cacheDisplay(in:to:)`，再 `representation(using: .png, properties: [:])`。外观设 `hosting.appearance`，深色用 `.darkAqua`。布局要转一小会儿 `RunLoop` 才落得下来。
