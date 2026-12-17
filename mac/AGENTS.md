# AGENTS.md — Mac 端工作规则

先读仓库根目录的 `AGENTS.md`。这里只写 Mac 端特有的内容。

## 结构

```
Package.swift                     SwiftPM，swift-tools-version 6.0，macOS 15+
Sources/RemoteSyncCore/           全部逻辑，与界面无关，可单测
  Models.swift                    Message、Peer、LocalConfig、AddressInput
  WireProtocol.swift              线上 DTO；Wire 只是业务这边对连接层 JSON 编解码的叫法
  ProtocolError.swift             错误码、发送失败的归因与给用户看的原因；ProtocolError.rejections 是交给连接层的五种内置拒绝
  NetworkLink.swift               链路接口 NetworkLink（这台设备在当前这种网上的情况：叫法、连没连上、自己的地址、对端的在线状态、打招呼的节奏、设备发现、几句界面文案）和两种网 TailscaleLink、FeilianLink；ConnectionMode.link 按连接方式挑一种，ConnectionMode.network 按连接方式挑一种准入的网（不放行时回的那句话也在这里给），和 Android 的 data/NetworkLink.kt 同名同义
  RouteTable.swift                连接层的路由表：业务登记端点，准入、令牌、分派、把拒绝翻成响应都做一次；`match` 告诉服务器请求体怎么收；收着业务给的 HTTPRejections，自己回的 404、401、413、400、500 从那里取
  Endpoint.swift                  RemoteSync 的端点：方法、路径、要不要令牌、请求体形状，每个端点只写一次，接收端拿它登记、发送端拿它拼路径；协议的默认端口 `defaultPort`；`RouteTable` 按端点登记的 `route(_:handler:)` 也写在这里
  HTTP.swift                      JSON 编解码、错误信封 ErrorResponse、HTTPRequest、HTTPResponse、RemoteHost、HTTPRejection 协议（连接层只认这一个错误接口）、HTTPRejections（连接层自己会回的五种拒绝，由业务给）
  HTTPServer.swift                SwiftNIO 接收服务端：请求头阶段做准入与验令牌（准入问注入的 Admission 闭包），请求体流式写临时文件，空闲超时
  HTTPClient.swift                通用的 HTTP 客户端（URLSession），连接层，搬得走：对方的地址和每个请求都要带的头从构造参数进来，发 JSON、读原始字节、带进度和取消的上传；只认错误信封，2xx 以外抛 HTTPClient.Rejected，地址拼不出来抛 Failure.badAddress；UploadHandle 是上传的把手，取消发送靠它停掉底层任务
  PeerClient.swift                对端 RemoteSync 的端点（SPEC §3.2）：每个端点的消息，和把连接层的拒绝翻成 SendFailure；带 `X-RemoteSync-From`（自己的令牌，闭包每次现读）让对方认出自己；initiate 发起配对并把对端存下来；PeerClientCache 按对端缓存客户端，发消息、取截图、打招呼共用一份
  ReceiveService.swift            配对（把请求令牌对上的已有记录一并交给确认框，SPEC §3.4）、收文字、收文件的业务逻辑；`routes` 把四个端点登记进路由表，解码也在这里；PairingCoordinator
  Sender.swift                    把文字和文件变成排队中的消息并后台送出，入队返回消息 ID；outcome(of:) 等到送达或失败；连不上对方时问链路（NetworkLink）再说原因；cancelSend 取消还在路上的文件（SPEC §4.3）；onSettled 在一条消息有了结果时叫一次，记录已经不在的不算
  Stores.swift                    AppPaths、ConfigStore、PeerStore、MessageStore、TransferProgress
  Tokens.swift                    令牌生成、校验、BearerToken
  Admission.swift                 准入接口 Admission（谁能连进来；不放行时回的拒绝由实现它的网带着，类型是 HTTPRejection）和两种网络 TailscaleNetwork、FeilianNetwork，只管各自的网段，回什么从构造参数传进来；加一种网只加一个类型，再在 NetworkLink 的 ConnectionMode.network 里登记，和 Android 的 data/Admission.kt 同名同义
  NetPolicy.swift                 地址解析与规范化、私网 IPv4 和 Tailscale 网段的判断（isTailscale、isPrivate，准入只是把它们套上回环）
  LocalAddresses.swift            本机网卡上的 IPv4：隧道私网、局域网私网（先默认网卡，读不到再按顺序）、对外报的地址；读系统用 getifaddrs 加 SCDynamicStore，纯函数收列表，测试里注入
  TailscaleStatus.swift           读 `tailscale status --json`，按对端记的地址找到那台设备；带着每台设备此刻的直连地址（`CurAddr`）
  PairCode.swift                 配对二维码的内容与 JSON 拼装（SPEC §3.6）
  QrCode.swift                   CoreImage 出二维码
  Formatting.swift                时间与文件大小的格式化、传输速度和剩余时间的写法、「最近一次在线是多久以前」；TextPreview 给列表与提示条用的文字摘要与节选
  Links.swift                     文字里的网址：认出的范围和点了打开的地址（SPEC §5.5），与 Android 的 `data/Links.kt` 是同一套规则
  PastedFiles.swift               剪贴板里的图片和文件怎么变成待发送引用的文件，会话输入框里的 ⌘V 什么时候被接住（SPEC §5.5）
  NameLookup.swift                域名换地址，发起配对时把对方的 IP 一起记进对端
  PeerRemoval.swift               移除一台设备：先删收到的文件，再删会话，最后删对端
  MessageRemoval.swift            删掉一组消息和它们带着的文件，删一条、清空会话、移除设备共用这一条路（SPEC §4.3、§5.5）
  TransferTracker.swift           传输速度和剩余时间的算法：样本窗口、什么时候值得上报，时间由调用方注入（SPEC §5.5），与 Android 的 `data/TransferTracker.kt` 是同一套规则、同一组用例
  Screenshots.swift               取截图（SPEC §3.4、§5.5）：Peer.offersScreenshots 决定入口显不显示，ScreenshotText 是失败时的话，ScreenshotPicker 是浮窗的状态。只有 Android 提供端点，Mac 只请求
  SendKey.swift                   回车这一下是不是发送（SPEC §5.5「发送键」），与 Android 的 `data/SendKey.kt` 是同一套规则、同一组用例
  ArrivalAlert.swift              收到消息时怎么提醒：不提醒、只弹提示条、提示条加响铃和 Dock 弹跳（SPEC §4.3）
  PeerAlias.swift                 设备改名的规则：别名去首尾空白，显示用的名字有别名用它（SPEC §4.1、§5.5），与 Android 的 `data/PeerAlias.kt` 是同一套规则、同一组用例
  PeerPresence.swift              对端在 Tailscale 上的在线状态：在线是直连还是走中继，不在线时最近一次在线是多久以前（SPEC §5.5），只做 Mac
  Announcer.swift                 打招呼（SPEC §4.3）：对每台对端发一次 `/v1/info`，让对方把这台设备的新地址记下来；启动发一轮，本机地址变了再发
  SendBadge.swift                   Dock 图标上的发送结果角标：记现在该标什么，「✓」到点就擦，「!」等用户切回来或打开那个会话才擦（SPEC §4.3），只做 Mac
  ConnectionDiagnosis.swift        诊断一台设备能不能连上（SPEC §5.5「设备连接诊断」）：四步各查什么、失败时怎么说，结论和发不出去的原因用同一批话
  AgentServer.swift               给 AI 用的 MCP 入口（SPEC §4.4）：JSON-RPC 的编解码与分发，应用进程和转发进程共用
  AgentTools.swift                三个工具的清单、参数解析、按名字挑设备（DevicePicker）、AgentBackend 协议
  AgentRunner.swift               应用进程里的执行者：挑设备、入队、等结果，把结果写成给 AI 看的一句话
  ControlServer.swift             应用进程里的回环端点，只绑 127.0.0.1，验 X-RemoteSync-Token
  ControlEndpoint.swift           control.json 的读写（端口、令牌、进程号）
  AgentForwarder.swift            `RemoteSync --mcp` 转发进程：stdin 每行一条 JSON-RPC，POST 给应用
Sources/RemoteSync/               SwiftUI 界面，保持薄
  ArrivalNotice.swift             收到消息时弹在右上角的提示条，不抢焦点的 NSPanel
  ScreenshotPopover.swift         取截图浮窗的内容视图，状态都在 ScreenshotPicker 里，这里只摆出来
  Thumbnail.swift                气泡里的缩略图和它的缓存、加载；待发送附件条里替掉文件图标的小缩略图 AttachmentThumb；出缩略图的 ThumbnailLoader 按照片自带的方向转正
  DiagnosisSheet.swift           诊断连接的那一页：四步和结论。结果都在 AppModel.diagnosis 里，这里只摆出来
Tests/RemoteSyncCoreTests/        单测，含真实 NIO 服务端加 URLSession 的回环全链路
Tests/Support/                    TestScratch：测试的临时目录怎么建、以前进程留下的怎么清，两个测试目标共用
Tests/RenderProbe/                界面离屏渲染探针（设了 REMOTESYNC_RENDER_DIR 才渲染）、消息行的版式测试、要经过 AppModel 的移除设备测试、删除消息和取消发送的测试、⌘V 进待发送的测试、回车发送的测试、收到消息时怎么提醒的测试、窗口置顶的测试、设备改名的测试、设备在线状态的测试、点图片看大图的测试、待发送附件缩略图的测试、Dock 图标发送结果角标的测试、传输状态行和取截图浮窗的版式测试、诊断连接那一页的测试、出缩略图时按照片方向转正的测试、连接方式的测试
Resources/Info.plist、AppIcon.icns
build.sh                          构建并组包
scripts/assemble-app.sh           把 SwiftPM 产物组进 .app
scripts/make-dmg.sh               把组好的 .app 做成 DMG，镜像里带一个指向 /Applications 的快捷方式
scripts/verify-app.sh             对真实应用做回归：接收端、到达提示条、给 AI 用的 MCP 入口
scripts/mock-peer.py              假对端，记录收到的请求，用来验证发送与重试
scripts/window-id.swift          列出某个应用的窗口编号，供截图用
scripts/notice-state.swift        判断到达提示条此刻在不在屏上，屏幕锁着时输出 locked
scripts/make-icon.swift           生成图标，底色和图形与 Android 的启动图标是同一份
```

