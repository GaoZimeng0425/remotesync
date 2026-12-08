# AGENTS.md — Android 端工作规则

先读仓库根目录的 `AGENTS.md`。这里只写 Android 端特有的内容。

本机没有 Android Studio，全程用命令行。JDK 用 Homebrew 的 17，每个命令前都要带上 `JAVA_HOME`。

## 结构

```
app/build.gradle.kts             AGP 8.9.1、Kotlin 2.2.20，minSdk 29，targetSdk 35
gradle/libs.versions.toml        依赖版本都在这里
app/src/main/kotlin/dev/local/remotesync/
  RemoteSyncApp.kt               Application 与 Graph：进程级的装配，界面和前台服务共用一份
  MainActivity.kt                入口，启动前台服务，处理通知点进来的会话与系统分享进来的内容；ShareGuard 认出重建时重送来的同一份分享
  data/                          与网络无关的纯逻辑，JVM 单测都打这里
    Models.kt                    Message、Peer、LocalConfig、AddressInput、Ids
    WireProtocol.kt              线上 DTO 与 JSON 编解码
    ProtocolError.kt             错误码、发送失败的归因与给用户看的原因
    NetPolicy.kt                 Tailscale 网段准入与地址规范化
    Tokens.kt                    令牌生成与校验
    FileName.kt                  文件名净化，按字节截短保住扩展名
    Links.kt                     文字里的网址：认出的范围和点了打开的地址（SPEC §5.5），与 Mac 的 `Links.swift` 是同一套规则
    NameLookup.kt                域名换地址，发起配对时把对方的 IP 一起记进对端
    PeerRemoval.kt               移除一台设备：先删收到的文件，再删会话，最后删对端
    AppPaths.kt                  filesDir 下各个目录
    SettingsStore.kt             SharedPreferences 存设置
    PeerStore.kt                 peers.json
    SqliteMessageStore.kt        SQLite 消息库，实现 MessageArchive
    PairCode.kt                  配对二维码的解析与判定（SPEC §3.6）
  net/
    ReceiveServer.kt             Ktor CIO 接收服务端：请求头阶段准入与验令牌，请求体流式写临时文件
    Router.kt                    端点路由，与连接层无关，可以直接用构造的请求做单测
    Receiver.kt                  配对、收文字、收文件的业务逻辑；PairApprover
    PairingCoordinator.kt        挂起等用户点同意
    PeerClient.kt                HttpURLConnection 发送客户端，带上传进度；initiate 发起配对并把对端存下来
    Sender.kt                    把文字和文件变成排队中的消息并后台送出；purgeDeliveredCopies 清理已送达文件的副本
    QrDecode.kt                  相机亮度平面的旋转与 zxing 解码，纯 JVM 可测
  service/
    ReceiveService.kt            前台服务，只负责换来不被随时回收的待遇
    BootReceiver.kt              开机自启
    Notifications.kt             接收状态与新消息两条通知
  ui/
    AppViewModel.kt              界面的状态与动作，附件按会话分桶
    MainScreen.kt                导航、设备列表、确认框；宽度不小于 720dp 时双栏
    ChatPane.kt                  会话：气泡、文件卡片、输入区
    Common.kt                    标准件（SPEC §5.5）：页面壳、玻璃材质、头像、行卡、屏标题、按钮、输入框、确认框、提示框
    Theme.kt                     Palette 色板与玻璃的取值、Type 字阶、Metrics 间距与形状、固定深色的主题
    Clipboard.kt                 rememberTextCopier，把文字放进剪贴板
    ScanPairScreen.kt            扫码页：CameraX 取景与帧分析
    AddPeerScreen.kt、SettingsScreen.kt
app/src/test/kotlin/…            130 个 JVM 单测，平时跑 117 个。协议与准入那部分和 Mac 端是同一组用例，ShareIntentTest 是 Android 独有的
  ShareIntentTest.kt             Robolectric 验分享入口：清单解析、Intent 解析、share 落会话
  GraphStartTest.kt              Robolectric 验前台服务被重复拉起时不重投还在传的消息，走真实的 `Graph.start()`
  PeerRemovalTest.kt             移除设备的四种出错情形，与 Mac 端的 PeerRemovalTests 对应
  ui/UiBehaviorTest.kt           界面行为：打开会话落在最新一条、复制键的触达区、点网址交给系统打开
  ui/RemovePeerTest.kt           界面上移除设备的整条路：长按设备行、确认、弹出结果
  ui/RenderScreenTest.kt         界面截图 13 张，加了 -PrenderScreens=true 才渲染，平时跳过
  ui/TestGraph.kt                截图与行为用例共用的造数据，往接收状态、配对等待这类私有状态里写的入口
  ui/TimeTextTest.kt             时间文案
  ui/CleanCacheTest.kt           设置页「清理缓存」从按钮到结果文案的接线，用语义树断言
app/src/main/res/values/         主题与颜色，界面固定深色
app/src/main/res/xml/            文件共享路径、备份规则
```

相机用 CameraX 1.4.2，解码用 zxing core 3.5.3，毛玻璃用 Haze 1.6.10，版本都在 `libs.versions.toml`。Haze 取 1.6.10 是因为本机 Gradle 缓存里离线能用的是它，升到 2.x 要联网，`hazeChild` 在这一版已改名 `hazeEffect`。相机权限要运行时申请，清单里 `camera.any` 标成不必需，没有相机的设备也要能装。

## 命令

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
cd android
./gradlew :app:testDebugUnitTest     # 单测，共 130 个，平时跑 117 个；13 个按需截图的用例要加 -PrenderScreens=true 才跑
./gradlew :app:testDebugUnitTest --tests "*.RenderScreenTest" -PrenderScreens=true   # 界面渲成 PNG，在 app/build/outputs/roborazzi/
./gradlew :app:assembleDebug         # 产物 app/build/outputs/apk/debug/app-debug.apk
./gradlew :app:lintDebug             # 静态检查，报告在 app/build/reports/
```

改完 `data/`、`net/` 或界面，按顺序跑单测、打包、Lint，三个都过才算完。Lint 剩下的警告是有意保留的，见下面「Lint 的误报」。

`ShareIntentTest`、`CleanCacheTest`、`GraphStartTest`、`RemovePeerTest`、`UiBehaviorTest` 与 `RenderScreenTest` 用 Robolectric，读应用真实的合并清单，里面的 SQLite 消息库也在 JVM 上走了；其余纯逻辑单测不碰 `android.*` 的类。JVM 上验得出版式和行为，验不出观感和系统栏，界面还是要靠真机验。

## 真机验证

2026-12-04 在小米 Pad 9 Pro Max（HyperOS，横屏 3408×2272）上实测的结论。

```sh
ADB="$HOME/Library/Android/sdk/platform-tools/adb"
"$ADB" install -r app/build/outputs/apk/debug/app-debug.apk
"$ADB" shell am start -n dev.local.remotesync/.MainActivity
zsh android/scripts/verify-device.sh [adb 序列号]   # 接收端回归，应用要在前台，Mac 的 Tailscale 要开着
```

- `verify-device.sh` 一共 17 项。这台 Mac 已和平板配对时「未配对的来源发消息被拒」会跳过：Mac 带着令牌发来的消息是合法的，真发还会在平板上留一条。
- 装包会杀掉应用进程。分屏时它那一半会变空、桌面顶到最前，`am start` 会全屏新开一个任务。动手前先看前台是什么，别盖住正在用的应用：

  ```sh
  "$ADB" shell dumpsys activity activities | grep topResumedActivity
  ```

- 这台平板上 `uiautomator dump` 用不了，报 `UiAutomationService already registered`，是被别的应用的无障碍服务占着。验证优先用 adb 的文本输出，不要一张张读截图：
  - 当前是哪个界面：上面那条 `dumpsys`。系统选择框是 `com.android.intentresolver/.ChooserActivity`，授权框是 `com.android.permissioncontroller/.permission.ui.GrantPermissionsActivity`。
  - 相机有没有被应用打开和释放：`dumpsys media.camera`，看 `CONNECT`、`DISCONNECT` 和 `Active Camera Clients`。
  - 权限：`dumpsys package dev.local.remotesync | grep CAMERA`。直接授权用 `pm grant dev.local.remotesync android.permission.CAMERA`。
  - 崩溃：`logcat -d -b crash`。
- 只在新界面需要坐标时才截图：`adb exec-out screencap -p > 屏幕.png`，再用 `sips -Z 1400` 缩小。分屏时用户的应用在另一半，只裁应用那一半看：`sips -c 2272 1704 --cropOffset 0 1704`。1400 宽的图换算成物理坐标乘 2.434。
- 输入法是豆包拼音，`input text` 可以直接输入。

配对、文字、文件的验收步骤见 `README.zh-CN.md` 的「联调验收」。扫码要人把摄像头对准 Mac 的屏幕，adb 替代不了。

## 界面截图

不接真机时用 `ui/RenderScreenTest.kt` 看版式。Roborazzi 加 Robolectric 在 JVM 上把 Compose 界面渲成 PNG。2026-12-05 实测中文笔画正常，颜色与代码里的色值逐像素相等，一张渲染 30 到 110 毫秒。

```sh
./gradlew :app:testDebugUnitTest --tests "*.RenderScreenTest" -PrenderScreens=true
```

图在 `app/build/outputs/roborazzi/`。宽屏 1200×800dp 渲双栏的主界面、接收失败、没有设备、两个确认框、移除设备的提示框；窄屏 400×800dp 渲设备列表、会话页、添加设备页、扫码页（Robolectric 默认不给相机权限，渲的是被拒后的空态）；右栏 768dp 渲会话页与设置页。会话页覆盖收到的文字、发出的文字、文件、排队、发送中、发送失败。数据是 `ui/TestGraph.kt` 造的，Graph 落在 Robolectric 的临时目录里，不开网络服务。Haze 的真模糊在 Robolectric 里也渲得出来，顶栏和输入栏下面滚过的内容在图上是糊的。

`UiBehaviorTest` 平时也跑，钉的是截图看不出来的三件事：

- 消息跨了好几天、多到撑过一屏时，打开会话落在最新一条。日期分隔线在 `LazyColumn` 里也占一格，滚动的下标要用 `messages.itemCount()`，不能用 `messages.lastIndex`。2026-12-05 把下标改回 `lastIndex` 试过，用例会红。
- 复制键在版式上只占 16，点它左侧 10 的空隙也要能点到。Compose 的可点件自带 48 的最小触达区，只扩触达不占版式，所以 24 的小键不用另外加 `minimumInteractiveComponentSize()`，加了也是多余的。
- 文字里的网址点了交给系统打开，收到的文字包在选中区里也点得到。点哪里从真实的版式里取，`GetTextLayoutResult` 给出第几个字的外框。位置要在 `performTouchInput` 外面先算好，手势那一段里查不了版式。Robolectric 下 `startActivity` 记在 `Shadows.shadowOf(activity).nextStartedActivity` 里，没有浏览器也不抛异常，所以在 JVM 上验得到点了交给系统的地址。2026-12-08 加的。

这三条都要先等消息出现再操作。消息是异步从数据库里读出来的，界面空闲下来不等于消息已经到了，用 `compose.waitUntil(5_000) { compose.onAllNodesWithText(…).fetchSemanticsNodes().isNotEmpty() }` 等。2026-12-06 前两条偶发变红，排查了很久，原因见下面「Robolectric 下状态写在了后台线程」。

截图这边的坑：

- 不带 `-PrenderScreens=true` 时这 13 个用例跳过。
- `captureRoboImage` 的路径是相对测试进程的工作目录（模块目录）算的，写相对路径会掉进源码目录，所以写成 `build/outputs/roborazzi/…`。
- 不设 `roborazzi.test.record=true` 时 `captureRoboImage` 静默不落盘，测试照样绿。这个属性由 `-PrenderScreens=true` 在 `app/build.gradle.kts` 里带出来。
- Compose 测试规则要启动 `ComponentActivity`，Robolectric 的测试清单里没有它，`TestGraph.kt` 里手动注册了。
- 对话框开在自己的窗口里，截根节点截不到它，要 `compose.onNode(isDialog()).captureRoboImage(…)` 单独截。
- 系统栏不经过 Compose，图标是深是浅在截图里看不出来，只能上真机。
- Roborazzi 1.79.0 和 Robolectric 4.14.1 用的是本机 Gradle 缓存里已有的版本，平时加 `--offline` 跑。
- 源码没变时 Gradle 会把测试任务判成已是最新而不执行，结果文件还是上一轮的。统计通过数之前核对结果文件的时间，要强制重跑给任务加 `--rerun`。

## Robolectric 下状态写在了后台线程

Compose 测试规则给副作用用的是不切线程的测试调度器。`LaunchedEffect` 里收集的流只要中间切到 `Dispatchers.IO`（`SqliteMessageStore.messages` 就是），回来后会直接在 IO 线程上写 Compose 的状态，套 `repeatOnLifecycle` 也挡不住。2026-12-06 实测，同一个进程里重复打开会话，约 2% 的轮次这条写入正好落在 `LazyColumn` 的测量途中：测量前拿到空的条目表，测量中数据变成 6 条，于是崩在 `IndexOutOfBoundsException: Index 0, size 0`，栈是 `measureLazyList` 到 `MutableIntervalList.get`；另外还有一些轮次消息干脆没显示出来，用例超时。

真机上按机制推断不受影响，这一点没有上真机验过：副作用跑在 `AndroidUiDispatcher` 上，它总是排回界面线程。所以修在收集的地方，`ChatPaneContent` 给 `collectAsStateWithLifecycle` 传 `context = Dispatchers.Main.immediate`，写入就落回界面线程。以后界面再收会切到 IO 的流，也照这样传。排查这类问题时，`--rerun` 配合一个进程里重复几百轮的循环用例才看得出来，单跑十几次不一定撞上。

## 设计约束

- 接收端的准入和文件上传的令牌校验必须在读请求体之前做完（`ReceiveServer.serve`）。没过的请求一个字节都不能落盘，`UploadHardeningTest` 守着这条。
- 消息库的主键是 `(id, direction)`。只按 id 的话，对端拿本机发过的消息 ID 来撞会把收到的消息挤掉。
- 手填的对方地址先过 `AddressInput.problem`。`PeerClient` 遇到非法地址抛错，不崩溃。
- 界面挑进来的文件先拷到 `cacheDir/pending/`，发送时再挪进 `filesDir/outgoing/<消息ID>/`。副本送达后留着，设置页的「清理缓存」才删它。拷贝和清理共用 `Sender.outgoingLock`，不隔离的话拷到一半的目录在库里还没有消息，会被当成没有对应消息的目录删掉。
- 只有界面在前台时才弹配对确认框，否则回 `409 not_in_foreground`。
- 没发完的消息只在进程的第一次 `Graph.start()` 里重投。前台服务每被拉起一次都会调它，回到前台也算一次。每次都投的话，还在传的会被并发再传一份。对端按消息 ID 去重，界面上看不出来，只有对端被要求收下几次看得出来。`GraphStartTest` 守着这条。
- 发起配对走 `PeerClient.initiate`，不要调了 `PeerClient.pair` 再自己存。对方发来的消息按来源地址认对端，手填的是域名时要把它的 IP 一起记进 `Peer.addresses`，否则一律 401。地址由 `NameLookup.addresses` 解析，它会阻塞，整个函数在 `Dispatchers.IO` 上跑。解析不了就照旧只存域名，对方已经存下了这边。`EndToEndTest.pairingByHostnameStillRecognizesThePeerLater` 守着这条。
- 移除设备走 `PeerRemoval.remove`，在 `Dispatchers.IO` 上做，顺序是文件、会话、对端。文件删不掉不挡住移除，返回没删掉的目录。会话库或对端列表存不下来时抛错，对端还留在列表里，再移一次能接着做完。异常由 `AppViewModel.removePeer` 接住，翻成一句话存进 `removalNotice`，`MainScreen` 用 `NoticeDialog` 弹出来。Robolectric 只把主线程上没接住的异常打进错误输出，用例照样通过，所以这类崩溃只能靠断言提示文案来看有没有接住。`PeerRemovalTest` 和 `ui/RemovePeerTest` 守着这条。
- `ReceiveServer.serve()` 里每个提前返回的分支都要自己收请求体。引擎丢请求体没有上限，403 那条分支曾经漏了 `discardLeftovers`。构造函数的 `admits` 是准入的判词，默认就是 `NetPolicy.isAllowed`，单测把它换成一律拒绝，才走得到 403。403 有两条用例，一条盯超过上限的不能照收，一条盯没超的要收完并读到 403，两条互补。
- `NetPolicy` 的解析和 IPv6 压缩要和 Darwin 的 `inet_pton`、`inet_ntop` 一致，Mac 端用的就是它们。开头和结尾的零段都压成 `::`，全零是 `::`；内嵌的点分 IPv4 前面没有 `::` 也要认，IPv4 的前导零不限位数。改了它就拿一批地址两端对照一遍，2026-12-08 用 2270 条对照过：全写、压缩、内嵌点分、方括号、带 zone、前导零、写错的都要有。
- `Sender.sendFile` 的文件名单独传。挑进来的暂存文件在盘上叫 UUID，用 `local.name` 的话对方收到的就是一串 UUID。
- 打开收到的文件走 `Intent.createChooser`。按类型直接打开会落到系统配的默认应用，它不一定能打开 `content://` 地址。
- `QrDecode.decode` 对任何异常都返回 null。它跑在每一帧相机数据上，异常抛出去就是整个应用崩掉。
- 界面固定深色（SPEC §5.2）。色值只写在 `ui/Theme.kt` 的 `Palette`，字阶是同一个文件里的 `Type`，间距与形状在 `Metrics`，界面里直接取这三个，不写内联的色值、字号和圆角。新增 Activity 时系统栏要照 `MainActivity` 的写法固定浅色图标，不然系统是浅色外观时图标会变成深色。
- 新界面先组装 `ui/Common.kt` 的标准件（SPEC §5.1、§5.5）。标准件不够用就先补 SPEC 再补标准件，不在各个页面里另写同形态的东西。不用 `TopAppBar`、`OutlinedTextField`、`Button` 这些 Material 默认形态的组件。
- 按压反馈是 `Theme.kt` 里的均匀叠层，盖掉了 Material 自带的波纹。可点的圆角组件要先 `clip(shape)` 再 `background` 和 `clickable`，否则反馈是直角矩形盖在圆角上。
- 文字气泡右下角放着时间、状态和复制键。让位的那条宽度加在外层盒子的内边距上（`ChatPane.kt` 的 `BubbleText`），不能加在被 `SelectionContainer` 包住的文字上。加在文字上时，点复制键左边的空隙会落到选中容器，复制键的触达区被挡掉一半，`UiBehaviorTest` 会红。
- 文字里的网址两端用同一套认法（SPEC §5.5）。逻辑在 `data/Links.kt`，气泡在 `ChatPane.kt` 的 `linkable` 里拼 `LinkAnnotation`。改规则要连 Mac 的 `Links.swift` 和两端的 `LinksTest`、`LinksTests` 一起改。链接的颜色和按下的样式都写明是正文的字色加下划线，不交给默认样式；界面里没有彩色，靠下划线区分。打开的地址在 `Links` 里就把方案改成小写，系统按小写的找应用。
- 根布局只补左右的安全边距。上下由各页面自己处理：`ScreenHeader` 和 `ChatHeader` 自带状态栏留白，输入区带 `navigationBarsPadding()`。
- 页面用 `Common.kt` 的 `GlassScreen` 页面壳。光晕和内容画在同一层，是模糊的来源；顶栏、输入栏浮在上面，用 `Modifier.frosted(haze)` 取真模糊。光晕按整扇窗口定位，双栏的两栏各铺一层就能接上，没有内容的右栏也要铺，否则是黑的。整条通栏的顶栏不描高光，四边都描会像两道分割线；浮在内容上的胶囊才描，`frosted` 的 `highlight` 默认是关的。
- 气泡行里放气泡的盒子用 `Modifier.weight(4f)` 加 `contentAlignment` 区分左右，不要写成 `weight(4f, fill = false)`。那样自己发的气泡会变成左对齐，失败提示飘在气泡右外侧。2026-12-06 核对截图时发现并改掉。
- 确认框开在自己的窗口里，背后没有模糊可借，底要够实（`Palette.glassDialog`，黑 90%）。底太透时后面的浅色气泡会透上来，和正文叠在一起。
- 高光边（`Palette.glassHighlight`）是自上而下由亮转暗的描边。不要用斜向渐变，很宽的输入框顶边会两头亮、中间暗。
- 页面切换不加转场，`MainScreen.kt` 里的 `NavHostSnap` 把四个转场都关了。列表跟随新消息用 `scrollToItem`，不用 `animateScrollToItem`。
- 扫到的码经导航参数传到添加页。路由会被当成 URL 解析，中文要先 `Uri.encode`。
- `setIntent` 换掉的 Intent 不保证跟着 Activity 重建回来。进程被杀后从最近任务恢复时，系统送来的是最初那份分享 Intent。所以处理过的分享由 `ShareGuard` 记下指纹并随实例状态保存，重建时同一份不再加。