## 命令

```sh
cd mac && swift build --product RemoteSync     # 编译
cd mac && swift test                           # 单测，当前 480 个（Core 的 381 个加 RenderProbe 的 99 个，汇总分两行打印）
cd mac && REMOTESYNC_RENDER_DIR=/tmp/remotesync-render swift test --filter RenderProbe   # 界面离屏渲成 PNG，浅色深色各一张
zsh mac/build.sh                               # Debug 组包，产物 mac/build/RemoteSync.app
zsh mac/build.sh --release                     # Release 组包
zsh mac/build.sh --release --dmg               # Release 组包再做成 DMG，产物 mac/build/RemoteSync-<版本>.dmg
zsh mac/build.sh --release --install           # Release 构建并装进 /Applications，然后拉起
zsh mac/scripts/verify-app.sh                  # 真实应用回归，43 项；屏幕锁着时跳过其中 3 项
```

改完任何 `RemoteSyncCore` 或界面代码，按顺序跑 `swift test`、`zsh mac/build.sh`、`zsh mac/scripts/verify-app.sh`，三个都绿才算完。

`verify-app.sh` 固定用 57290 端口，真实的应用开着时会直接报「监听的不是刚启动的应用」。先退出它，跑完再拉起。`--install` 最后一步是不带 `-g` 的 `open`，会把应用带到前台；用户在用别的应用时改成自己装，再 `open -g -a RemoteSync`。

打 Release 包前看一眼剩余空间（`df -h /System/Volumes/Data`）。第一次打、或者链接参数变了之后，swift-nio 会在 Release 下从头编一遍，要几个 GB。2026-12-07 磁盘只剩 1GB 时编到一半把盘写满，连别的工具都起不来。

改动进了 `main` 以后，`.github/workflows/release.yml` 在 GitHub 的 `xcode-27` 构建机（选 Xcode 27.2，和本机同一个版本）上跑 `zsh mac/build.sh --release --dmg`，把 DMG 发到 Releases 上 tag 为 `continuous` 的那一条，每次合并都用新的替换。本机的 Gatekeeper 检查是关着的，别的 Mac 上第一次打开被拦的那一步在这里验不了。

每整跑一次都要退出用户正在用的应用，所以改了这个脚本之后别拿整跑当调试手段。先 `zsh -n` 查语法，再用一次失败运行留下的数据目录（脚本失败时会把目录留在 `/tmp/remotesync-verify.*`）对着里面的输出文件离线演练新加的检查，全对了再整跑。

提示条的两项「弹出来」检查各是最多等 5 秒的轮询（`notice_wait`）。提示条上屏比消息入库晚零点几秒，只看一眼是在和它赛跑。2026-12-07 整跑时见过一次两项都报没弹出，同一个包紧接着三次全过，那次的原因没查清。两个候选：窗口刚弹出来时被用户点到了，应用成了前台应用，就不再弹提示条；窗口服务器那一下晚了。碰到时先看最前面的应用，重跑一次，别急着改界面代码。

## 设计约束