## Ktor 3.2.4 的坑

缓存里是 Ktor 3.2.4，它这一版换了底层，网上多数示例对不上。照下面写，不要凭记忆改。源码可以从 Maven Central 下 `-sources.jar` 对照。

- 顶层的 `embeddedServer(...)` 被隐藏弃用了。直接构造 `EmbeddedServer(serverConfig { module { … } }, CIO) { connectors += EngineConnectorBuilder()… }`。
- `Application` 自己就是流水线，拦截写 `intercept(ApplicationCallPipeline.Call) { call.serve() }`。`module` 的 lambda 是挂起函数。
- 取对方地址用 `request.local.remoteAddress`。`request.origin` 要先装插件。
- 实际监听的端口在 `server.engine.resolvedConnectors().first().port`，传 0 时由系统分配。
- 引擎在每个请求处理完后会无条件把没读完的请求体读完丢弃，没有上限。要设上限得在处理函数里自己读、超过就 `cancel()` 请求体通道。
- 处理函数没有回响应时，引擎会补一个 404。该回什么要自己回。
- 取消请求体通道叫不醒一个正卡在等套接字的流水线。停发的上传要等 `connectionIdleTimeoutSeconds` 到点才真正断开。
- 读通道用 `readBuffer(上限)`，读到末尾返回空块；再看 `closedCause` 分辨正常收完还是对方断了。

## 其余的坑

- JDK 的 `HttpURLConnection` 在流式请求里收到 401 时不给读响应体，直接抛 `HttpRetryException`。`PeerClient.exchange` 把它翻译成 `unauthorized`。
- kotlinx 序列化对「构造时没显式传值」的属性按默认值跳过不写。`createdAt` 的默认值是当前时间，不打开 `encodeDefaults` 它永远不落盘。`PeerStore` 与 `Wire` 都打开了。
- Compose 的 `Text` 第二个位置参数是 `modifier`，文字样式必须写 `style =`。
- Android 11 起没有声明 `<queries>` 时 `resolveActivity` 一律返回 null，判断「有没有应用能打开」要直接 `startActivity` 再捕获 `ActivityNotFoundException`。
- `Icons.Outlined.Draft` 与 `RoundedRectangleShape` 都不存在。通用文件图标用 `Icons.AutoMirrored.Outlined.InsertDriveFile`，不带 `AutoMirrored` 的那个已弃用。
- 编译输出里报错行很长，看的时候用 `grep '^e: '` 只取错误行。
- zsh 不给未加引号的 `${VAR:+-s "$VAR"}` 分词，两个参数会连成一个。带序列号的 adb 调用要分开写，见 `scripts/verify-device.sh` 里的 `host_adb`。
- 对方带着没读完的数据关连接时，内核发的是 RST，这边读到的不是流结束而是 `Connection reset`。`UploadHardeningTest` 里把两者都当成对方断开。
- 往剪贴板写文字用 `ui/Clipboard.kt` 里的 `rememberTextCopier()`，别处不要再碰剪贴板接口。底下是 `LocalClipboard` 的 `setClipEntry`，挂起函数，`ClipData` 还要先过 `toClipEntry()`。`LocalClipboardManager` 在 Compose 1.9 起已弃用。
- Lint 的报告任务有缓存：`lintReportDebug` UP-TO-DATE 时 `lint-results-debug.txt` 还是上一次的。拿警告数当基线之前，先确认报告真的是这次生成的。
- Robolectric 下 `contentResolver.openInputStream` 对 `file://` 能真读文件，`query` 对 `file://` 返回 null，所以 `copyIntoPending` 会退回用 `lastPathSegment` 当文件名。`addAttachments` 的收尾回主线程，测试里要用 `Shadows.shadowOf(Looper.getMainLooper()).idle()` 加轮询等。

## Lint 的误报

- `ObsoleteSdkInt` 说 `mipmap-anydpi-v26` 的版本限定多余。照它改 AAPT 会打不出包：自适应图标只能放在带版本限定的目录里。
- `BatteryLife` 是 Play 商店的政策提醒。这是不进商店的个人工具，申请忽略电池优化正是它要做的事。