- 逻辑只能进 `RemoteSyncCore` 并带单测。`Sources/RemoteSync/` 里只放视图和 `AppModel` 的界面胶水。
- `RemoteSyncCore` 用 Swift 6 严格并发。存储是 `@MainActor` 的 `@Observable` 类，界面直接观察它们。NIO 的连接处理器不是主线程的，收尾时跳进 `Task` 调 `RouteTable.handle`，主线程只做落库。
- 传输进度放在 `TransferProgress` 的内存字典里，不进 `Message.state`。否则每来一个字节都要重写整个 `messages.json`。
- 消息和令牌的落盘文件在 `~/Library/Application Support/RemoteSync/`。文件内容损坏时另存成 `.corrupt-<时间戳>` 再从空开始，不崩溃也不覆盖。
- 设置 `REMOTESYNC_DATA_DIR` 可以换数据目录，自动化验证必须用它，不要碰真实数据。
- 端口改动后调用 `AppModel.restartServer()`。服务端先试监听 `"::"` 双栈，失败再退回 `"0.0.0.0"`。
- 准入和文件上传的令牌校验必须在请求头阶段做完（`ConnectionHandler.begin`），不能等请求体收完。没过的请求一个字节都不能落盘，`HardeningTests.swift` 守着这条。
- 连接方式（SPEC §3.1、§5.5）。判断在 `RemoteSyncCore/Models.swift` 的 `ConnectionMode`，准入走 `Admission`（`Admission.swift`）：飞连一档放行 IPv4 私网加回环，两档互斥。`LocalConfig.connectionMode` 的键不在、值不是字符串（写成了数字）、原始值不认识，三种都按 tailscale（`try? decodeIfPresent`），不能让整份配置解不出来、把令牌换掉。`ConfigStore` 带着 `ModeSnapshot`，`update` 时同步刷新；准入在 `HTTPServer` 的连接处理器和 `Router` 里都问注入的 `@Sendable () -> any Admission`，AppModel 把 `config.mode`（Sendable 的快照，不是主线程隔离的 config 本体）捕获进闭包、取它的 `network` 传下去，换了设置立刻生效，不用重启接收服务。设置页里这一行在「接收」分组、「这台 Mac 的地址」的上面（SPEC §5.5）：它决定地址行显示什么，两行要挨着。空设备列表那句也跟着链路走（`NetworkLink.emptySentence`）。
- 连接层的边界（SPEC §4「边界」）。`ArchitectureTests` 守三条：连接层的八个文件（`HTTP`、`HTTPServer`、`HTTPClient`、`RouteTable`、`Endpoint`、`Admission`、`NetPolicy`、`Tokens`）里出现的名字，必须全部是这八个里声明的，没有白名单（2026-12-17 清空，业务只通过 Admission、HTTPRejection、HTTPRejections 这几个接口和连接层来往）；`ConnectionMode` 只许出现在名单里的文件；欠账名单里不留过期的行。测试自己扫源码的顶层声明，新加一个业务类型不用改测试。守卫数的是代码里的提到：读源码时从头扫一遍，字符串和注释的字面部分去掉，插值里的表达式留着（`itCountsCodeNotStringsOrComments`，和 Android 是同一组用例）。别用正则去配引号，第一版就是正则，`"\(Peer.bracketed("x"))"` 这种插值里套字符串的写法认不出来，是变异不红才查出来的，错了还是静默的。连接层要用的东西从构造参数传现成的值进去（`HTTPServer` 的端口、上传目录、准入、`RouteTable` 的内置拒绝都是这样），别让它去认 `LocalConfig`、`AppPaths`；连接层不给默认的网，`RouteTable.handle` 的准入、`HTTPServer.Options` 的准入、`RouteTable` 的拒绝都是必填，测试省事用的默认值在 `RemoteSyncCoreTests/TransportDefaults.swift`。在那种辅助文件里给连接层的构造函数写同标签的便捷版本时，转调必须把连接层那个的每个参数都写全：2026-12-17 写过一个少一个参数的版本，转调匹配回了它自己，无限递归，测试进程以信号 11 崩掉，崩溃报告里写着 `Thread stack size exceeded due to excessive recursion`。清掉一处按连接方式的分叉，就从 `stillBranchingOnMode` 删一行；2026-12-14 晚两端都清空了，再出现一处分叉守卫就红。Mac 的名单按类型名和 `.tailscale`、`.feilian` 两种枚举值的写法找（点前面不是标识符字符才算，`model.tailscale` 那种缓存的设备列表不算），写 `model.connectionMode == .feilian` 也认得出。把界面改成问链路时，问的地方要读 `model.link`（它读设置里的连接方式），换成不观察连接方式的写法，切了方式界面不会重画。
- 发请求的分工（SPEC §4「发送」）。`HTTPClient.swift` 是通用的客户端，只管连接：地址和每个请求都带的头从构造参数进来，2xx 以外抛 `HTTPClient.Rejected`，地址拼不出来抛 `HTTPClient.Failure.badAddress`，连不上的 `URLError` 照原样往上抛。`PeerClient.swift` 只管每个端点的消息，在自己的 `translated` 里把前两种翻成 `SendFailure`，报错文字没变。`PeerClient.pairingClient` 是配对用的、不带任何头的客户端，用完调 `finish()` 会话才散。2xx 的正文解不开时两端都照解码错误往上抛（Mac 是 `DecodingError`），不另编一句话；`PeerClientHeaderTests.undecodableContentIsThrownAsIs` 和 Android 的 `PeerClientTest` 是同一条。这是用户 2026-12-17 定的，以前 Android 说「对方返回的内容无法识别」。
- 配对的确认框（SPEC §3.4、§5.5）。`ReceiveService.pair` 在交给确认框之前按请求里的令牌在 `PeerStore` 里找已有的记录，连同请求一起交给 `PairApprover`（`PairingCoordinator.Pending.known`，没有是 nil）。正文在 `ContentView.swift` 的 `PairingConfirmation.message(for:)`：第一句一定带来源地址，令牌对上时第二句换成「它之前和这台 Mac 配对过…」，旧地址取那条记录的 `host`；来源地址过一遍 `NetPolicy.canonicalAddress` 再给用户看（双栈下 IPv4 来源带 `::ffff:` 前缀）。系统弹窗离屏渲不出来，`PairingDialogTests` 钉的是拼正文的函数。确认框挂两份（`ContentView.swift` 里的 `pairingConfirmationAlert`）：一个窗口同时只能挂一个 sheet，「添加设备」的 sheet 开着时挂在主窗口上的那份出不来，2026-12-14 真机上手机一直等到 Mac 回 504「对方没有响应」，而扫码配对时「添加设备」正开着。所以 `AddPeerSheet` 里另挂一份，盖在二维码上面；两份谁来显示在 `PairingConfirmation.shows`，`PairingDialogTests` 守着互斥。盖在二维码上面的样子只能上真机看。
- 发请求时的 `X-RemoteSync-From` 用的是这台设备此刻的令牌：`BearerToken` 有 `value` 读数，AppModel 把 `config.bearer`（Sendable 快照）捕获进闭包传给 `Sender`、诊断和按对端缓存的 `PeerClientCache`，重新生成令牌以后发出去的头里就是新的，不用重启。`PeerClient.ownToken` 是 `@Sendable () -> String`，每次发请求读一次；单测里传 `{ "字面量" }` 或对着一个 `Box` 读。`PeerClientHeaderTests.theHeaderFollowsTheCurrentToken` 用两条只靠令牌头分得出的对端守着这条。
- 认对端（SPEC §3.1）。发送方每个带 `Authorization` 的请求都带 `X-RemoteSync-From: <自己的令牌>`（`PeerClient(peer:ownToken:)`），`pair` 不带。接收方 `PeerStore.peer(senderToken:from:)` 一条路走完：先按令牌认（`Tokens.constantTimeEquals`），认出而来源地址是新的就把对端挪过去（`move(id:to:)`，host 换规范形式的新地址、addresses 换成只有它）；没带头或对不上再按来源地址认；都对不上抛 `.unauthorized`。`/v1/info` 也走这一条，所以登记的处理器拿得到 `RemoteHost`。`PeerStore.upsert` 的合并键在地址之外加了「令牌相等」：按令牌合并时 host、port、name、platform、addresses 照新记录换，id、createdAt、别名留旧的，不并地址；按地址合并的行为一点不变（仍然并 addresses）。
- 打招呼（SPEC §4.3）在 `RemoteSyncCore/Announcer.swift`。启动发一轮，之后每 30 秒把本机在当前方式下的地址和上一次比，变了再发一轮；地址读不出来不动也不更新上一次的值。靠打招呼判在线状态的网每一轮都发（链路的 `announcesEveryRound`，现在是飞连），不看地址变没变：飞连没有可查的状态，这一次请求通没通就是对端在不在（SPEC §5.5）。每一轮跑完把每台对端的状态交给 `onRound`，通了是 `.reachable`，没通是 `.unreachable(lastSeen:)`，`lastSeen` 是这次运行里最近一次打通的时刻（`now` 可注入）。对端一个都连不上不影响别的，也不抛。客户端和发消息、取截图共用 `PeerClientCache`（在 `RemoteSyncCore/PeerClient.swift`，AppModel 建一份交给三处），不每轮新建 URLSession；客户端工厂、地址闭包和间隔都可注入，`AnnouncerTests` 用自己的 URLProtocol 替身（静态状态不和 `StubURLProtocol` 共用，两组并跑互不踩）。
- 本机地址（SPEC §3.6）在 `RemoteSyncCore/LocalAddresses.swift`：先隧道网卡（`utun` 开头）上的私网 IPv4；没有时退到当前默认网络那张网卡（SCDynamicStore 的 `State:/Network/Global/IPv4` 里的 `PrimaryInterface`，`defaultInterfaceName()` 单独读）上的私网 IPv4——手机上蜂窝网卡的地址也是私网，不能让它排在 Wi-Fi 前面；读不到默认网卡再按传入顺序取普通网卡上第一个私网 IPv4。纯函数收 `[InterfaceAddress]` 加 `defaultInterface:`，`systemAddresses()` 用 getifaddrs 读正在运行的接口上的 IPv4；测试里注入列表和网卡名，别靠真机。
- 这台机器上的 `tailscale` 命令是一个失效的包装脚本，跑了就失败。飞连方式下所有读 Tailscale 的路径（侧栏轮询、回到前台、添加设备弹窗、诊断第一步、发送失败归因）都不许碰它：`AppModel.refreshTailscale` 按方式短路，`presence(for:)` 在飞连下不碰 Tailscale、看打招呼的上一轮，`Sender`、`ScreenshotPicker`、`Diagnoser` 在飞连方式下把 tailscale 状态当 nil。测试里的 `tailscale` 闭包一律传定死的。
- 手填的对方地址先过 `AddressInput.problem`，再建 `Peer`。`HTTPClient.baseURL(host:port:)` 是可选值，不许强解包。
- 主窗口的 `NSWindow` 由 `ContentView` 背后的 `MainWindowAnchor` 报给 `AppModel`。收到消息时问它 `isMiniaturized`：最小化的窗口看不见，要照常弹提示条。
- `ConnectionHandler` 一个连接只有一个实例，逐请求的状态必须在每个请求头到来时清掉（`begin`）。Android 的 HTTP 客户端会复用连接，传完文件后下一个带请求体的请求还走这条连接。`HardeningTests.connectionStaysUsableAfterAnUpload` 守着这条。
- `PairCode.json` 是手工拼的。系统的 `JSONEncoder` 在这台机器上不保证键的输出顺序，而扫描方按固定字面量做 golden 测试。
- 文字里的网址两端用同一套认法（SPEC §5.5）。逻辑在 `RemoteSyncCore` 的 `Links.swift`，气泡在 `ChatView.swift` 的 `messageText` 里拼 `AttributedString`。改规则要连 Android 的 `data/Links.kt` 和两端的 `LinksTests`、`LinksTest` 一起改。Swift 的 `Regex` 不支持向后断言，也不是 `Sendable`，所以开头前面是不是紧挨着字母、数字或 `. / - _ +` 在代码里判，正则写在 `find(in:)` 里面现建。正则一律按码点认（`matchingSemantics(.unicodeScalar)`），预筛也按码点扫，和 Java 的一样：默认按字素簇认，零宽的 ZWJ、ZWNJ 会跟着前一个字一起被吞进网址，`://` 后面跟着组合符号时 `://` 本身都找不到。不区分大小写的开关不能用，它开到字符类上，`@` 会连反引号一起认进去，所以开头的字母把大小写一个个写出来。`hasPrefix` 一类按字比的也靠不住，前缀一律按码点比。正则是一口贪心咬到底的，裁掉不属于网址的部分以后要从留下的末尾接着找，否则 `https://a.com和https://b.com` 只认出前一个。裁开的末尾会断在一个字的中间，原字符串上这种位置的下标只能拿来切片，不能拿去按字取，所以后半段另起一个字符串做，长度按 UTF-16 的码元数折回去。主机那一段按码点判，不按字：分解的组合符号会带着前一个字母算成一个非 ASCII 的字，和 Android 按码元判的结果就不一样了。改了它就拿一批输入和 Android 对照一遍，2026-12-08 用 4054 条对照过：全部 ASCII 字符挨个放在网址的前后、组合符号、零宽字符、随机串都要有，剩下的差别只该是 Mac 上系统解析不了的地址。
- 发起配对走 `PeerClient.initiate`，不要调了 `PeerClient.pair` 再自己存。对方发来的消息按来源地址认对端，手填的是域名、或者列表里选的设备没带地址时，要把它的 IP 一起记进 `Peer.addresses`，否则一律 401。地址由 `NameLookup` 用 `getaddrinfo` 解析，它阻塞到有结果，所以放在 GCD 的队列上，不占 Swift 并发的协作线程；IP 字面量不查 DNS。解析不了就照旧只存域名，对方已经存下了这边，不能因为查不到地址就不存。这台 Mac 上 Tailscale 的 MagicDNS 名只解析出 IPv4（2026-12-08 实测，在线的设备也是），所以 `addresses` 里通常只有一条。`EndToEndTests.pairingByHostnameStillRecognizesThePeerLater` 和 `pairingResolvesTheNameWhenTheListHasNoAddress` 守着这条。
- 发不出去时只说能确切知道的事（`ProtocolError.swift` 的 `FailureText`）。调用方只问链路（`NetworkLink.swift`，SPEC §4「链路」）：`FailureText.describe(_:host:link:)` 遇到 `URLError` 就问它一句 `trouble(reaching:)`，它确切知道才说。Tailscale 的链路读本机的 Tailscale：`BackendState` 不是 `Running` 就说本机没连上，`NeedsLogin` 单说；对端那台 `Online` 是 false 就说对方不在线，带上 `LastSeen` 距今大概多久；读不出来、输出里没有这些键、不认识那台设备，都不下结论。飞连的链路只看本机有没有私网地址（`LocalAddresses.hasPrivate`），一张都没有就说没连上飞连。链路说不准再按错误码说名字解析不了或者连不上，网络名跟链路走。对方明确拒绝的失败不问。`Sender` 和 `ScreenshotPicker` 的 `link` 闭包默认是 Tailscale 的链路、真读系统，单测里一律传定死的，不然说法跟着跑测试那台机器变。`NetworkLinkTests`、`FailureTextTests`、`FeilianFailureTextTests` 守着这些，口径在 SPEC §5.1。
- 移除设备走 `PeerRemoval.remove`，顺序是文件、会话、对端。文件删不掉不挡住移除，返回没删掉的目录。`PeerStore.remove(id:)` 和 `MessageStore.remove(ids:)` 先写盘再改内存，存不下来时抛错，对端还留在列表里，再移一次能接着做完；其余写盘的方法还是先改内存再落盘，没有动。结果由 `AppModel.removePeer` 翻成一句话存进 `removalNotice`，`ContentView` 用系统的提示框弹出来，排在确认框后面。`PeerRemovalTests` 守的是 `AppModel.removePeer` 到落盘这一段，它放在 `RenderProbe` 目标里，因为要经过 `AppModel`；提示框能不能在确认框后面弹出来它管不到，只能上真机看。Mac 的移除在主线程做，和其余落盘一样，只删文件、写两个 JSON。
- 删除消息与清空会话（SPEC §4.3、§5.5）走 `MessageRemoval.remove`，移除设备也走它：先删收到的文件所在的目录，再 `MessageStore.remove(ids:)`。Mac 上发出的消息的 `fileURL` 是用户的原文件，永远不删。`Message.isOnTheWay`（已入队或发送中）的消息不给操作入口：两端的投递对已经删掉的消息只是跳过落状态，传输本身停不下来。菜单项由 `Message.actions(fileExists:)` 给出（`MessageAction`），界面照着列表出，`MessageActionTests` 守着规则，Android 的清单是同一组用例。`AppModel.deleteMessage` 和 `clearConversation` 返回 nil 或者一句给用户看的话，界面存进 `actionNotice`（带标题，移除、删除、清空共用一个系统提示框）。会话页只在消息条数不减少时滚到底，删掉一条不跟着滚；`onChange(of:initial:)` 的两参数闭包在初次调用时旧值等于新值，所以判的是「不减少」而不是「增加」。右键菜单是 `NSMenu`，离屏渲不出来，菜单能不能弹出来、同一个视图上挂两个 `confirmationDialog` 会不会互相挤掉，只能上真机看。
- 取消发送（SPEC §4.3）走 `Sender.cancelSend`：先看库里的记录，调用方手里那份可能是菜单弹出来时的样子，文件在菜单开着的那一会儿传完了就不能再取消；只取消还在路上的文件。然后 `MessageRemoval.remove` 删记录，最后 `UploadHandle.cancel()` 停上传。顺序不能反：记录存不下来时抛出去，上传不能停。`UploadHandle` 在 `deliver` 查得到对端以后、任何挂起点以前就登记进 `uploads`，取消赶在建连接以前也找得到它。它记着「已经要求取消」，`UploadTask.run` 建好任务先 `install` 再 `resume()`。`deliver` 开头查记录还在不在，排队中被取消的文件不会发出去；`catch` 里再查一次，取消以后迟到的失败不标。对方一个字节都不读、写卡在半路时，停上传靠的是 `URLSessionTask.cancel()`。`CancelSendTests` 和 Android 的 `CancelSendTest` 是同一组情形，一端加用例另一端同步加；经过 `AppModel` 的那两条在 `RenderProbe` 目标的 `MessageDeletionTests` 里。把手的形状两端一样（SPEC §4「发送」）：Android 从 2026-12-17 起也用 `UploadHandle`，不再把连接交给调用方。
- 传输速度和剩余时间（SPEC §5.5）的算法在 `RemoteSyncCore/TransferTracker.swift`，和 Android 的 `data/TransferTracker.kt` 是同一套规则，`TransferTrackerTests`、`TransferTextTests` 和 Android 的 `TransferTrackerTest`、`TransferTextTest` 是同一组输入与期望值，一端加用例另一端同步加。时间由调用方注入，`Sender.throttle(for:)` 里才读单调时钟（`ProcessInfo.processInfo.systemUptime`）。`UploadTask` 的进度回调报的是已传字节和总长，不在那一层算比例。整百分比用整数算（`sent * 100 / total`），传完时它到 100，所以传完一定上报，不用另判。算不出速度时剩余时间也是 nil，哪怕已经传完：一秒内传完的小文件末了那一行只有「100%」。
- 取截图（SPEC §3.4、§5.5）只有 Android 提供端点。Mac 的 `Endpoint` 里有取截图的三个端点（客户端要拼路径），但 `ReceiveService.routes` 不登记它们，照未知路径回 404，`EndToEndTests.screenshotPathsAreUnknownOnTheMacSide` 守着这条。入口显不显示看 `Peer.offersScreenshots`：对端的 `platform` 是 nil 或空串（不知道）时也显示，列表回了 404 才知道对方不是 Android。三个请求在 `PeerClient`，按对端缓存的 `PeerClient` 是 `RemoteSyncCore/PeerClient.swift` 里的 `PeerClientCache`，和发消息、打招呼共用一份，`PeerClientCacheTests` 守着同一条对端记录只建一次、记录变了才换。失败的话在 `ScreenshotText`：对方明确回的 403 `screenshots_off` 和 404 有固定的话，不问链路；其余的问链路（`NetworkLink`）再照 §5.1 说。拼成整句时原因末尾自己带着句号就不再加，`FailureText.describe` 的输出两种都有。浮窗的状态在 `ScreenshotPicker`，网络和 Tailscale 都靠闭包注入，`tailscale` 闭包默认真查，单测里传定死的。取回是叫对方把截图当一条普通的文件消息发过来，请求方不另写接收的路径。`ScreenshotPickerTests`、`ScreenshotClientTests`、`ScreenshotCodingTests` 守着这些，`ScreenshotCodingTests` 和 Android 的 `ScreenshotCodingTest` 是同一组字面量。
- `TransferProgress.Entry` 标了 `nonisolated`。它是 `@MainActor` 类的嵌套类型，不标会跟着隔离到主线程，上传回调所在的线程上就构造不了它。这是 Swift 6.1 起的写法，本机的工具链是 6.4.2。
- 速度和剩余时间的写法自己写（`Formatters.speed`、`remaining`、`transferLine`），不用 `ByteCountFormatter`。2026-12-10 在 zh_CN 下实测，它把 1500 字节写成「2 KB」、0 写成「Zero KB」，KB 这一档不带小数；Android 的 `formatShortFileSize` 写的是「1.5 kB」。两端对不上，所以按 SPEC §5.5 的规则各写一份。`Formatters.fileSize` 没动，文件大小照旧用它，空文件在这台机器上显示「Zero KB」是已知的。
- 发送中的文件气泡状态行是定宽的，`FileBubble` 上三个常量：文字格 198、进度条 88、整行 294。文字变长变短气泡宽度不变，气泡最宽 372，在 380 的封顶之内。`stateLine` 是 internal 而不是 private，`Tests/RenderProbe/TransferLineTests.swift` 要渲真实的它量宽度。
- ⌘V 把剪贴板里的图片和文件送进待发送（SPEC §5.5）。SwiftUI 的 `onPasteCommand` 和 `pasteDestination` 接不到输入框里的 ⌘V，`onKeyPress` 也不行。焦点在输入框时，粘贴命令的接收者是输入框背后的系统文本视图（`_SystemTextFieldFieldEditor`），它先处理掉：剪贴板里只有图片时什么都不发生，是文件时把路径当文字插进去。2026-12-09 用不上屏的窗口实测。所以 `AppModel.start()` 里装一个 `NSEvent.addLocalMonitorForEvents(matching: .keyDown)`，它在事件派发给窗口之前先看到按键。只接主窗口里、第一响应者是文本视图时的纯 ⌘V，剪贴板里有文字就让开。从菜单点「粘贴」不经过它。判断和落盘在 `RemoteSyncCore` 的 `PastedFiles.swift`：位图存成 PNG 放进 `AppPaths.pastedDirectory`，`prepare()` 每次启动清空它；文件原样引用，不复制。`PastedFilesTests` 和 `RenderProbe` 目标里的 `PasteShortcutTests` 守着这些。
- 发送键（SPEC §5.5「发送键」）。判断在 `RemoteSyncCore/SendKey.swift` 的 `SendKey.sends`，`SendKeyTests` 和 Android 的 `SendKeyTest` 是同一组用例，一端加用例另一端同步加。开关是 `LocalConfig.enterToSend`，默认开；配置里已经存成关的不跟着默认值变。`LocalConfig` 加字段必须自己写 `init(from:)`，新字段用 `decodeIfPresent`：`ConfigStore.init` 把解不出来的配置当成还没有配置，会写一份新的并把令牌换掉，已配对的设备全失效。`ConfigStoreTests` 和 `LocalConfigCodingTests` 守着这条。回车走 ⌘V 那个本地按键监听，先看粘贴，再看回车。只接主窗口里、第一响应者是文本视图、不带 ⌘ ⌥ ⌃ 的回车（主键盘 36、小键盘 76），带 ⌘ 的留给发送键的键盘快捷键。没东西可发（草稿只有空白，也没有待发送附件）时也接住，输入框不换行。草稿在 `AppModel.drafts`，按会话各留各的，不落盘，移除设备时一起删，`ComposerView` 用 `model.draft(for:)` 和 `setDraft` 拼绑定。`ChatView` 上的 `.id(peer.id)` 还留着，切换设备时滚动位置从头开始靠它。经过 `AppModel` 的用例在 `RenderProbe` 目标的 `EnterToSendTests` 里。
- 收到消息时怎么提醒（SPEC §4.3）由 `RemoteSyncCore/ArrivalAlert.swift` 的 `ArrivalAlert.decide` 定，`ArrivalAlertTests` 守着三档和「提示音和 Dock 弹跳」开关。`AppModel.announce` 只按结果调两个出口：`soundAndBounce`（Dock 弹跳加一声 Pop）和 `showNotice`（弹提示条）。这两个是 `AppModel` 上的闭包属性，`RenderProbe` 的 `ArrivalAlertWiringTests` 把它们换成记数的再调 `announce`，所以 `announce` 是 internal。别在用例里用默认的那两个：会真的响一声，并把提示条弹到用户屏幕上。应用在前台、主窗口开着没最小化的那一档在离屏下造不出来（测试进程成不了前台应用），只有纯逻辑用例。开关是 `LocalConfig.arrivalSoundAndBounce`，默认开。设置页的离屏渲染只到上半页，「通用」分组里的两个开关都没渲出来看过。
- 窗口置顶（SPEC §4.3）是 `AppModel.mainWindowFloating`，只改主窗口的 `level`（`.floating` 或 `.normal`）。菜单项在 `RemoteSyncApp.swift` 的 `.commands` 里，「显示」菜单「打开接收文件夹」下面，⌥⌘P。不落盘，只在这一次运行里有效；窗口关着时拨它，`attachMainWindow` 在窗口下次接上来时套用。菜单本身离屏渲不出来，`RenderProbe` 的 `WindowFloatingTests` 用不上屏的 `NSWindow` 量 `level`。
- 设备改名（SPEC §4.1、§5.5「设备改名」）。别名是 `Peer.alias`，只存本机的 `peers.json`，不上线。规则在 `RemoteSyncCore/PeerAlias.swift`，`PeerAliasTests` 和 Android 的 `PeerAliasTest` 是同一组用例，一端加用例另一端同步加；去空白连换行一起去（Android 那边是 `trim()`）。写入对端的地方都走 `PeerStore.upsert`，它按地址合并到已有那一条时保留别名，所以对方重新配对不改别名。写入对端只走 `upsert`、`move(id:to:)` 和 `rename`，没有按 ID 整条覆盖的口子。给用户看的设备名一律用 `displayName`（侧栏、会话标题、提示条、最近收到、给 AI 的清单、按名字挑设备），`.name` 只在匹配和线路上用。入口是侧栏右键的「改名…」，提示框挂在侧栏的 `List` 上，离屏渲不出来，和「移除…」「清空会话…」两个提示框不在同一个视图上；改名失败的那句经 `actionNotice` 弹出，能不能在改名提示框收起后接着弹出来没验证。经过 `AppModel` 的用例在 `RenderProbe` 的 `PeerRenamingTests` 里。
- 设备的在线状态（SPEC §5.5「设备的在线状态」，只做 Mac）。判断在 `RemoteSyncCore/PeerPresence.swift` 的 `TailscaleStatus.presence(forHost:addresses:)`：本机的 Tailscale 不是 `Running`，或者列表里没有这台设备（先按 `host` 找，再按 `addresses` 一个个试）就是 `.unknown`，不显示点；`AppModel.presence(for:)` 问链路：Tailscale 的链路看上一次读到的状态，飞连的链路读 `linkPresence`，它是打招呼每一轮经 `announcer.onRound` 刷进来的，还没发过一轮是 `.unknown`。`AppModel.refreshLinks()` 现在就发一轮（回到前台、切到飞连时调），链路的 `announcesEveryRound` 为假时什么都不做。测飞连下的状态点先把 `model.announcer.client` 换成替身（`ConnectionModeTests` 的 `LinkStub`），不然会真的去连对端。直连只看 `CurAddr` 有没有值，`Relay` 对每个对端都有值、离线的也有，不代表走中继（2026-12-10 看真实输出量的：在线但空闲的设备 `CurAddr` 是空串）。`LastSeen` 是 `0001-01-01` 开头的零值时 `parse` 就读成 nil。读的入口只有 `AppModel.refreshTailscale()`，它调 `readTailscale`（默认真跑 `tailscale status`），飞连方式下整个函数短路。`startTailscalePolling()` 起循环和 `didBecomeActive` 的监听，`start()` 里调一次；读失败时 `tailscale` 是 nil，点全部不显示，下一次读成功就回来。经过 `AppModel` 的用例在 `RenderProbe` 的 `PeerPresenceTests` 和 `ConnectionModeTests` 里，构造模型以后先把 `readTailscale` 换掉再调任何会读的函数。侧栏是系统列表，离屏渲不出来，那个点的样子没看过；`start()` 里调 `startTailscalePolling()` 的那一行没有用例走。
- 渠道图标（SPEC §5.5，只做 Mac）。判法在 `RemoteSyncCore/PeerChannel.swift` 的 `PeerChannel.of(host:addresses:)`：先看 `host`，名字以 `.ts.net` 结尾或者地址在 Tailscale 网段里是 tailscale，私网 IPv4 是 feilian；再看 `addresses`。`Peer.channel` 是入口，`PeerChannelTests` 守着。按对端记的地址判，不按本机当前的连接方式。图标名在 `Theme.channelSymbol`，悬停的话在 `NetworkLink.help(for:)`，画在 `ContentView.swift` 的 `SidebarRow` 行尾、状态点的左边。整个侧栏是系统列表，离屏渲不出来，`ConnectionModeTests.theSidebarRowDrawsTheChannelIconAtItsEnd` 把 `SidebarRow` 单独离屏渲出来，和没有渠道的同一行比行尾那一带的像素；图标在真窗口里的样子只能上真机看。
- Dock 图标上的发送结果（SPEC §4.3，只做 Mac）。记法在 `RemoteSyncCore/SendBadge.swift` 的 `SendBadge`，`SendBadgeTests` 守着；`Sender.onSettled` 在一条消息有了结果（送达或失败）时叫一次，`SenderSettledTests` 守着。`Sender.mark` 以库里的记录为准：记录已经不在了（移除设备、取消发送以后迟到的失败）就不落状态也不报结果，`aMessageWhoseRecordIsAlreadyGoneIsNotReported` 守着这条，别改回拿传进来的那份直接 `update`。`AppModel.sendSettled` 是出口：用户正开着这个会话（`appIsInFront` 并且 `selectedPeerID` 是它）就不标；标了「✓」起一个 `Task` 睡 `dockBadgeLinger` 再擦，新结果来了先把旧的那个取消，不然它的闹钟到点会把新的「✓」擦掉；「!」只在应用激活（`didBecomeActiveNotification`）或者 `selectedPeerID` 切到那个会话时擦。写 Dock 的出口是 `AppModel.setDockBadge`，`RenderProbe` 的 `SendBadgeWiringTests` 把它换成记数的。激活通知走 `AppModel(paths:notifications:)` 注进来的通知中心，用例发到自己那一个上，见下面「坑」里默认通知中心那一条。「正开着这个会话」那一档在离屏下造不出来，所以 `sendSettled` 带 `appActive` 参数；最小化用一个不上屏、`isMiniaturized` 恒为真的 `NSWindow` 子类造。在测试进程里 `NSApplication.shared.dockTile.badgeLabel` 写得进去也读得出来，进程是 `.prohibited` 的，没有 Dock 图标，看不见。`[String?].last == nil` 对「末尾是一个 nil 元素」是假的（比的是 `String??`），等角标擦掉要数条数。
- 诊断连接（SPEC §5.5「设备连接诊断」）。四步各查什么、每步的说明和结论都在 `RemoteSyncCore/ConnectionDiagnosis.swift` 的 `Diagnoser.run`：前两步（本机、对方在这种网络上）问链路的 `localSteps(for:)`，标题跟着链路换字；后两步要问外面的两处（解析对方的名字、连对方），从 `Diagnoser.Probes` 进，默认的 `live(ownToken:)` 会真的跑网络，用例一律换成定死的。连对方最多等 `Diagnoser.connectTimeout`（5 秒），走的是 `PeerClient.probe`。结论取第一个败的那一步，和发不出去的原因共用 `FailureText` 里的话（`notListening`、`pairingExpired`、`localTrouble`、`feilianNotConnected`、`nameNotResolved`、`unreachable`），改一句要两边一起改。`AppModel.diagnose` 把 `link` 传给 `run`，链路经 `readTailscale()` 和 `readLocalAddresses()` 读，所以用例换的是这两个口，查之前先清旧结果，查完只在页面还开着、并且还是这台设备时才存。页面是 `DiagnosisSheet.swift`，`DiagnosisSteps` 按 `name.title(link)` 摆标题；入口是侧栏设备行右键的「诊断连接…」。`ConnectionDiagnosisTests`、`FeilianDiagnosisTests`、`ProbeTests`、`FailureTextTests` 和 `RenderProbe/DiagnosisSheetTests` 守着这些。
- 测试的临时目录一律用 `TestScratch.make("名字")` 建（Core 测试里就是 `makeTempDirectory()`），不要自己写 `FileManager.default.temporaryDirectory.appending(path: "RemoteSync…")`。用例跑完不删目录，靠每个进程第一次建目录时清掉以前进程留下的：名字里记着建它的进程号，进程不在了才删，所以同时跑两个测试进程也不会删到对方的；清理上线以前的老名字不带进程号，放满一小时才删。
- 文件的修改时间（SPEC §3.3、§3.4）。`FileMeta.modifiedAt` 是线上格式里第一个后加的字段：旧版本发的请求里没有它，所以 `FileMeta` 自己写了 `init(from:)`，用 `contains` 把「键不在」和「带了 null」分开，前者当 0，后者和别的解码失败一样让请求回 400。别用 `decodeIfPresent`：它把 `null` 当成键不在，而 Android 那边的 `kotlinx` 把 `null` 当解析失败，两端要一致。再往后加字段照这个写法。发送时现读文件的修改时间（`FileMeta.modificationTime(of:)`，排队到发送之间文件可能又被改过），收到后 `ReceiveService.receiveFile` 设回去，设不上不算错。解码那张表在 `FileMetaModifiedAtTests`，和 Android 的 `FileMetaModifiedAtTest` 是同一组字面量。解不出 `FileMeta` 时两端都说「文件信息无法解析」：`init(headerValue:)` 把解码失败也翻成这句，路由层的「内容无法解析」是给别的请求体的。两端解码器的宽容有两处不一样（2026-12-10 拿 31 条请求头对照过）：`JSONDecoder` 把 `1.0`、`1e3` 解成整数，Android 的 `kotlinx` 把带引号的数字解成整数；谁也不会这么发，没有对齐。
- 点图片看大图（SPEC §5.5「图片气泡点开先看大图」）。点图片气泡只改 `AppModel.previewURL`（`preview(_:)` 只收盘上还在的图片），`ChatView` 的根上挂一个 `.quickLookPreview`（要 `import QuickLook`；每张图片各挂一个会抢着弹），预览关掉时 SwiftUI 把绑定写回 nil。气泡下面工具里的「打开」照旧是 `NSWorkspace.open`。预览面板不上屏，没法离屏看，`RenderProbe` 的 `ImagePreviewTests` 只守「交给预览的是哪个文件」；从点击到预览弹出这一段没有用例走。
- 待发送附件条里的缩略图（SPEC §5.5）。`Thumbnail.swift` 的 `AttachmentThumb` 只认扩展名是图片的（`UTType` 是不是 `image`），因为 ImageIO 也给 PDF 的第一页出缩略图，不能靠解不解得出来判断；不是图片或者解不出来，照旧是 `Theme.fileSymbol`。缩略图 15 点见方是量出来的：文件图标那一格高 25，16 点会变成 26。缩略图的大小从 `AttachmentThumb.side` 取，别另写数字。离屏渲染跑不了 `.task`，所以它在 `init` 里同步读 `ThumbnailCache`，`RenderProbe` 的 `PendingThumbnailTests` 先往缓存里放一张纯红的 PNG 再渲、量像素；真窗口里第一次出现时靠 `.task` 加载，那一段离屏下看不到。
- 图片按照片自带的方向转正（SPEC §5.5）。自己解码图片的只有 `Thumbnail.swift` 的 `ThumbnailLoader.jpeg`，气泡里的缩略图和待发送附件条里的小缩略图都从它出。转正是 `CGImageSourceCreateThumbnailAtIndex` 做的，靠选项里的 `kCGImageSourceCreateThumbnailWithTransform: true`，去掉它相机拍的竖图就是横的。看大图是系统的快速预览，不经过这里；它自己也转正，2026-12-11 用 `qlmanage -t -s 256 -o <目录> <带方向标记的 jpg>` 量过，160×80 的出来是 80×160，这个办法只出文件、不开窗口。`RenderProbe` 的 `ThumbnailLoaderTests` 拿八种方向标记各验一遍，和 Android 的 `ui/DecodeSampledTest.kt` 是同一张方向表；它直接调 `ThumbnailLoader.jpeg`，读回来量四个角，不用离屏渲染。
- 弹窗的内容高度控制在 450 上下。窗口最小只有 460 高、默认 600，更高的弹窗会伸到窗口外面。
- `RemoteSync --mcp` 是 MCP 客户端经 stdio 拉起的转发进程，分流写在 `RemoteSyncApp.init()`。分流之前不许碰 `AppModel.shared`，那个实例会加载整个数据目录。转发进程只读 `control.json`，stdout 只许出协议行，日志一律不打。
- 给 AI 用的工具逻辑都进 `RemoteSyncCore`。加一个工具只改 `AgentTool`，清单和参数解析在一处；执行写在 `AgentRunner`，界面层只负责起 `ControlServer`。加完同步 `AgentServerTests` 里的 `tools/list` 字面值和 `verify-app.sh`。
- `ControlServer` 和接收服务端一样，靠 `configureHTTPServerPipeline(withPipeliningAssistance: true)` 保证一条连接一次只放行一个请求：响应写完之前 NIO 不让这条连接读下一个。所以慢请求跳进 `Task` 等待期间，处理器里逐请求的状态不会被踩。去掉这个选项或换 HTTP 引擎时要重新想清楚。
- 回环端点的令牌也在请求头阶段判：`ControlHandler` 收到请求头时就定下这个请求的结局。没过令牌的请求，请求体只计数不进内存，回 `401`。`ControlServerTests.unauthorizedOversizedBodyIs401Not413` 守着这条。
- `control.json` 里是本机通道的令牌，每次启动重新生成，与对端令牌无关，权限必须是 0600。应用被直接杀掉时它会留下，转发进程按进程号判存活。
- 输入栏、附件条、侧栏底部的接收状态用 `Theme.swift` 里的 `liquidGlass(in:)`：macOS 26 起是系统液态玻璃，旧系统退回 `.regularMaterial`。工程的平台要求是 macOS 15，26 起才有的接口一律放进 `#available(macOS 26.0, *)`，两个分支都要能看。
- 不用染色的玻璃（`Glass.tint`，启用态的 `.buttonStyle(.glassProminent)` 也算）。`NSHostingView.cacheDisplay` 离屏渲染时，染色的玻璃会把画在它下面的所有东西涂黑，只剩压在它上面的视图，`RenderProbe` 的会话页因此整张全黑，测试却是绿的。2026-12-07 实测。要强调色就垫实色。普通玻璃盖在色底上不黑，但浅色外观下会把颜色冲淡。
- 系统的玻璃按钮样式做不成圆的：`.buttonStyle(.glass)`、`.glassProminent` 不理 `buttonBorderShape(.circle)`，只跟着外框做圆角方块。要圆形的玻璃就 `glassEffect(.regular, in: Circle())`。
- 打包一律走 `build.sh`，不要直接拿 `swift build` 的产物去装。系统按二进制头里记的 SDK 决定窗口和控件用哪套外观，而 SwiftPM 默认的构建系统把可执行文件分两步出，只链接的那一步拿不到 SDK 版本，会把最低系统版本填进去。记成 15.0 的包是 macOS 15 的老样子：侧栏和会话栏之间一条黑线，工具栏下面的黑横线比分隔线向左多出 2pt。`build.sh` 在链接时传真实的 SDK 版本，打完再核对二进制头。查法是 `otool -l <可执行文件> | grep -A4 LC_BUILD_VERSION`。2026-12-07 用同一份代码打两个只差这个字段的包对照证实，Xcode 模板写法的最小应用也一样，和代码写法无关。
- 上一条和「坑」一节里 `.borderedProminent` 在没激活的窗口里是灰底，这两条都是在记着 SDK 15.0 的旧外观下看到的。2026-12-07 纠正之后没有重新验证，用到之前先再看一眼。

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
- 给 `View` 写 `@ViewBuilder` 的扩展时，每个分支只能有一句表达式。写两句就是把 `self` 画了两遍，2026-12-07 发送键因此多出一个。
- `TextField(axis: .vertical)` 配 `.plain` 样式，单行正好 16 高，上下不留白。和 28 高的按键放在一行里要上下各补 6，否则文字贴着行的底边，比按键的中心低 6。取值在 `Theme.composerLineHeight`。
- `.borderedProminent` 配 `.buttonBorderShape(.circle)`，在没激活的窗口里看到的是灰底，不是强调色。2026-12-07 在开发实例上所见，原因没查。
- 要一块内容既贴合宽度、又在封顶处折行，用 `ViewThatFits(in: .horizontal)`：先放 `fixedSize(horizontal: true, vertical: false)` 的那份，再放不收窄的那份，外面套 `frame(maxWidth:)`。只写 `frame(maxWidth:)` 加 `fixedSize` 的话，文字按单行量宽，再被封顶的宽度裁掉，长文字成了一行加省略号。2026-12-07 气泡上见过，`MessageRow` 是现在的写法。
- 这个外框自己会撑到封顶的宽度，内容默认在它里面居中，同一行里的 `Spacer` 挤不动它。要贴边就给外框写对齐。2026-12-07 气泡因此全浮到行中间，短消息离边两百多点，出图的测试是绿的。会话区的内边距只加在 `ChatView` 的列表上，`MessageRow` 里不再加，否则气泡离边 24，比输入栏多 12。`MessageRowLayoutTests` 渲成位图量像素，守着这两条。
- 锁屏时窗口服务器不反映窗口的变化。新窗口的放大动画停在第一帧，`orderOut` 要等这个进程下一次窗口操作才生效。`CGSessionCopyCurrentDictionary()` 里 `CGSSessionScreenIsLocked` 为真时，界面只能验证到应用内的状态（`window.isVisible`），`System Events` 这时也列不出任何应用的窗口，`screencapture` 同样失败。解锁后再做界面验证。

## 真机验证

`scripts/verify-app.sh` 会用临时数据目录起真实的 `.app`，预置一条已配对的对端，然后用 curl 打一遍接收端点。它覆盖不了配对，因为配对要人在窗口上点「同意」。验证配对时手动做：

Tailscale 来源那几条的顺序有讲究（SPEC §3.1）：先发一条不带发送方令牌头的消息（来源对不上，401），再带着 `X-RemoteSync-From` 打一次 `/v1/info`（按令牌认出，对端记录挪到 Tailscale 地址），最后打一次回环的招呼把记录挪回来，后面的检查还按回环地址认这条对端。

```sh
curl -X POST -H 'Content-Type: application/json' \
  -d '{"deviceName":"测试","port":57290,"token":"<43 个 base64url 字符>"}' \
  http://127.0.0.1:57290/v1/pair
```

窗口会弹出确认框并跳到前台，点「同意」后 curl 收到本机的名称、端口、令牌。

到达提示条不用手点。像 `verify-app.sh` 那样预置一条回环对端，往 `/v1/messages` 发一条，右上角就弹出提示条。`PID=<应用进程号> swift mac/scripts/notice-state.swift` 输出它此刻是 `shown` 还是 `hidden`。

界面效果用 `screencapture -x -o -l <窗口编号>` 截图检查，被别的窗口挡住时也能截。窗口编号用 `OWNER=RemoteSync swift mac/scripts/window-id.swift` 查，弹窗在列表里是单独的一行。

要看玻璃、材质、工具栏这些离屏画不出来的东西，用临时数据目录和 57299 端口起一个开发实例。它不会成为前台应用，数据全是假的。真实的 RemoteSync 开着时，共用它 bundle id 的实例建不出主窗口（2026-12-07 实测，直接执行二进制和 `open -g -n` 都一样），要把包拷一份、改掉 bundle id 再起：

```sh
cp -R mac/build/RemoteSync.app /tmp/RemoteSyncDev.app
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.local.remotesync.dev' /tmp/RemoteSyncDev.app/Contents/Info.plist
codesign --force --sign - /tmp/RemoteSyncDev.app
open -g --env REMOTESYNC_DATA_DIR=<临时目录> /tmp/RemoteSyncDev.app
```

真实的 RemoteSync 没开时，直接执行构建产物也行：`REMOTESYNC_DATA_DIR=<临时目录> mac/build/RemoteSync.app/Contents/MacOS/RemoteSync &`。

临时目录里预置 `config.json`（端口写 57299）、`peers.json`、`messages.json`。消息的发送状态是自动合成的 Codable，每个状态都是字典，不是字符串：`{"delivered": {}}`、`{"queued": {}}`、`{"failed": {"message": "对方没有回应"}}`。窗口编号按进程号找（`kCGWindowOwnerPID`），只认在屏上的。窗口刚出来时偶尔还没画好，截到的是整张黑的，等一下再截。浅色外观加启动参数 `-NSRequiresAquaSystemAppearance YES`。看完 `kill` 掉进程、删掉临时目录。窗口会在用户屏幕上出现几秒，用户正在点东西时别用。

驱动界面用 System Events，下面几条是 2026-12-04 实测的：

- 按按钮用 `perform action "AXPress" of <元素>`。实测它在应用处于后台时也生效，不会把应用带到前台。
- SwiftUI 的按钮在辅助功能里没有名字，按位置找：「添加设备」是工具栏的第二个按钮；配对确认框是 `sheet 1 of window 1`，右边的按钮是「同意」。
- 弹窗开着时 `tell application … to quit` 不生效。先按弹窗里的「取消」再退出。
- 给 SwiftUI 的输入框 `set value` 是假值，要用 `set focused of text field … to true`，核对 `AXFocusedUIElement` 之后再 `keystroke`。
- 侧栏的设备列表是 `outline 1 of scroll area 1 of group 1 of splitter group 1 of group 1 of window 1`，比直觉多一层最外面的 `group 1`。`set selected of row 1 of … to true` 在后台就能选中。2026-12-07 实测。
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

- 渲得出来的：会话页、输入区、空会话、无设备页、添加设备弹窗、设置页，浅色深色各一张。取截图浮窗的内容视图另有四张（有列表、没权限的那句话、没在取回时、正在取回时），由 `ScreenshotPopoverTests` 出。
- 渲不出来的：侧栏的系统列表、窗口工具栏、菜单栏菜单、提示条面板、液态玻璃。有玻璃的那几处是透明的，只看版式。这几处只能截图或上真机。
- 弹窗和设置页渲的时候会跑一次 `tailscale status`；连接方式是飞连时不跑（`refreshTailscale` 按方式短路），RenderProbe 里注入定死的 `readTailscale` 和 `readLocalAddresses`。
- 测试通过只说明没抛错，图要打开看。2026-12-05 把画和取位图的顺序写反过，图全黑而测试是绿的。
- 全黑的图也有二十多 KB，判黑要打开看，文件大小说明不了问题。
- `ScrollView` 离屏时滚不到底，要看全部消息用 `chat-full` 那张。

## 写测试时的坑

- 手写 HTTP 请求用 `joined(separator: "\r\n")` 拼。多行字符串字面量的行尾只有 `\n`，NIO 直接回 400。
- `NWConnection.receive` 不响应任务取消。读不到数据时要 `connection.cancel()`，否则任务组等子任务等到永远，测试进程挂死。
- 测试里构造 `Sender` 要传定死的 `tailscale: { nil }`、`mode: { .tailscale }`、`localAddresses: { [...] }`。默认闭包会去跑真实的 `tailscale status` 和 getifaddrs，说法跟着跑测试那台机器变。
- 回环配对的全链路用例在全量并行连跑时偶发超时。2026-12-09 连跑约 30 次见到 2 次，一次是 `bothSidesRunServersAndExchange`，一次是 `AgentRunnerTests` 里经 `pair()` 的用例，报的都是 `NSURLErrorDomain -1001` 回环请求超时，单独重跑就过，根因没有定位。碰到了先重跑，别急着改产品代码。
- 时序相关的测试用 `waitUntil` 轮询条件，不要用固定 `sleep`。请求体只发一半的用例在 `HardeningTests.swift`。
- 要造「对方传到一半只关写端」（对方读到的是正常的 EOF，不是硬断开），用 `RawConnection.closeWrite()`。`closingTheWriteSideKeepsTheReadSideUsable` 守着它的含义，不然半截请求体那条用例量的是硬断开。NIO 在半截请求体上读到 EOF 报的是 `HTTPParserError.invalidEOFState`，不通知 `.end`，不落记录。`cancel()` 发出去的是硬断开，量不出这个。2026-12-10 实测。
- 整个请求刚发完就立刻 `closeWrite()`，连接断开的收尾（`channelInactive`）会比处理请求的 `Task` 先跑到，把临时文件删掉，这条消息在接收端就丢了。真实的客户端不会这么关连接，取消发送走的也不是这条路。用 `closeWrite()` 做对照时要先等响应写出来再关。
- 时序用例写完后做一次变异验证：把被测的修复临时改坏，确认用例会红，再改回来。
- 测试的临时目录以前跑完不删。2026-12-10 在系统临时目录里攒了 21931 个、35 GiB，把盘占满，那天跑了七十多次变异。现在统一走 `TestScratch`，见上面「设计约束」。命令报 `ENOSPC` 就是盘满了；查的办法是 `du -sh /private/var/folders/vg/*/T`，再数里面 `RemoteSync*` 的目录。
- 离屏渲一张带 `.task` 的页面（页面一出现就自己去查的），转 `RunLoop` 等不来：`.task` 里那一次查询要跳回主线程才走得完，主线程被 `RunLoop` 占着。把渲染写成 async 的，用 `Task.sleep` 等到页面的状态落定再拍，最多等 10 秒（负载 120 以上时主线程十几秒轮不到，3 秒不够）。2026-12-10 实测，`RenderProbe/DiagnosisSheetTests.swift` 里的 `render` 是现成的。
- 机器负载很高时（2026-12-10 中午平均负载 30 以上，10 核，别的会话在编 Rust），全量并跑还会让在线状态那两条等轮询的用例超时（`startingTwiceKeepsASingleLoop`、`pollsPeriodicallyAndStopsForGood`，它们等主线程上 10 秒内至少轮询 3 次）。和上一条一样，单独跑三次都绿，等负载降下来重跑全量确认。 2026-12-14 晚又见到一回，当时负载 25 到 36：两条在 10 秒里一次读都没有（日志里读数记的是 0），`startingTwiceKeepsASingleLoop` 的 `maxConcurrent == 1` 跟着红，峰值是 0 不是 2，不是起了两条循环；负载 9.7 时整组重跑照样红，单独跑三遍绿。整组并跑本身就可能把它们挤成这样，先看日志里的读数，别当成回归去查轮询。2026-12-15 还见过一条同类的 `AnnouncerTests.anUnreadableAddressDoesNotAnnounceAgain`，原因是测试自己的竞态（读代码得出的推断，没有做对照）：`Announcer.start()` 先发启动那一轮，发完才读本机地址存进 `lastAddress`；替身记下请求在应答之前，负载高时测试抢在读地址之前改了地址。2026-12-17 用户决定把这条用例删了，没修。以后给 `Announcer` 写改地址的用例，要等启动那一轮完全结束再改。
- 机器负载很高时（2026-12-07 平均负载 46，10 核），全量并发跑 `stalledUploadIsClosedAfterTheIdleTimeout` 会超时失败，负载降下来就过，单独跑也是过的。碰到先看 `uptime`，重跑一次，别急着改代码。
- swift-testing 同一组里的用例默认并跑，`@MainActor` 的异步用例在挂起点互相插进来。更要紧的是 `NotificationCenter.default` 全进程共用的：谁往它上面发一条 `NSApplication.didBecomeActiveNotification`，同一进程里所有活着的 `AppModel` 都会收到，别的用例正挂着的状态就被改了。2026-12-10 实测了两回：在线状态那组为了验「回到前台读一次」发了这条通知，把角标用例正挂着的「!」擦掉；角标用例发的那条又让在线状态那边多读了一次 Tailscale，两条都红，单跑都绿。所以应用级的监听都挂在 `AppModel(paths:notifications:)` 注进来的通知中心上（回到前台读 Tailscale、回到前台擦角标），用例里 `AppModel(paths: …, notifications: NotificationCenter())` 各给一个，要验回到前台就往自己那一个上 `post`，带 `object: NSApplication.shared`。别往 `NotificationCenter.default` 上发任何东西，也别靠 `.serialized` 绕：它只管得住自己这一组。测试进程里造不出应用激活，所以只能自己发这条通知。
- swift-testing 的 `#expect`、`#require` 把表达式当不可变的参数传进宏，里面放会改 `var` 的调用（`struct` 的 `mutating` 方法）报「cannot use mutating member on immutable value」，里面再套一个会抛错的调用也报错。先 `let` 到一行里再断言。`waitUntil { [x = f()] in … }` 这种捕获列表在闭包建出来时只求一次值，之后一直是建出来那一刻的，等待条件要写进闭包体里。
- `Group` 里两个条件都不成立时它里面没有视图，挂在它后面的 `frame` 和 `task` 都不生效。需要固定尺寸或者要在出现时干活，用 `ZStack` 这类真正的容器。
- 测试目标可以依赖可执行目标 `RemoteSync` 并 `@testable import`，界面里 internal 的类型访问得到，`private` 的不行。
- 单测里要一台「没人听」的对端时端口写 1。不要写 57290，那上面可能正跑着用户真实的应用，测试会真的打过去。要一台「接了连接但一个字节都不读」的对端，用 `CancelSendTests` 里的 `SilentPeer`（裸套接字）。阻塞的 `accept` 和读放在 `Task.detached` 里，别挡住主线程，发送要先回到主线程才起得上。macOS 上 `SO_RCVTIMEO` 管不到 `accept`，要设 `O_NONBLOCK` 自己轮询；接下来的连接继承不阻塞，读以前要改回去。`PeerStore.upsert` 按地址合并，同一地址的假对端要并用它返回的那条。
- `NSHostingView` 离屏渲染：`bitmapImageRepForCachingDisplay(in:)`，先 `cacheDisplay(in:to:)`，再 `representation(using: .png, properties: [:])`。外观设 `hosting.appearance`，深色用 `.darkAqua`。布局要转一小会儿 `RunLoop` 才落得下来。
- 不上屏的窗口也能验响应链上的事。`NSWindow` 建好以后不调 `orderFront`、不 `makeKey`，它不会出现在屏幕上。给它一个 `NSHostingView`，等一轮布局让 SwiftUI 把输入框背后的 `NSTextField` 建出来（建出来之前设不了第一响应者），再 `window.makeFirstResponder(textField)`，第一响应者就成了它的文本视图。应用设 `setActivationPolicy(.prohibited)` 兜底。整个过程用 `CGWindowListCopyWindowInfo` 数本进程在屏上的窗口，应当是 0 个。这个环境里成不了关键窗口，输入法通道不工作，文本视图收到 `keyDown` 不会粘贴，这类事只能上真机。2026-12-09 实测。
- 要验「⌘V 先经过本地按键监听」，把事件交给 `NSApp.sendEvent`，监听器在它里面被调。直接调 `window.sendEvent`，或者 `postEvent` 之后用 `nextEvent` 取出来，都绕过了监听器。手工建的 `NSEvent` 填了 `windowNumber` 以后 `event.window` 取得到窗口。
- 不上屏的窗口里文本视图收不到 `keyDown`，没被监听接住的回车不会插入换行。所以「回车被吞掉以后不换行」在离屏下验不了，只能上真机；离屏验得到的是模型这一侧，发没发出去、草稿清没清。2026-12-10 实测。
- 组字状态在不上屏的窗口里造得出来：对第一响应者的 `NSTextView` 调 `setMarkedText(_:selectedRange:replacementRange:)`，`replacementRange` 传 `NSRange(location: NSNotFound, length: 0)`，之后 `hasMarkedText()` 为真。2026-12-10 实测。
- 一次性的探针要在测试进程里读剪贴板时，可以用 ObjC 运行时把 `NSPasteboard` 的 `generalPasteboard` 换成一块命名剪贴板：`class_getClassMethod` 加 `method_setImplementation`。换上去的块签名要写成 `(AnyClass, Selector) -> NSPasteboard`，写成没有参数的会段错误。常驻测试不要这么做，给读剪贴板的方法留一个 `board:` 参数，测试传命名剪贴板。一般剪贴板是用户的，自动化一律不写。
- 要测 `PeerClient` 的某个请求，用 `init(peer:ownToken:session:)` 的 `session` 参数换进一个 `protocolClasses` 是 `URLProtocol` 替身的会话，`URLSession.data(for:)` 认它，2026-12-10 实测。替身的状态是静态的，套件标 `.serialized`，用例之间不并行。`ScreenshotClientTests.swift` 里的 `StubURLProtocol` 是现成的。
- 锚在别的视图上的浮窗，离屏渲的是内容视图，读取不要放在它的 `.task` 里。2026-12-10 实测，`ScreenshotPopover` 在 `.task` 里读列表时，重开会把造好的缩略图清掉、`phase` 停在 loading。读取放在按钮的 action 里，内容视图只摆状态。
- 渲一块定宽的内容量像素，外面先垫白底再垫黑底，白区就是内容自己的范围，`Bitmap.extent(matching: isNotBlack)` 量得到它的宽。`Tests/RenderProbe/ScreenshotPopoverTests.swift` 里的 `Bitmap` 是现成的量尺，色块当缩略图，颜色当标记。
- `@MainActor` 的类不能在 `deinit` 里碰非 `Sendable` 的存储属性。要「对象没了就撤掉监听」，另建一个 `@unchecked Sendable` 的小类持有凭据，在它的 `deinit` 里 `MainActor.assumeIsolated { … }`，`AppModel.swift` 末尾的 `ObserverToken` 是现成的。
- `NSEvent.addLocalMonitorForEvents` 的回调里不能把 `NSEvent` 传出 `MainActor.assumeIsolated` 的闭包，它不是 `Sendable`。让闭包只回一个 `Bool`。
- `CGImageSourceCreateWithURL` 对内容不是图的文件不回 nil，要到 `CGImageSourceCreateThumbnailAtIndex` 才失败；文件不在才是在前一步失败。验「解不出来给空」时两种要各造一个，变异也要把两处的 `return nil` 分开改，只改前一处时「内容不是图」那条照样绿。2026-12-11 做变异时发现。写 JPEG 时把 `kCGImagePropertyOrientation` 放进 `CGImageDestinationAddImage` 的属性里，方向标记就写进了 EXIF，像素本身不转，拿它造竖拍的照片。
