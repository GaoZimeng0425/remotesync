# AGENTS.md — Android 端工作规则

先读仓库根目录的 `AGENTS.md`。这里只写 Android 端特有的内容。

本机没有 Android Studio，全程用命令行。JDK 用 Homebrew 的 17，每个命令前都要带上 `JAVA_HOME`。

## 结构

```
app/build.gradle.kts             AGP 8.9.1、Kotlin 2.2.20，minSdk 29，targetSdk 35
gradle/libs.versions.toml        依赖版本都在这里
app/src/main/kotlin/dev/local/remotesync/
  RemoteSyncApp.kt               Application 与 Graph：进程级的装配，界面和前台服务共用一份
  MainActivity.kt                入口，启动前台服务，处理通知点进来的会话与系统分享进来的内容；ShareGuard 认出重建时重送来的同一份分享；通知上「打开」带来的消息也在这里接，处理过的记下来，界面重建不再打开一次
  data/                          与网络无关的纯逻辑，JVM 单测都打这里
    Models.kt                    Message、Peer、LocalConfig、AddressInput、Ids、MessageAction
    WireProtocol.kt              线上 DTO；Wire 只是业务这边对连接层 JSON 编解码的叫法
    ProtocolError.kt             错误码、发送失败的归因与给用户看的原因；protocolRejections 是交给连接层的五种内置拒绝
    NetworkLink.kt               链路接口 NetworkLink（这台设备在当前这种网上的情况：叫法、连没连上、自己的地址、设置页和添加页的两句提示）和两种网 TailscaleLink、FeilianLink；ConnectionMode.link 按连接方式挑一种，ConnectionMode.network 按连接方式挑一种准入的网（不放行时回的那句话也在这里给），和 Mac 的 NetworkLink.swift 同名同义
    ConnectionMode.kt            连接方式（Tailscale、飞连）：设置里的原始值、还原的缺省规则
    Admission.kt                 准入接口 Admission（谁能连进来；不放行时回的拒绝由实现它的网带着，类型是 net 包的 Rejection）和两种网络 TailscaleNetwork、FeilianNetwork，只管各自的网段，回什么从构造参数传进来；加一种网只加一个类型，再在 NetworkLink 的 ConnectionMode.network 里登记，和 Mac 的 Admission.swift 同名同义
    NetPolicy.kt                 地址解析与规范化、私网 IPv4 和 Tailscale 网段的判断（isTailscale、isPrivate，准入只是把它们套上回环）
    LinkAddresses.kt             本机网卡按方式归类：隧道的私网地址、局域网的私网地址（先取默认网络那张网卡，`read(context)` 从 ConnectivityManager 拿，读不到按传入顺序）、有没有私网、Tailscale 网段；InterfaceAddress 是纯函数的输入
    Tokens.kt                    令牌生成与校验
    FileName.kt                  文件名净化，按字节截短保住扩展名
    Links.kt                     文字里的网址：认出的范围和点了打开的地址（SPEC §5.5），与 Mac 的 `Links.swift` 是同一套规则
    NameLookup.kt                域名换地址，发起配对时把对方的 IP 一起记进对端
    PeerAlias.kt                 设备改名的规则：别名去首尾空白，显示用的名字有别名用它（SPEC §4.1、§5.5），与 Mac 的 `PeerAlias.swift` 是同一套规则、同一组用例
    PeerRemoval.kt               移除一台设备：删文件、删会话、最后删对端，前两步走 MessageRemoval
    MessageRemoval.kt            删掉一组消息和它们带着的文件，删一条、清空会话、移除设备共用
    FileExport.kt                把收到的文件原样写到应用外面，写坏了就撤掉写了一半的
    AppPaths.kt                  filesDir 下各个目录
    SettingsStore.kt             SharedPreferences 存设置，连接方式也在里面
    PeerStore.kt                 peers.json；`rename(id, alias)` 改本机的别名，先写盘再改内存；`upsert` 合并到已有那一条时保留别名；`identify(fromToken, remoteAddress)` 按 X-RemoteSync-From 再按来源地址认对端（SPEC §3.1），认出就 `reattach` 把地址挪成这次的来源
    SqliteMessageStore.kt        SQLite 消息库，实现 MessageArchive
    PairCode.kt                  配对二维码的解析与判定（SPEC §3.6）
    TransferTracker.kt           传输速度和剩余时间：样本窗口算速度、什么时候值得上报、那一行的文字（SPEC §5.5），与 Mac 的 TransferTracker.swift 是同一套规则
    Screenshots.kt               取截图的纯逻辑（SPEC §3.4）：ScreenshotSource、编号的认法、两个截图目录的查询条件、缩略图的采样倍数
    SendKey.kt                   回车这一下是不是发送、是不是由应用换行（SPEC §5.5「发送键」），与 Mac 的 SendKey.swift 是同一套规则
    SourceModifiedTime.kt       一个地址上的内容最后是什么时候改的：file 地址问文件，文档提供方给毫秒，媒体库给秒，查不到是 0
  media/
    MediaStoreScreenshots.kt     媒体库里的截图：列表、缩略图、原图，按编号找也只在这两个目录里；PhotoPermission 判读照片的权限
  net/
    Http.kt                       JSON 编解码、错误信封 ErrorResponse、拒绝的接口 Rejection、Rejections（连接层自己会回的五种拒绝，由业务给）、Request、Remote、Response
    ReceiveServer.kt             Ktor CIO 接收服务端：请求头阶段准入与验令牌，请求体流式写临时文件并按 Content-Length 核对字节数；监听的端口、上传目录和 `admission`（本机此刻的网，`Admission`，必填）都从构造参数进来，准入问它，连接层的文件不认识设置和数据目录；请求体怎么收看路由表的 `shape`
    RouteTable.kt                连接层的路由表：业务登记端点，准入、令牌、分派、把拒绝翻成响应都做一次；`shape` 告诉服务器请求体怎么收；路径模板里 `{id}` 顶一段，取出来的值按名字给处理器；收着业务给的 Rejections，自己回的 404、401、413、400、500 从那里取
    Endpoint.kt                  RemoteSync 的端点：方法、路径、要不要令牌、请求体形状，每个端点只写一次，接收端拿它登记、发送端拿它拼路径
    Receiver.kt                  配对、收文字、收文件、取截图的业务逻辑；`routes` 把七个端点登记进路由表，令牌和准入由路由表验，解码也在这里；到了端点函数再 `identify` 认对端（SPEC §3.1）；PairApprover
    PairingCoordinator.kt        挂起等用户点同意
    HTTPClient.kt                 通用的 HTTP 客户端（HttpURLConnection），连接层，搬得走：对方的地址和每个请求都带的头从构造参数进来，发 JSON、收发原始字节、带进度和取消的上传（取消的把手是 `UploadHandle`，和 Mac 的同名同形）；只认错误信封，2xx 以外抛 HTTPClient.Rejected；主机名合不合法它判不了（JDK 拼 URL 时带空格的主机名也照拼），那一关在 PeerClient
    PeerClient.kt                 对端 RemoteSync 的端点（SPEC §3.2）：每个端点的消息，和把连接层的拒绝、连不上翻成 SendFailure，解不开内容照原样抛；sendFile 收一个 `UploadHandle`；带 `ownToken` 构造，请求带 X-RemoteSync-From，`pair` 不带；initiate 发起配对并把对端存下来
    Sender.kt                    把文字和文件变成排队中的消息并后台送出；`ownToken` 和 `link`（本机此刻的链路，必填，哪种网由 Graph 挑）都可注入，单测里一律传定死的值；PeerClient 每次新建（它不持有连接），X-RemoteSync-From 带的总是当前令牌；purgeDeliveredCopies 清理已送达文件的副本；cancelSend 取消还在路上的文件（SPEC §4.3）
    Announcer.kt                 打招呼（SPEC §4.3）：对每台对端发一次 GET /v1/info，5 秒超时，失败一律忽略；一轮里各对端并行，一轮最多 5 秒多一点
    QrDecode.kt                  相机亮度平面的旋转与 zxing 解码，纯 JVM 可测
  service/
    ReceiveService.kt            前台服务，只负责换来不被随时回收的待遇；打招呼只由默认网络回调触发：注册时系统立刻对当前默认网络补发一次 onAvailable（这就是服务起来那一轮），之后默认网络变了再各发一轮，销毁时注销；Robolectric 的 shadow 不会补发这一下，服务层的打招呼在 JVM 上验不到
    BootReceiver.kt              开机自启
    Notifications.kt             接收状态与新消息两条通知；新消息通知带一个按钮（SPEC §4.3），文字是「复制」，文件是「打开」
    NotificationActions.kt       新消息通知上「复制」的接收器：读库、写剪贴板、收掉通知，不启动界面
  ui/
    AppViewModel.kt              界面的状态与动作，附件按会话分桶，草稿按会话各留各的；删消息、清空会话、取消发送和没做干净时的那句提示；截图、回车发送和连接方式的开关；`networkLink` 是此刻的链路，做成了 StateFlow，连接方式一换它就换，设置页和添加页的本机地址、提示都问它；`links` 可注入，单测里传定死的
    MainScreen.kt                导航、设备列表（长按设备行出清单）、确认框与提示框、改名的输入框；宽度不小于 720dp 时双栏
    ChatPane.kt                  会话：气泡、文件卡片、输入区（接粘贴进来的图和文件，接硬件键盘的回车），通知「打开」带来的消息在这里走和点气泡同一条路，回形针点开出挑来源的清单，长按一条消息出操作清单；发送中的文件气泡是文件名、进度条、状态文字三行；文件还在的图片气泡左边是缩略图、点一下看大图，别的文件点一下交给系统；待发送的附件条里，图片那一格的左边是小缩略图（`AttachmentThumb`），别的文件还是回形针
    ExportTargets.kt             写到应用外面的两个位置的接法：系统保存框选的地方、相册里新建的一行
    Common.kt                    标准件（SPEC §5.5）：页面壳、玻璃材质、头像、行卡、屏标题、按钮、输入框、确认框、带输入框的提示框、操作清单、提示框、开关行、二选一行 `ChoiceRow`（每颗胶囊自己是一个单选项，contentDescription 带着这一行的标题和选项的名字，读屏聚焦胶囊时念出来；整行只有标题和说明，不可点）、看大图层 `ImageViewerDialog`（解码函数 `decodeSampled` 和它用的调度器 `LocalDecodeDispatcher` 也在这里，`decodeSampled` 用 `ImageDecoder`，按照片自带的方向转正；气泡里的缩略图和待发送附件条里的小缩略图都用它）
    Theme.kt                     Palette 色板与玻璃的取值、Type 字阶、Metrics 间距与形状、固定深色的主题
    Clipboard.kt                 rememberTextCopier，把文字放进剪贴板
    ScanPairScreen.kt            扫码页：CameraX 取景与帧分析
    AddPeerScreen.kt、SettingsScreen.kt   设置页里有「连接」组（连接方式的二选一行，选了立刻生效）、「本机地址」（跟着链路走，没有可用地址时链路说该干什么）、截图的开关（拨到开时申请读照片的权限）和「回车发送」的开关
app/src/test/kotlin/…            458 个 JVM 单测，平时跑 436 个。协议与准入那部分和 Mac 端是同一组用例，ShareIntentTest 是 Android 独有的
  ShareIntentTest.kt             Robolectric 验分享入口：清单解析、Intent 解析、share 落会话
  GraphStartTest.kt              Robolectric 验前台服务被重复拉起时不重投还在传的消息，走真实的 `Graph.start()`；服务被停掉再拉起来（`START_STICKY`，意图是空的）重新开始听
  PeerRemovalTest.kt             移除设备的整条路：删干净、文件删不掉不挡住、发出的文件副本也删、会话或对端存不下来时停住
  MessageRemovalTest.kt          删一组消息和它们的文件：收到的和自己发的都删目录，文字只删记录，文件删不掉时照删记录，记录存不下来时抛错
  MessageActionTest.kt           哪些消息有哪几个操作，和 Mac 的 MessageActionTests 是同一组用例
  PeerAliasTest.kt              设备改名的规则和别名的落盘，和 Mac 的 `PeerAliasTests` 是同一组用例
  ui/UiBehaviorTest.kt           界面行为：打开会话落在最新一条、复制键的触达区、点网址交给系统打开、发文件时保持亮屏
  FileExportTest.kt              把文件写到应用外面的那一步：原样写、写坏了撤掉、收尾出错、位置打不开
  FailureTextTest.kt             连接没走通时说什么：只说能确切知道的，其余照旧；Tailscale 方式的每一句和从前逐字一样，飞连方式的另有一组
  LinkAddressesTest.kt           本机网卡按方式归类（LinkAddressesTest）和连接方式原始值的还原（ConnectionModeTest），和 Mac 端是同一组用例
  AnnouncerTest.kt               打招呼：每台对端各发一次 /v1/info，一台连不上不影响别的，也不抛
  SettingsStoreTest.kt           设置存进 Robolectric 的真实 SharedPreferences，写完读一遍确认落盘；连接方式的缺省与还原在这里验
  ui/FileActionsTest.kt         收到的文件长按出来的操作清单：打开、分享、另存、存进相册，各走一遍；安装包点了直接交给系统安装器；自己发的文件清单里只有删除
  CancelSendTest.kt            回环上取消还在路上的文件：排队中、传到一半、赶在连上以前、对方不读、记录存不下来，和 Mac 的 CancelSendTests 是同一组情形
  UploadHardeningTest.kt       接收端的加固：被拒的上传不落盘，断掉、卡住、只关写端的上传不留临时文件，和 Mac 的 UploadHardeningTests 对应
  ui/DeleteMessageTest.kt       长按消息删一条、长按设备行清空会话、点取消发送，从操作走到库和文件的结果；没删干净的提示框从主界面弹出
  TransferTrackerTest.kt         传输速度和剩余时间的算法，和 Mac 的 TransferTrackerTests 是同一组用例
  TransferTextTest.kt            速度和剩余时间的写法，和 Mac 的 TransferTextTests 是同一组用例
  ui/TransferLineTest.kt         发送中的文件气泡那一行：文字完整、时间戳不折行、格子宽度不随内容变，宽屏窄屏各量一遍
  ui/AttachSourceTest.kt      点回形针出来的清单：照片选择器、文档选择器、取消、选出的图进待发送、没有照片选择器时的退路
  ui/PasteIntoChatTest.kt     输入框里粘贴和键盘送来的图进待发送、文字照旧进输入框；换写法后的回归：发送后清空、只有空白不可发、分享并入
  ui/RemovePeerTest.kt           界面上移除设备的整条路：长按设备行、确认、弹出结果
  ui/RenamePeerTest.kt          界面上改名的整条路：长按设备行、输入、别名落盘、存不下来时的提示、改名以后设备行、确认框、会话头和通知都显示别名
  ui/ImageViewerTest.kt        点图片气泡看大图：收到的和自己发的都开、点一下和返回键关、不是图片和文件不在的照旧、坏图自己关、界面重建后还开着、铺满屏宽、点的标签
  ui/DecodeSampledTest.kt      解码图片的那一个函数：八种方向标记各转各的、没有标记的照原样、采样和它的边界、解不出来的几种都给空
  ui/PendingThumbnailTest.kt    待发送附件条里的缩略图：图片那一格是 16dp 圆角缩略图、这一格还是 28dp 高、别的文件和名字是 png 内容不是图的还是回形针、移除键照旧
  ui/RenderScreenTest.kt         界面截图 22 张，加了 -PrenderScreens=true 才渲染，平时跳过
  ui/TestGraph.kt                截图与行为用例共用的造数据，往接收状态、配对等待这类私有状态里写的入口，`PhotoStore` 是能真读字节的假相册；`RecreatingActivity` 是自己挂内容的测试宿主，`showSurvivingRecreation` 配它用，验界面重建以后状态还在
  ui/TimeTextTest.kt             时间文案
  ui/CleanCacheTest.kt           设置页「清理缓存」从按钮到结果文案的接线，用语义树断言
  ScreenshotCodingTest.kt        截图三个线上类型的编解码，和 Mac 的 ScreenshotCodingTests 是同一组字面量
  ScreenshotThumbnailTest.kt     缩略图的采样倍数、编号的认法、SettingsStore 的截图开关
  ScreenshotRoutesTest.kt        截图三个端点打接收端的路由表：鉴权、认对端、开关、路径形状、分支
  MediaStoreScreenshotsTest.kt   媒体库里的截图：两个目录、排序、二十条、拍摄时间、缩略图、按编号找只在截图目录里；FakeMediaStore.kt 是假媒体库
  ScreenshotWiringTest.kt        Graph 的装配：开关和权限都齐了才可用，取回把原图发成一条文件消息，拷不出来回找不到
  ui/ScreenshotSettingTest.kt    设置页的截图开关：申请权限、批、拒、权限被收走、被拒的提示什么时候出现和消失
  SendKeyTest.kt                 回车发不发送、是不是由应用换行，和 Mac 的 SendKeyTests 是同一组用例；SettingsStore 的回车发送开关
  FileMetaModifiedAtTest.kt    文件的修改时间在线上的编解码，和 Mac 的 `FileMetaModifiedAtTests` 是同一组字面量
  SourceModifiedTimeTest.kt    按地址查修改时间：file 地址、两种列、单位、查不到的各种情形
  ui/PendingModifiedTimeTest.kt  把地址拷成暂存文件时带着原来的修改时间
  NotificationActionsTest.kt    新消息通知上哪一个按钮：文字是复制，文件是打开
  ui/NoticeButtonTest.kt        通知按钮从通知一路验到剪贴板和界面（双栏）：复制全文、消息删了、编号撞上、打开文件、文件不在了、界面重建不再打开一次
  ui/NoticeButtonNarrowTest.kt  单栏下从通知的「打开」进会话，退出再进来不再弹打开方式
  ui/EnterToSendTest.kt          回车发送从按键到入库：硬件回车、Ctrl 和 ⌘ 加回车、Shift 加回车换行、小键盘的 Enter、组字中、软键盘的发送动作、只有空白、只有附件；草稿各留各的、移除设备清草稿、设置页的开关
  ui/ConnectionModeTest.kt       连接方式的设置页：选飞连以后库里是 Feilian、本机地址列 advertised 的地址、没有可用地址时的那句话、ChoiceRow 每颗胶囊自己是单选项（念标题加选项名）、整行不可点、选中的有描边
app/src/main/res/values/         主题与颜色，界面固定深色
app/src/main/res/xml/            文件共享路径、备份规则
```

相机用 CameraX 1.4.2，解码用 zxing core 3.5.3，毛玻璃用 Haze 1.6.10，版本都在 `libs.versions.toml`。Haze 取 1.6.10 是因为本机 Gradle 缓存里离线能用的是它，升到 2.x 要联网，`hazeChild` 在这一版已改名 `hazeEffect`。相机权限要运行时申请，清单里 `camera.any` 标成不必需，没有相机的设备也要能装。

## 命令

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
cd android
./gradlew :app:testDebugUnitTest     # 单测，共 458 个，平时跑 436 个；22 个按需截图的用例要加 -PrenderScreens=true 才跑
./gradlew :app:testDebugUnitTest --tests "*.RenderScreenTest" -PrenderScreens=true   # 界面渲成 PNG，在 app/build/outputs/roborazzi/
./gradlew :app:testDebugUnitTest --tests "*.AddressInputTest"   # 定点跑按类名选，不按文件名：PureLogicTest.kt 里是 WireProtocolTest、NetPolicyTest、TokensTest、FileNameTest、AddressInputTest、LinksTest、NameLookupTest 七个类，RouterTest.kt 里还有 PairingCoordinatorTest 和 PeerStoreTest；类名选错了不报错，只是没跑，跑完核对结果文件的个数
./gradlew :app:assembleDebug         # 产物 app/build/outputs/apk/debug/app-debug.apk
./gradlew :app:lintDebug             # 静态检查，报告在 app/build/reports/
```

改完 `data/`、`net/` 或界面，按顺序跑单测、打包、Lint，三个都过才算完。Lint 剩下的警告是有意保留的，见下面「Lint 的误报」。

`ShareIntentTest`、`CleanCacheTest`、`GraphStartTest`、`RemovePeerTest`、`UiBehaviorTest`、`FileActionsTest`、`AttachSourceTest`、`PasteIntoChatTest`、`DeleteMessageTest`、`TransferLineTest`、`MediaStoreScreenshotsTest`、`ScreenshotWiringTest`、`ScreenshotSettingTest`、`EnterToSendTest`、`NoticeButtonTest`、`NoticeButtonNarrowTest` 与 `RenderScreenTest` 用 Robolectric，读应用真实的合并清单，里面的 SQLite 消息库也在 JVM 上走了；其余纯逻辑单测不碰 `android.*` 的类。JVM 上验得出版式和行为，验不出观感和系统栏，界面还是要靠真机验。

## 真机验证

2026-12-04 在小米 Pad 9 Pro Max（HyperOS，横屏 3408×2272）上实测的结论。

```sh
ADB="$HOME/Library/Android/sdk/platform-tools/adb"
"$ADB" install -r app/build/outputs/apk/debug/app-debug.apk
"$ADB" shell am start -n dev.local.remotesync/.MainActivity
zsh android/scripts/verify-device.sh [adb 序列号]   # 接收端回归，应用要在前台，Mac 的 Tailscale 要开着
```

- `verify-device.sh` 一共 17 项。这台 Mac 已和平板配对时「未配对的来源发消息被拒」会跳过：Mac 带着令牌发来的消息是合法的，真发还会在平板上留一条。平板上一台对端都没有时，「带令牌的本机信息」「信息接口的内容类型」「被拒之后仍能读信息」三项也跳过（`/v1/info` 要认对端），这时剩下的 14 项全过就说明接收端正常。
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

图在 `app/build/outputs/roborazzi/`。宽屏 1200×800dp 渲双栏的主界面、接收失败、没有设备、两个确认框（移除设备、清空会话）、移除设备的提示框、删除消息的提示框、长按设备行出的清单、收到的文件的操作清单（最后一行是「删除」）、文字消息的操作清单、回形针点开的添加清单；窄屏 400×800dp 渲设备列表、会话页、添加设备页、扫码页（Robolectric 默认不给相机权限，渲的是被拒后的空态）；右栏 768dp 渲会话页与设置页。会话页覆盖收到的文字、发出的文字、文件、排队、发送中、发送失败。数据是 `ui/TestGraph.kt` 造的，Graph 落在 Robolectric 的临时目录里，不开网络服务。Haze 的真模糊在 Robolectric 里也渲得出来，顶栏和输入栏下面滚过的内容在图上是糊的。

`UiBehaviorTest` 平时也跑，钉的是截图看不出来的五件事：

- 消息跨了好几天、多到撑过一屏时，打开会话落在最新一条。日期分隔线在 `LazyColumn` 里也占一格，滚动的下标要用 `messages.itemCount()`，不能用 `messages.lastIndex`。2026-12-05 把下标改回 `lastIndex` 试过，用例会红。
- 复制键在版式上只占 16，点它左侧 10 的空隙也要能点到。Compose 的可点件自带 48 的最小触达区，只扩触达不占版式，所以 24 的小键不用另外加 `minimumInteractiveComponentSize()`，加了也是多余的。
- 发文件时视图保持亮屏（`View.keepScreenOn`）。判据有两条，进度表里有文件，或者本会话里有「发送中」的文件。进度要传到 1% 才报上来，慢链路上这一段不短，只看进度表的话刚点发送的那段时间会漏掉。传完、失败或者离开会话都要放开，`onDispose` 里也清一次。验的时候读 `LocalView.current` 的 `keepScreenOn`；改了消息状态以后界面要回主线程才更新，等的时候先 `idle()` 主线程。
- 文字里的网址点了交给系统打开，收到的文字也点得到。点哪里从真实的版式里取，`GetTextLayoutResult` 给出第几个字的外框。位置要在 `performTouchInput` 外面先算好，手势那一段里查不了版式。Robolectric 下 `startActivity` 记在 `Shadows.shadowOf(activity).nextStartedActivity` 里，没有浏览器也不抛异常，所以在 JVM 上验得到点了交给系统的地址。2026-12-08 加的。

这几条里要看到消息的，都得先等消息出现再操作。消息是异步从数据库里读出来的，界面空闲下来不等于消息已经到了，用 `compose.waitUntil(5_000) { compose.onAllNodesWithText(…).fetchSemanticsNodes().isNotEmpty() }` 等。2026-12-06 前两条偶发变红，排查了很久，原因见下面「Robolectric 下状态写在了后台线程」。

截图这边的坑：

- 不带 `-PrenderScreens=true` 时这 22 个用例跳过。
- `captureRoboImage` 的路径是相对测试进程的工作目录（模块目录）算的，写相对路径会掉进源码目录，所以写成 `build/outputs/roborazzi/…`。
- 不设 `roborazzi.test.record=true` 时 `captureRoboImage` 静默不落盘，测试照样绿。这个属性由 `-PrenderScreens=true` 在 `app/build.gradle.kts` 里带出来。
- Compose 测试规则要启动 `ComponentActivity`，Robolectric 的测试清单里没有它，`TestGraph.kt` 里手动注册了。
- 对话框开在自己的窗口里，截根节点截不到它，要 `compose.onNode(isDialog()).captureRoboImage(…)` 单独截。
- 系统栏不经过 Compose，图标是深是浅在截图里看不出来，只能上真机。
- Roborazzi 1.79.0 和 Robolectric 4.14.1 用的是本机 Gradle 缓存里已有的版本，平时加 `--offline` 跑。
- 源码没变时 Gradle 会把测试任务判成已是最新而不执行，结果文件还是上一轮的。统计通过数之前核对结果文件的时间，要强制重跑给任务加 `--rerun`。
- `--rerun` 只重跑测试任务，管不到编译。2026-12-09 出现过一次：源文件改了，`compileDebugUnitTestKotlin` 却被判成 `UP-TO-DATE`，测试任务照样重跑，于是结果文件是新的、里面的用例是旧的，而那次新加的用例其实编译不过。之后换四种条件重试都没能复现，原因没查清。所以每次跑完核对三样，别只看结果文件。构建输出里有 `BUILD SUCCESSFUL`。改过源文件的那一次，输出里 `:app:compileDebugKotlin` 和 `:app:compileDebugUnitTestKotlin` 两行后面不是 `UP-TO-DATE`。`app/build/tmp/kotlin-classes/debugUnitTest/` 里的 `.class` 比源文件新。编译失败时旧 `.class` 被删掉而旧的结果 XML 还在，只看结果文件会以为全绿。

## Robolectric 下状态写在了后台线程

Compose 测试规则给副作用用的是不切线程的测试调度器。`LaunchedEffect` 里收集的流只要中间切到 `Dispatchers.IO`（`SqliteMessageStore.messages` 就是），回来后会直接在 IO 线程上写 Compose 的状态，套 `repeatOnLifecycle` 也挡不住。2026-12-06 实测，同一个进程里重复打开会话，约 2% 的轮次这条写入正好落在 `LazyColumn` 的测量途中：测量前拿到空的条目表，测量中数据变成 6 条，于是崩在 `IndexOutOfBoundsException: Index 0, size 0`，栈是 `measureLazyList` 到 `MutableIntervalList.get`；另外还有一些轮次消息干脆没显示出来，用例超时。

真机上按机制推断不受影响，这一点没有上真机验过：副作用跑在 `AndroidUiDispatcher` 上，它总是排回界面线程。所以修在收集的地方，`ChatPaneContent` 给 `collectAsStateWithLifecycle` 传 `context = Dispatchers.Main.immediate`，写入就落回界面线程。以后界面再收会切到 IO 的流，也照这样传。`LaunchedEffect` 里直接写 `withContext(Dispatchers.IO) { … }` 回来再改 Compose 状态是同一个毛病：`Common.kt` 的 `ImageViewerDialog` 所以在回来以后再套一层 `withContext(Dispatchers.Main.immediate)` 才写状态。这种问题单跑几十次看不出来，别拿「用例绿了」当它多余的证明去删这一层（2026-12-10 我删过一回，读了这一节才改回去）。排查这类问题时，`--rerun` 配合一个进程里重复几百轮的循环用例才看得出来，单跑十几次不一定撞上。

## 设计约束

- 接收端的准入和文件上传的令牌校验必须在读请求体之前做完（`ReceiveServer.serve`）。没过的请求一个字节都不能落盘，`UploadHardeningTest` 守着这条。
- 消息库的主键是 `(id, direction)`。只按 id 的话，对端拿本机发过的消息 ID 来撞会把收到的消息挤掉。
- 手填的对方地址先过 `AddressInput.problem`。`PeerClient` 遇到非法地址抛错，不崩溃。这一关留在 `PeerClient`，不在 `HTTPClient`：JDK 的 `URL` 拼地址时带空格的主机名、竖线、空主机、端口 70000 都照拼不误，只有负端口和不带方括号的 IPv6 才抛异常（2026-12-15 用 JDK 17 实测），连接层自己认不出坏地址。
- 界面挑进来的文件先拷到 `cacheDir/pending/`，发送时再挪进 `filesDir/outgoing/<消息ID>/`。副本送达后留着，设置页的「清理缓存」才删它。拷贝和清理共用 `Sender.outgoingLock`，不隔离的话拷到一半的目录在库里还没有消息，会被当成没有对应消息的目录删掉。
- 只有界面在前台时才弹配对确认框，否则回 `409 not_in_foreground`。
- 没发完的消息只在进程的第一次 `Graph.start()` 里重投。前台服务每被拉起一次都会调它，回到前台也算一次。每次都投的话，还在传的会被并发再传一份。对端按消息 ID 去重，界面上看不出来，只有对端被要求收下几次看得出来。`GraphStartTest` 守着这条。
- 发不出去时只说能确切知道的事（`data/ProtocolError.kt` 的 `FailureText`）。调用方只问链路（`data/NetworkLink.kt`，SPEC §4「链路」）：`FailureText.describe(error, host, link)` 先问链路的 `trouble()`，它确切知道才说。Android 读不到 `tailscale status`，能确切知道的只有一件：本机在当前这种网上没有可用地址（Tailscale 的链路看 `LinkAddresses.tailscale` 为空，飞连的链路看 `hasPrivate` 为假），就是这台设备没连上。链路说不准再看底层异常：`UnknownHostException` 是对方的名字解析不了；对方不在线还是没开应用分不清，照旧说连不上和超时，不猜。连接层的失败抛 `SendFailure.Unreachable`，留着底层异常，等问过链路再翻成话。没给链路的调用说法照 Tailscale 的。`Sender` 的 `link` 必填，哪种网由 Graph 挑（`ConnectionMode.link` 读网卡要 `context`，生产里 Graph 传 app），单测里一律传定死的值，不然说法跟着跑测试那台机器变。Mac 那一半能多说出本机要重新登录和对方离线，口径在 SPEC §5.1。
- 连接层的边界（SPEC §4「边界」）。`ArchitectureTest` 守三条，和 Mac 的 `ArchitectureTests` 是同一组规矩：连接层的八个文件（`net/Http`、`net/RouteTable`、`net/ReceiveServer`、`net/HTTPClient`、`net/Endpoint`、`data/Admission`、`data/NetPolicy`、`data/Tokens`）里出现的名字，必须全部是这八个里声明的，没有白名单（2026-12-17 清空，业务只通过 Admission、Rejection、Rejections 这几个接口和连接层来往）；`ConnectionMode` 只许出现在名单里的文件；欠账名单里不留过期的行。测试自己扫源码的顶层声明，新加一个业务类型不用改测试。守卫按名字找，连接层里别拿业务顶层声明的名字当局部变量名：`ReceiveServer.serve` 里原来有个局部变量叫 `network`，和 `ConnectionMode.network` 撞了。守卫数的是代码里的提到：读源码时从头扫一遍，字符串和注释的字面部分去掉，模板里的表达式留着（`itCountsCodeNotStringsOrComments`，和 Mac 是同一组用例）。起因是 `net/HTTPClient.kt` 里的 `"Content-Type"` 撞上了 `ui/Theme.kt` 的 `object Type`。别用正则去配引号，第一版就是正则，`"${Peer.bracketed("x")}"` 这种模板里套字符串的写法认不出来，是 Mac 那边的变异不红才查出来的，错了还是静默的。连接层要用的东西从构造参数传现成的值进去（`ReceiveServer` 的 `listenPort`、`incomingDirectory`、`admission`，`RouteTable.build` 的 `failures` 都是这样，而且是必填，连接层不给默认的网和默认的拒绝；测试省事用的默认值在 `TransportDefaults.kt`，两参的 `RouteTable.build` 和一参的 `handle` 是它补的扩展），别让它去认 `LocalConfigSource`、`AppPaths`、`newId`。清掉一处按连接方式的分叉，就从 `stillBranchingOnMode` 删一行；2026-12-14 晚清空了，再出现一处分叉守卫就红。界面模型只在名单里，因为它只是把设置里的连接方式转给设置页。把界面改成问链路时必须订阅 `networkLink`（StateFlow），直接读一个普通属性的话页面不再观察连接方式，切了方式不会重组，`ConnectionModeTest` 会红。
- 发请求的分工（SPEC §4「发送」）。`net/HTTPClient.kt` 是通用的客户端，只管连接，只认错误信封：2xx 以外抛 `HTTPClient.Rejected`，`IOException`、`SerializationException` 照原样往上抛。`PeerClient.kt` 只管每个端点的消息，在文件末尾的 `translated` 里翻成 `SendFailure`：地址不合法是 `Transport`（发请求之前就抛，请求根本不发），被拒了是 `Rejected`，连不上是 `Unreachable`。解不开内容不翻，照 `SerializationException` 往上抛，和 Mac 一样：用户 2026-12-17 定的，以前是 `Transport("对方返回的内容无法识别")`；`PeerClientTest.undecodableContentIsThrownAsIs` 和 Mac 的 `PeerClientHeaderTests` 是同一条。没有请求体时不要去拿输出流：`call` 里连 GET 也拿过一次，报 `ProtocolException: cannot write to a URLConnection if doOutput=false`，是 `HTTPClientTest` 的两条 GET 用例抓出来的。
- 连接方式与认对端（SPEC §3.1、§3.4）。准入问的是「此刻」的网：`ReceiveServer` 的 `admission` 生产里每次都读 `SettingsStore` 再取 `ConnectionMode.network`，换了设置立刻生效，接收服务不用重启；`RouteTable.handle` 的 `admission` 参数管同一件事，没有默认值，`ReceiveServer.serve` 调它时要把网传下去。除 `/v1/pair` 外每个端点先验 `Authorization` 再认对端，`/v1/info` 也认；认的顺序在 `PeerStore.identify`：先按 `X-RemoteSync-From`（常量时间比较，对上就把对端 `reattach` 到这次的来源地址），再按来源地址，都不中是 401。`upsert` 的查找分两步：先在全部记录里按令牌找，找不到再按地址找，不能并成一步——飞连的地址池会复用旧地址，合在一起找会让第一条地址碰巧命中的记录吞掉换了地址的那台；令牌命中就是同一台重新配对，名字、地址、端口照新的换，id、createdAt、别名留着，按地址命中的合并照旧。`Receiver.pair` 在交给确认框前按请求令牌找出已有记录放进 `Pending.known`，确认框的第二句按它有没有来选：有就是「它之前和这台设备配对过，地址从旧变新」那句。发请求带 `X-RemoteSync-From` 用的是构造 `PeerClient` 时给的 `ownToken`；`PeerClient` 不持有连接，`Sender.client` 每次新建，令牌永远是当前的，运行中重新生成令牌也不会带旧的出去。
- 发起配对走 `PeerClient.initiate`，不要调了 `PeerClient.pair` 再自己存。对方发来的消息按来源地址认对端，手填的是域名时要把它的 IP 一起记进 `Peer.addresses`，否则一律 401。地址由 `NameLookup.addresses` 解析，它会阻塞，整个函数在 `Dispatchers.IO` 上跑。解析不了就照旧只存域名，对方已经存下了这边。`EndToEndTest.pairingByHostnameStillRecognizesThePeerLater` 守着这条。
- 移除设备走 `PeerRemoval.remove`，在 `Dispatchers.IO` 上做，顺序是文件、会话、对端，前两步交给 `MessageRemoval.remove`，所以发出的文件留下的副本也一起删。文件删不掉不挡住移除，返回没删掉的目录。会话库或对端列表存不下来时抛错，对端还留在列表里，再移一次能接着做完。异常由 `AppViewModel.removePeer` 接住，翻成一句话存进 `removalNotice`，`MainScreen` 用 `NoticeDialog` 弹出来。Robolectric 只把主线程上没接住的异常打进错误输出，用例照样通过，所以这类崩溃只能靠断言提示文案来看有没有接住。`PeerRemovalTest` 和 `ui/RemovePeerTest` 守着这条。
- `ReceiveServer.serve()` 里每个提前返回的分支都要自己收请求体。引擎丢请求体没有上限，403 那条分支曾经漏了 `discardLeftovers`。构造函数的 `admission` 给出此刻的网（`Admission`），单测换成一律不放行的 `TestSupport.nobody`，才走得到 403。403 有两条用例，一条盯超过上限的不能照收，一条盯没超的要收完并读到 403，两条互补。
- `NetPolicy` 的解析和 IPv6 压缩要和 Darwin 的 `inet_pton`、`inet_ntop` 一致，Mac 端用的就是它们。开头和结尾的零段都压成 `::`，全零是 `::`；内嵌的点分 IPv4 前面没有 `::` 也要认，IPv4 的前导零不限位数。改了它就拿一批地址两端对照一遍，2026-12-08 用 2270 条对照过：全写、压缩、内嵌点分、方括号、带 zone、前导零、写错的都要有。
- `Sender.sendFile` 的文件名单独传。挑进来的暂存文件在盘上叫 UUID，用 `local.name` 的话对方收到的就是一串 UUID。
- 打开收到的文件走 `Intent.createChooser`。按类型直接打开会落到系统配的默认应用，它不一定能打开 `content://` 地址。
- 例外是收到的安装包：点一下直接 `startActivity` 交给系统安装器，它自己会问装不装。清单里要先声明 `REQUEST_INSTALL_PACKAGES`（Lint 不报它，不用豁免），用户还要在系统设置里放行「安装未知应用」。没放行时 `canRequestPackageInstalls()` 是 false，这时先弹确认框，点了「去设置」再跳 `Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES`。Robolectric 里用 `Shadows.shadowOf(packageManager).setCanRequestPackageInstalls(true)` 模拟已放行。
- 长按一条消息出操作清单（`Common.kt` 的 `ActionListDialog`），清单里有哪些行由 `Message.actions(fileExists)` 给出（SPEC §5.5「消息的操作」），和 Mac 的 `Message.actions(fileExists:)` 是同一张表，界面照着列表出，不要在界面里另判。收到的文件是打开、分享、保存到…，图片多一条存进相册，安装包多一条安装，最后一行是「删除」。自己发的文件只有「删除」，它的副本只是发送用的。文件已经不在了时点气泡只提示，长按出的清单里只剩「删除」。`fileExists` 在清单打开的那一刻算一次，清单开着时不跟着磁盘变。
- 点图片看大图（SPEC §5.5「图片气泡点开先看大图」）。「是不是图片气泡」只在一处判：`Message.showsPicture(fileExists)`（文件在、类型是图片、已经送达）。`FileBubble` 按它决定左边是缩略图还是文件图标、点的标签是「看大图」还是「打开」、点一下走 `onView` 还是 `onOpen`，调用方不要再判一遍。文件在不在由会话列表那一行 `remember(message) { viewModel.fileExists(message) }` 问一次盘，和操作清单是同一个判断；文件被清掉以后就按普通文件处理（只提示「文件已经不在了」），不开看图层，和 Mac 同一条规矩。看图层是 `Common.kt` 的 `ImageViewerDialog`：`Dialog` 加 `DialogProperties(usePlatformDefaultWidth = false)` 铺满，纯黑底，图解不出来时自己调 `onDismiss` 关掉。解码的采样下限取 `LocalWindowInfo.current.containerSize` 的短边（本来就是像素），别用 `LocalConfiguration.screenWidthDp`，Lint 会报 `ConfigurationScreenWidthHeight`。Robolectric 下量不出「铺满」和系统默认宽度的差别，这一条只能上真机看。正在看哪张图是 `ChatPane` 里 `rememberSaveable` 的状态，界面重建后还开着。`ui/ImageViewerTest.kt` 守着这些。
- 待发送附件条里的缩略图（SPEC §5.5）。`ChatPane.kt` 的 `AttachmentChip` 最前面是 `AttachmentThumb`：解得出来画 16dp 见方、圆角 4dp 的缩略图，解不出来（不是图片、文件坏了）照旧画回形针，解出来以前也画回形针、不留空白。两者取同一个尺寸 `Metrics.attachmentIconSize`，这一格的高矮才不变（24dp 的移除键加上下各 2dp，是 28dp）；圆角是 `Metrics.attachmentThumbShape`。解码用 `Common.kt` 的 `decodeSampled`，采样下限 64。解码在 `LaunchedEffect` 里去 `LocalDecodeDispatcher` 上做，生产里是 IO，回来要钉回主线程再写状态。缩略图和图标的 `contentDescription` 都是 null，这一格的名字文字已经说明了是什么。`ui/PendingThumbnailTest.kt` 守着这些。
- 图片按照片自带的方向转正（SPEC §5.5）。自己解码图片的只有 `Common.kt` 的 `decodeSampled`，气泡里的缩略图、看大图层和待发送附件条里的小缩略图都从它出。它用 `ImageDecoder`，不用 `BitmapFactory`：后者不读方向标记，相机拍的竖图会横着显示（2026-12-11 在 Robolectric 上实测，八种标记全不转）。采样倍数还是 2 的幂，从头信息里的尺寸算，那个尺寸已经是转正以后的。分配器设成软件的，和原来 `BitmapFactory` 给的一样；在 Robolectric 上去掉这一行用例照样绿，真机上默认给的硬件位图行不行没验过。内容不是图、传到一半、文件不在，它一律给空，三处靠这个退回文件图标或者关掉看图层。`ui/DecodeSampledTest.kt` 守着这些，和 Mac 的 `ThumbnailLoaderTests` 是同一张方向表。给 Mac 的截图缩略图（`media/MediaStoreScreenshots.kt`）还用 `BitmapFactory`，它发的是数据、不是拿来显示，截图一般也不带方向标记（推断，没量）。
- 还在路上的消息（`isOnTheWay`，排队中或发送中）没有「删除」：文字的 `actions` 返回空表，`ChatPane` 连长按的手势都不挂；文件只有「取消发送」。`AppViewModel.deleteMessage` 里再拦一次。删除只是落状态，停不了正在跑的传输（SPEC §4.3）。
- 取消发送（SPEC §4.3）走 `Sender.cancelSend`：先看库里的记录，调用方手里那份可能是菜单弹出来时的样子，文件在菜单开着的那一会儿传完了就不能再取消；只取消还在路上的文件。然后 `MessageRemoval.remove` 删记录和发出的副本，最后停上传。顺序不能反：记录存不下来时抛出去，上传不能停。停上传靠连接层的 `UploadHandle`（`net/HTTPClient.kt`，和 Mac 的 UploadHandle 同一个形状，用户 2026-12-17 定的统一；以前是 `Sender` 私有的 `Upload`，再用 `onConnect` 把连接交给调用方），`deliver` 查得到对端就登记进 `uploads`，`cancelSend` 按消息 ID 找它：`cancel()` 先立标记，再对连接 `disconnect()`。立了标记以后 `HTTPClient.upload` 的写循环每块写以前问一次。取消赶在建连接以前时靠这一问停下来，那时 `disconnect()` 对还没连上的连接不起作用；写卡在半路时问不到那一句，靠 `disconnect()` 松开。副本删不掉也取消得掉，不靠「文件没了」挡住上传。`deliver` 开头查记录还在不在，排队中被取消的文件不会发出去；`catch` 里再查一次，取消以后迟到的失败不标。把手的登记表是每个 `Sender` 实例自己的，取消要发给入队时的那个实例。`CancelSendTest` 和 Mac 的 `CancelSendTests` 是同一组情形，一端加用例另一端同步加。
- 还没送达的文件气泡不响应点击，长按出「取消发送」。长按挂在盖在气泡上的透明层上：挂在气泡自己身上会把文件名和状态并进同一个语义节点，量版式的用例就取不到它们。这一层没有文字说明，无障碍上是个毛糙，留给统一改界面时处理。
- 删一条消息和清空会话都走 `MessageRemoval.remove`（`data/MessageRemoval.kt`），在 `Dispatchers.IO` 上做，顺序是文件、记录。文件删不掉不挡住删除，返回没删掉的目录。记录存不下来时抛错，消息都还留着；`SqliteMessageStore.remove` 在一个事务里删，删掉了行才通知界面一次。没删干净时 `AppViewModel` 把一句话存进 `deleteNotice`，`MainScreen` 用 `NoticeDialog` 弹出来，标题是「删除消息」或「清空会话」。提示框是主界面弹的，只开一个 `ChatPane` 的用例里看不到它。`MessageRemovalTest` 和 `ui/DeleteMessageTest` 守着这条。
- 文字气泡不包 `SelectionContainer`。长按已经给了操作清单，选不中一部分文字是有意的取舍（SPEC §5.5），复制整条用清单或气泡里的「复制」键。长按落在网址上时不出清单，松手还会把网址打开，`LinkAnnotation` 的手势先接住了按下。2026-12-10 在 Robolectric 上实测：同一个气泡，按在网址上清单没有行、系统收到打开网址的意图，按在正文上清单出来。
- 取截图（SPEC §3.4、§5.5）的三个端点只有 Android 提供。准入和验令牌在路由表分派时做，认对端和开关两步在 `Receiver` 的三个函数里，先认对端再判开关，这时还没碰媒体库。开关是设置里的 `screenshotsAllowed` 加上读照片的权限，由 `Graph` 接成 `receiver.screenshotsEnabled`。列表和按编号找都带着两个截图目录的条件：媒体库的编号是连着的整数，按编号找时不带目录条件，对端报一个编号就取得到别的照片。取回是 `receiver.sendScreenshot`：原图拷进 `cacheDir/pending/`，再走 `Sender.sendFile`，回那条文件消息的 ID，拷不出来回 `404 not_found`。`ScreenshotRoutesTest`、`ScreenshotWiringTest`、`MediaStoreScreenshotsTest` 守着这些，`ScreenshotCodingTest` 和 Mac 的 `ScreenshotCodingTests` 是同一组字面量。
- 设置页的截图开关（`SettingsScreen.kt`）只在拨到开又没有权限时申请，批了才存成开，拒了开关留在关的位置、下面写一句提示。开关开着而权限后来没了时照旧显示开着，下面用错误色提示，这时三个端点回 `403 screenshots_off`。被拒的那句提示只在真的没有权限时显示，去系统设置里给了权限再回来它就消失。`ui/ScreenshotSettingTest` 守着这条。
- `SwitchRow` 的拨动语义挂在整行上（`toggleable`，角色是开关），右边 `Switch` 的 `onCheckedChange` 传 null。读屏软件把标题、说明和开关状态当一项念，点哪里都是拨一下。两个都接的话各管各的。
- 传输速度和剩余时间（SPEC §5.5）的算法在 `data/TransferTracker.kt`，和 Mac 的 `TransferTracker.swift` 是同一套规则，`TransferTrackerTest`、`TransferTextTest` 和 Mac 的 `TransferTrackerTests`、`TransferTextTests` 是同一组输入与期望值，一端加用例另一端同步加。时间由调用方注入，`Sender.throttle` 里才读单调时钟（`System.nanoTime()`）。`PeerClient.sendFile` 的进度回调报的是已传字节和总长，不在那一层算比例。整百分比用整数算（`sent * 100 / total`），传完时它到 100，所以传完一定上报，不用另判。算不出速度时剩余时间也是空，哪怕已经传完：一秒内传完的小文件末了那一行只有「100%」，不写「还要几秒」。
- 速度和剩余时间的写法自己写（`TransferText`），不用 `Formatter.formatShortFileSize`。2026-12-10 实测它写的是「1.5 kB」（小写的 k），Mac 的 `ByteCountFormatter` 把 1500 写成「2 KB」、0 写成「Zero KB」，两端对不上，所以按 SPEC §5.5 的规则各写一份。气泡上的文件大小照旧用系统的格式化器。
- 发送中的文件气泡（`ChatPane.kt` 的 `FileBubble`）是三行：文件名、独占一行的进度条、状态文字加时间。气泡封顶 360，那一行文字实测宽 135 到 198，进度条挤不进同一行。状态文字那一格是 `widthIn(min = Metrics.transferLineMinWidth)`，不随内容变，不然速度一跳气泡就抖。发送中那一行不留文字和时间之间固定的 12 间隔，400 宽的窄屏上留了它时间会折成两行。`ui/TransferLineTest.kt` 守着这些，宽屏窄屏各量一遍。
- 挑附件用同一张操作清单。回形针点开，「照片和截图」交给系统的照片选择器（`ActivityResultContracts.PickMultipleVisualMedia`，Android 13 起由系统提供，不用申请权限），「文件」交给文档选择器（`OpenMultipleDocuments`，任意类型）。两个选择器选中的走同一条 `addAttachments`。合约对象要 `remember` 住，它的多选上限在构造时求值。Android 13 起这个合约启动时不检查机器上有没有照片选择器，抛 `ActivityNotFoundException` 时退回文档选择器，和 `startChooser` 的做法一致。
- 输入框接粘贴进来的图和文件（SPEC §5.5）。`ChatPane.kt` 的输入框用 `TextFieldState` 写法，`Modifier.contentReceiver` 挂在 `BasicTextField` 自己的 modifier 上：把所有带地址的项取走交给 `addAttachments`，剩下的原样交回，文字照旧进输入框。只有 `BasicTextField(state = …)` 这个重载能当接收器，`BasicTextField(value:onValueChange:)` 挂了也不触发。换写法前后的版式要量着对齐：文字的垂直中心比两边按键低 1px，左缘和占位文字对齐。
- 发送键（SPEC §5.5「发送键」）。判断在 `data/SendKey.kt`：`sends` 是回车发不发送，`SendKeyTest` 和 Mac 的 `SendKeyTests` 是同一组用例，一端加用例另一端同步加；`breaksLine` 是开关开着时的 Shift+回车，多行输入框对这一下没有动作，换行由 `ChatPane.kt` 的 `onPreviewKeyEvent` 自己插。硬件键盘的回车（`Key.Enter`、`Key.NumPadEnter`）在 `onPreviewKeyEvent` 里先判，按下接住了，弹起那一下也接住。软键盘那条走 `KeyboardOptions(imeAction = …)` 和 `onKeyboardAction`：开关开着是 `ImeAction.Send`，关着是 `ImeAction.Default`。开关默认开（`SettingsStore` 里没存过就按开），存过关的不跟着默认值变。两条路组字中都不发送。没东西可发不发送靠的是 `onSend` 本来就有的判断，回车不另判。草稿是 `AppViewModel.draft(peerId)` 给的 `TextFieldState`，每个对端一个，不落盘，移除设备时一起删；放在界面模型里，宽屏双栏下切换会话才各是各的。`ui/EnterToSendTest.kt` 守着这些。真机上输入法的回车走哪条路（输入法自己接走，还是送到按键预览）JVM 上验不到。
- 设备改名（SPEC §4.1、§5.5「设备改名」）。别名是 `Peer.alias`，只存本机的 `peers.json`，不上线。规则在 `data/PeerAlias.kt`，`PeerAliasTest` 和 Mac 的 `PeerAliasTests` 是同一组用例，一端加用例另一端同步加。`PeerStore.rename` 先写盘再改内存；`PeerStore.upsert` 按地址合并到已有那一条时保留别名，所以对方重新配对不改别名。给用户看的设备名一律用 `displayName`（设备行、清单和确认框的标题、会话头、通知、移除设备没做干净时的两句提示），`.name` 只在匹配、线路上和 `Avatar` 的取色上用，改名不变色。入口是长按设备行清单的第一行「改名」，提示框是 `Common.kt` 的 `InputDialog`，存不下来的那句经 `renameNotice` 用 `NoticeDialog` 弹出。用例在 `ui/RenamePeerTest.kt`，截图是 `rename_dialog.png`。头像取色不跟着别名变这一条没有用例守（量像素的写法没做），改 `Avatar` 那一行时留意。
- 把文件写到应用外面只有一条路，`data/FileExport.kt` 的 `exportFile`：哪一步断了都先撤掉写了一半的，再把异常抛出去。两个位置的接法在 `ui/ExportTargets.kt`。相册那一行建好时标成「还在写」，收尾没改成「写完了」要报错，那一行相册不显示，等于没存进去。
- 另存走系统的保存框。要写出去的消息记在 `AppViewModel` 里，不记在界面上：保存框开着的时候界面可能重建，结果回来要有人接。
- `QrDecode.decode` 对任何异常都返回 null。它跑在每一帧相机数据上，异常抛出去就是整个应用崩掉。
- 界面固定深色（SPEC §5.2）。色值只写在 `ui/Theme.kt` 的 `Palette`，字阶是同一个文件里的 `Type`，间距与形状在 `Metrics`，界面里直接取这三个，不写内联的色值、字号和圆角。新增 Activity 时系统栏要照 `MainActivity` 的写法固定浅色图标，不然系统是浅色外观时图标会变成深色。
- 新界面先组装 `ui/Common.kt` 的标准件（SPEC §5.1、§5.5）。标准件不够用就先补 SPEC 再补标准件，不在各个页面里另写同形态的东西。不用 `TopAppBar`、`OutlinedTextField`、`Button` 这些 Material 默认形态的组件。
- 按压反馈是 `Theme.kt` 里的均匀叠层，盖掉了 Material 自带的波纹。可点的圆角组件要先 `clip(shape)` 再 `background` 和 `clickable`，否则反馈是直角矩形盖在圆角上。
- 文字气泡右下角放着时间、状态和复制键。让位的那条宽度加在外层盒子的内边距上（`ChatPane.kt` 的 `BubbleText`）。文字外面包选中区时不能加在文字上：点复制键左边的空隙会落到选中区，复制键的触达区被挡掉一半，`UiBehaviorTest` 会红。选中区 2026-12-10 拿掉了，原因见上面「长按一条消息出操作清单」那条。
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
- 读通道用 `readBuffer(上限)`，读到末尾返回空块；再看 `closedCause` 分辨正常收完还是对方断了。对方只关写端时引擎也算正常收完，`closedCause` 是 null，半截请求体要和 `Content-Length` 比字节数才认得出（`ReceiveServer.saveUpload`）。2026-12-10 实测：取消发送时 `disconnect()` 发出去的就是这种关闭，38MB 的半截文件差点被当成收完。Mac 那边的 NIO 对同一种关闭报解析错误，不落记录。

## 其余的坑

- JDK 的 `HttpURLConnection` 在流式请求里收到 401 时不给读响应体，直接抛 `HttpRetryException`。`HTTPClient.exchange` 把它翻成 `HTTPClient.Rejected(401, "unauthorized", null)`。
- kotlinx 序列化对「构造时没显式传值」的属性按默认值跳过不写。`createdAt` 的默认值是当前时间，不打开 `encodeDefaults` 它永远不落盘。`PeerStore` 与 `Wire` 都打开了。
- Compose 的 `Text` 第二个位置参数是 `modifier`，文字样式必须写 `style =`。
- Android 11 起没有声明 `<queries>` 时 `resolveActivity` 一律返回 null，判断「有没有应用能打开」要直接 `startActivity` 再捕获 `ActivityNotFoundException`。
- `Icons.Outlined.Draft` 与 `RoundedRectangleShape` 都不存在。通用文件图标用 `Icons.AutoMirrored.Outlined.InsertDriveFile`，不带 `AutoMirrored` 的那个已弃用。
- 编译输出里报错行很长，看的时候用 `grep '^e: '` 只取错误行。
- 回环全链路的用例连跑时偶发变红，根因没有定位。2026-12-10 做取消发送的变异时 `EndToEndTest` 跑了约 90 轮，见到 6 次：`senderTrimsRecordsStatesAndExplainsRejection` 断言刚入队是排队中、读出来已是发送中（2 次，发送的协程在别的线程上跑，这条断言本身有竞态），回环配对被拒抛 `SendFailure.Rejected`（2 次），`purgingDeliveredCopiesKeepsWhatIsStillNeeded` 报连不上（1 次），`bothSidesRunServersAndExchange` 等太久（1 次）。碰到了先重跑，别急着改产品代码。变异验证时每处都要看红的是哪一条，红在别的用例上不算数。
- zsh 不给未加引号的 `${VAR:+-s "$VAR"}` 分词，两个参数会连成一个。带序列号的 adb 调用要分开写，见 `scripts/verify-device.sh` 里的 `host_adb`。
- 对方带着没读完的数据关连接时，内核发的是 RST，这边读到的不是流结束而是 `Connection reset`。`UploadHardeningTest` 里把两者都当成对方断开。
- 要造「对方传到一半只关写端」，用 `RawConnection.closeWrite()`，对方读到的是正常的 EOF，不是硬断开。`closingTheWriteSideKeepsTheReadSideUsable` 守着它的含义。
- `HttpURLConnection.disconnect()` 能松开一个卡在写里的上传线程，连接随即被对方读到 EOF。2026-12-10 实测。验「取消把连接断掉」不能让对方先读：对方一读，卡住的写就被松开，写循环随即看到取消标记自己停下，断没断连接都一样。要在发送端先确认上传停了（进度那一格清掉），再去读。进度只在整块写出去以后才报，假对端的接收缓冲要放大一点（`ServerSocket.receiveBufferSize`），第一块才写得出去。512MB 的文件 1% 是 5MB，比缓冲大得多，进度永远报不上来，用 8MB。
- 往剪贴板写文字用 `ui/Clipboard.kt` 里的 `rememberTextCopier()`，界面里别处不要再碰剪贴板接口。不在组合里的代码（`NotificationActions`）拿不到它，直接用系统的 `ClipboardManager`。底下是 `LocalClipboard` 的 `setClipEntry`，挂起函数，`ClipData` 还要先过 `toClipEntry()`。`LocalClipboardManager` 在 Compose 1.9 起已弃用。
- Lint 的报告任务有缓存：`lintReportDebug` UP-TO-DATE 时 `lint-results-debug.txt` 还是上一次的。拿警告数当基线之前，先确认报告真的是这次生成的。
- Robolectric 下 `contentResolver.openInputStream` 对 `file://` 能真读文件，`query` 对 `file://` 返回 null，所以 `copyIntoPending` 会退回用 `lastPathSegment` 当文件名。`addAttachments` 的收尾回主线程，测试里要用 `Shadows.shadowOf(Looper.getMainLooper()).idle()` 加轮询等。
- Robolectric 的 `ShadowContentResolver` 对没登记的 `content://` 地址、打不开的 `file://` 地址（目录不存在、只读、是个目录）一律给一条照收不报错的流，字节全丢。只有「已有的文件」和「存在的目录里还没有的文件」是真写。所以「真的写进去了」不能靠没抛错或者提示语来验，那样得到的通过是假的。要 `ShadowContentResolver.registerProviderInternal`（静态方法）登记一个自己的 `ContentProvider`，再用 `Shadows.shadowOf(resolver).registerOutputStreamSupplier` 给那个地址换一条真写盘的流。供应商里抛异常会被吞掉，要造「写坏了」就给一条一写就抛的流。`ui/FileActionsTest.kt` 里的 `FakeStore` 是现成的。2026-12-09 实测。
- 要验「真的读出来了」（分享进来的、照片选择器选出的 `content://` 地址），光登记提供方不够。`ShadowContentResolver.registerProviderInternal` 之后还要调它的 `attachInfo(context, ProviderInfo().apply { authority = …; packageName = …; exported = true; name = … })`。少了这一步，`query` 和 `getType` 是真的，`openInputStream` 却抛 `SecurityException: The authority … does not match the one of the contentProvider: null`，`copyIntoPending` 于是返回 null，界面报「无法读取所选文件」。挂上地址以后，提供方的 `openFile` 返回 `ParcelFileDescriptor.open(真文件, MODE_READ_ONLY)`，字节就是真的。`ui/TestGraph.kt` 里的 `PhotoStore` 是现成的。2026-12-09 实测。
- 要在界面上造「这个系统选择器不存在」，用 `CompositionLocalProvider(LocalActivityResultRegistryOwner provides …)` 换掉结果登记处。它的 `ActivityResultRegistry.onLaunch(requestCode, contract, input, options)` 见到那个合约就抛 `ActivityNotFoundException`，别的合约自己 `contract.createIntent(activity, input)` 再 `activity.startActivityForResult(…)`。只用公开接口。Robolectric 影子类里的那个开关是包私有的，`Activity.getInstrumentation()` 也不是公开接口，别走那条路。`ui/AttachSourceTest.kt` 里的 `NoPhotoPicker` 是现成的。
- 交给系统的界面返回的结果，用 `Shadows.shadowOf(activity).receiveResult(启动时的 Intent, 结果码, 带数据的 Intent)` 模拟，它按启动时的 Intent 匹配。启动的 Intent 被改了而用例还在投递旧的，报的是 `NullPointerException: No intent matches Intent { … }`，那是产品代码改错了，不是用例的问题。
- `RuntimeEnvironment.getApplication()` 不带类型参数，返回 `Application!`，要自己转型。
- `FileProvider` 把根目录记在静态的 `sCache` 里。Robolectric 每个用例换一个数据目录，先跑的用例会把旧目录留给后面的，报 `Failed to find configured root that contains …`，而且只在后面的用例里出现。用到 `contentUri` 的用例在 `@Before` 里用反射把它清空。
- 用 `ShadowToast` 等提示时，同步路径里弹出来的（比如点一个文件已经不在的气泡那一下）要在动作之前记下 `shownToastCount()`，否则等到的是下一条。
- 要造「文件删不掉」，把那一层目录设成不可写：`directory.setWritable(false, false)`，里面的文件删不掉，目录也删不掉。用完 `setWritable(true, true)` 解开，不然临时目录清不掉。`ui/DeleteMessageTest.kt` 里的 `lock` 和 `unlock` 是现成的。
- 宽屏下右边会话的顶栏也写着设备名，`onNodeWithText(设备名)` 会匹配到两个节点。要长按设备行，用 `onAllNodesWithText(设备名).onFirst()`，列表在语义树里排在会话前面。
- `TextLayoutResult.hasVisualOverflow` 不能拿来判「文字被裁了」。`Column(Modifier.width(IntrinsicSize.Max))` 里的文字显示正常时它也是 true，2026-12-10 实测，「等待发送」和文件名都是。判被截成省略号看 `getLineEnd(0)` 等不等于文字长度，判放不下看 `getLineRight(0)` 和节点宽度。
- 没送达的气泡不响应点击，语义树里没有能当气泡外框的节点。2026-12-10 用探针看过，那一行文字往上只有根容器。要量「在不在气泡里」，用发出的气泡贴着消息列右缘这一条：气泡右缘等于根的右缘减 12。时间戳用正则 `\d{1,2}:\d{2}` 找，再按和那一行文字的纵向中心对齐挑出同一个气泡里的那个。
- `Metrics` 里的宽度是 `Dp`，和 `Float` 比之前要先 `.value`。`SemanticsConfiguration.getOrNull` 是扩展函数，要单独 import `androidx.compose.ui.semantics.getOrNull`。这一版的 Compose 里 `mergedConfig`、`unmergedConfig` 和 `didExceedMaxLines` 从测试里够不着。
- `File.createTempFile` 的前缀至少 3 个字符，短了直接抛异常。
- 假媒体库的条件要照实求值。2026-12-10 第一版假媒体库见到条件里带 `_id` 就只按编号过滤，把「按编号找不带目录条件」这个洞放了过去，用例全绿。`FakeMediaStore.kt` 现在只认「列 运算符 ?」用 AND、OR 连起来、括号最多一层的条件，一个条件是三个记号；排序照字面执行，没给排序就按入库的先后；认不出的形状直接让用例失败。
- Robolectric sdk 33 的 NATIVE 图形模式下位图这条路是真的：`Bitmap.compress`、`BitmapFactory.decodeStream` 读边界和采样解码、`createScaledBitmap` 都对，像素对得上；`ImageDecoder.decodeBitmap` 也是真的，并且按照片的方向标记转正，读得出像素。`MediaStore.Images.Media.DATE_TAKEN` 的列名是 `datetaken`，从游标读时用常量取列号。
- `ImageDecoder` 在默认的图形模式下用不了（不标 `GraphicsMode` 就是 LEGACY）：`decodeBitmap` 抛 `NullPointerException`，说 `decoder` 是 null。验图片解码的测试类要标 `@GraphicsMode(GraphicsMode.Mode.NATIVE)`。默认模式下 `BitmapFactory.decodeFile` 对什么文件都给一个位图，内容不是图的也给，所以「坏图解不出来」在那样的类里验不出来（2026-12-11 用探针实测）。
- `ImageDecoder` 的两处写法：`setTargetSampleSize` 没有配对的 getter，Kotlin 里不能写成 `decoder.targetSampleSize = …`；`OnPartialImageListener.onPartialImage` 只收一个参数（`DecodeException`），不是两个。截断的 JPEG 它抛 `SOURCE_INCOMPLETE`（错误码 2），内容不是图抛 `SOURCE_MALFORMED_DATA`（错误码 3），文件不在、是个目录抛 `FileNotFoundException`。`setOnPartialImageListener` 里回 true 本该接受半张图，在这套环境里不起作用，照样抛（2026-12-11 实测），真机上的表现没验过。
- 缩略图解码用的调度器是 `Common.kt` 的 `LocalDecodeDispatcher`，生产里是 `Dispatchers.IO`，三处解码都从它取。测试里界面从 `ui/TestGraph.kt` 的 `TestFrame` 挂上去，它把调度器换成了 `Dispatchers.Main.immediate`，解码就在测试线程上一张一张跑。这是 Android 协程测试指南和 Robolectric 的 Best Practices 的共同要求，测试里把真实的调度器换掉，管住线程数。不这么做的后果量过（2026-12-12）：三处解码写死 `Dispatchers.IO` 时，Robolectric 的原生图形代码在 macOS 上经不起两个线程同时进，哪个类在新进程里头一个并发解码，哪个类就崩在 `JniConstants F … Class not found: java/nio/…Buffer`（退出码 134）或者卡死在安全点上，全量能不能过取决于类的顺序（上游 robolectric#11737、robolectric#11966 是同一类）。别在用例里绕过 `TestFrame` 去 `setContent` 渲染会解码的界面。换了以后用例里解码也在主线程上，`ImageViewerDialog` 回来套的那层 `Dispatchers.Main.immediate` 在用例里看不出必要性，别拿「用例绿了」当它多余的证据，真机上是 IO。
- 权限申请的系统回话用 `LocalActivityResultRegistryOwner` 换掉结果登记处来模拟，`ui/ScreenshotSettingTest.kt` 里的 `PermissionAnswer` 按申请的先后一个个给回话，是现成的。有没有真的发起申请看 `Shadows.shadowOf(activity).lastRequestedPermission`。已授权用 `Shadows.shadowOf(application).grantPermissions`，收回用 `denyPermissions`，`ContextCompat.checkSelfPermission` 跟着变。
- 这版 Compose 的 `createAndroidComposeRule` 没有带意图启动的参数，`onNewIntent` 是 protected 的、测试里调不到。要带着一份意图起界面，用 `createEmptyComposeRule()` 加 `ActivityScenario.launch(意图)`，再用 `RuleChain` 的外层 `TestRule` 把数据和端口备好（主界面一启动就处理意图、拉起前台服务）。主界面启动时会申请通知权限，系统弹出来的授权框在影子应用的 `nextStartedActivity` 里看得见，断言「没有启动别的界面」之前先放行通知权限。
- `Shadows.shadowOf(通知).getNotification(编号)` 读得到挂出去的通知和它的 `actions`，`Shadows.shadowOf(pendingIntent).savedIntent` 读得到按钮上的意图。`pendingIntent.send()` 的投递排进主线程队列，发完要让主线程空转才看得到效果。接收器用了 `goAsync` 就是异步的，等它做完要等一个一定会出现的状态，这里是通知被收掉。Robolectric 4.14.1 的 `PendingIntent` 按请求码和意图区分：同请求码同意图回同一个对象，换了 extras 是更新它，请求码不同才是两个（2026-12-10 用探针实测），所以「两条消息的按钮是不是两个」在 JVM 上验得到。影子上有 `getRequestCode()`、`getSavedIntent()`。
- 测试方法名用反引号时名字里不能有斜杠。`image/jpeg` 写不进去，编译报 `Name contains illegal characters: /.`。
- 系统的长按菜单是浮动工具栏，不在 Robolectric 的语义树里，点不到。验粘贴用 `performSemanticsAction(SemanticsActions.PasteText)`，它和菜单里的粘贴走同一条路，先 `performClick()` 让输入框有焦点。验键盘送内容：在 `compose.show` 里用 `SideEffect` 记下 `LocalView.current`，输入框聚焦后对它 `onCreateInputConnection(EditorInfo())`，再 `commitContent(…)`。往剪贴板放东西用 Robolectric 的 `ClipboardManager`，放完要让主线程空转几轮再操作。拖放在 JVM 上模拟不出来，只能上真机。`ClipData.Item` 只有文字、意图、地址三种构造，没有位图的。2026-12-09 实测。
- 断言输入框里的文字读 `SemanticsProperties.EditableText`。`assertTextEquals` 会把占位文字一起算进去，空输入框比对不上空串。断言之后紧跟的 `waitUntil` 只是等，后面要再写一句断言，不然等到了什么没人看。
- 文件的修改时间（SPEC §3.3、§3.4）。线上多了一个 `FileMeta.modifiedAt`，是 `FileMeta` 里第一个后加的字段：旧版本的请求不带它，`kotlinx` 按默认值 0 解，多出来的键照旧忽略（`ignoreUnknownKeys` 别关）。`fromHeader` 解完把负数归成 0，解码失败照旧翻成「文件信息无法解析」，和 Mac 同一句。发的时候 `Sender.deliver` 现读 `file.lastModified()`；收的时候 `Receiver.receiveFile` 挪好文件再 `setLastModified`，设不上不算错。暂存文件带原时间有三处：`copyIntoPending` 和 `MediaStoreScreenshots.copyOriginal` 用 `ContentResolver.modifiedTime` 查了设上去，`Sender.sendFile` 拷发送副本时再续一次。另存、存进相册的副本不保留。
- 新消息通知上的按钮（SPEC §4.3）。哪个按钮由 `service/Notifications.kt` 里的 `Message.noticeButton()` 定。「复制」走 `service/NotificationActions.kt` 这个接收器：用 `goAsync` 把装配、读库和写剪贴板放到 IO 上（进程可能是为这次点击才拉起来的），任何情况下不启动界面；只认收到的这一条，对端和正文都要对得上，对不上、读不出来或者消息删了就只收通知。「打开」走 Activity 型 `PendingIntent` 进 `MainActivity`，不从接收器里启动 Activity（Android 14 起这种转跳受限）。「打开」不会自己让通知消失，`MainActivity.handleIntent` 顺手收掉，并记下处理过的消息 ID 存进实例状态：界面重建时系统照着当初那份意图重来一遍，同一条不能再打开一次。会话页等到那条消息从库里读出来，走和点气泡同一段分发，完了报告用掉，`MainActivity` 把请求清掉；不清的话单栏下退出会话再进来会再弹一次打开方式。按钮上的 `PendingIntent` 一条消息一个，靠请求码（消息 ID 的哈希值）区分：`PendingIntent` 不认 extras，只认请求码和意图的 action、data、组件这些。接收器里查消息、会话页里等消息都只认「收到的」那一条，消息库的主键是编号加方向。
- `MutableStateFlow.getAndSet` 在 1.10.2 里是内部接口，用不了。要「取走并清空」就先读 `value` 再写 `null`，两步都在主线程上。
- 多行输入框对 Shift+回车没有动作，要换行得应用自己插。`TextFieldBuffer.replace` 以后选区套在插进去的字符上，要把光标挪到 `TextRange(selection.max)`。2026-12-10 实测。
- `TextFieldBuffer.composition` 是内部的，用例里直接设不了。造组字：输入框聚焦以后对 `LocalView.current` 调 `onCreateInputConnection(EditorInfo())`，再 `setComposingText("pin", 1)`，读得到的是 `TextFieldState.composition`。
- 按键用例写 `performKeyInput { pressKey(Key.Enter) }`，带修饰键写 `withKeyDown(Key.ShiftLeft) { pressKey(Key.Enter) }`，都到得了 `onPreviewKeyEvent`。软键盘的发送动作用 `performImeAction()`：`ImeAction.Send` 时调得到 `onKeyboardAction`，`ImeAction.Default` 时它直接抛 `AssertionError`，「没有发送动作」只能这么验。`onKeyboardAction` 的参数是 `KeyboardActionHandler`（`fun interface`，方法 `onKeyboardAction(performDefaultAction)`），没有 `KeyboardAction` 这个类。2026-12-10 实测。
- 开关开着时 ⌘ 加回车照旧发送，这一条要拿「开关关着」的用例守：开关开着时不管认不认 ⌘ 都会发送，用例照样绿。2026-12-10 做变异时发现。
- 「没发出去」这类否定断言不能只看一眼。发送是异步落库的，看的那一会儿发了也还没写进去，断言空转。要等满一段时间再断言，`ui/EnterToSendTest.kt` 里的 `assertNothingSent` 是现成的：用 `assertThrows(ComposeTimeoutException)` 包一个等它出现的 `waitUntil`。2026-12-10 做变异时发现，去掉软键盘发送键上「组字中不发送」的判断，用例照样绿。
- Robolectric 下，窗口宽度限定超过约 320dp 时，带输入框的对话框（`Dialog`、`AlertDialog` 里的 `TextField`）组合不收敛，报 `AppNotIdleException: Compose did not get idle … in 60 SECONDS`，宽度不大于 320dp 就没事。上游 robolectric#8460 还开着，说是 Compose 测试工具假设测试线程和界面线程分开、Robolectric 下不成立，只在 Robolectric 里出现；真机上没验过。2026-12-10 实测，320 渲得出、400 报这个错。验这类对话框的用例宽度限定写 `w320dp`，截图也在 320 下渲；更宽的窗口里只能绕开对话框、从界面模型进。
- 别名的去空白两端有三个地方的码点不一样（2026-12-10 拿 218 条输入做差分量出来的）：U+001C 到 U+001F Android 去掉、Mac 留着；U+0085 和 U+200B（零宽空格）Mac 去掉、Android 留着。它们都打不进名字里，没有对齐。其余空格、不换行空格、全角空格、换行都一样。
- Kotlin 的 `File.copyTo` 只拷内容，不保留修改时间（2026-12-10 用探针和回环用例量的）。要保留就拷完自己 `setLastModified`。
- Compose 测试规则的 `setContent` 只在第一次 `onCreate` 生效，`scenario.recreate()` 之后报「No compose hierarchies found in the app」。要验界面重建（转屏、切深浅色）以后状态还在，规则用 `createAndroidComposeRule<RecreatingActivity>()`，外面套 `hostActivityRule(RecreatingActivity::class.java)`，内容用 `showSurvivingRecreation { … }` 挂（都在 `TestGraph.kt`）。例：`ui/ImageViewerTest.kt`。
- Gradle 守护进程的文件监听会漏掉两次构建之间紧接着的改动，把编译判成已是最新。两个方向都实测过（2026-12-10）：改完测试源文件 30 多秒内跑，`DebugUnitTestKotlin UP-TO-DATE`，数出来的还是上一轮的条数，新加的用例根本没跑；变异验证时变异没编进去，结果是假的绿，还原没编进去，结果是假的红。加 3 秒停顿没用（3 次里漏 2 次），「编译 … 执行」也不能全信：任务因为别的文件变了而执行，这一个文件仍然按旧的编。所以 `rs_run.py` 默认给 Gradle 加 `--no-watch-fs`，每次构建开始自己扫文件（对照实测：加了以后 4 次全编进去）。自己起 Gradle 时也带上它。变异脚本里出的绿，先确认这一处真编进去了（看「编译 …」那一行是不是执行），再判断是用例没钉住。
- Robolectric 下 `Dialog` 的宽度和 `DialogProperties.usePlatformDefaultWidth` 没关系，量语义树里对话框的 `boundsInRoot` 都是整扇屏（2026-12-10 实测把这一项关掉用例照样绿），要验铺满只能上真机。
- `boundsInRoot` 这类尺寸是 `Rect`（像素），和 `Dp` 换算前先乘密度；`SemanticsActions.OnClick` 才是点击动作，`SemanticsProperties.OnClick` 这个版本里已经没有了，点一下的标签从 `config[SemanticsActions.OnClick].label` 读。
- 平时跑的用例里要读像素（没有文字说明的图标、缩略图这类语义树里没有的东西），把 Compose 的根视图自己画进位图：`compose.show { val view = LocalView.current; SideEffect { held = view }; … }` 留下 `AndroidComposeView`，再 `compose.runOnIdle { view.draw(Canvas(bitmap)) }`，位图上的坐标就是 `boundsInRoot` 的坐标（密度是 1）。两条路走不通（2026-12-10 实测）：Roborazzi 的 `captureRoboImage` 没带 `-PrenderScreens=true` 时静默不出图，用例会空转；Compose 测试库的 `captureToImage` 走系统的 `PixelCopy`，等不到重绘回调，两秒超时。自己画的位图里磨砂玻璃和光晕不出来（胶囊外面是纯黑），胶囊的底是 20、上边框 101、下边框 50，量边框时按这个认。底是半透明的，不同位置的底色差好几个色阶，两个位置上的图标要比笔画（和这一块里最多的颜色差多少）不比颜色。写法照 `ui/PendingThumbnailTest.kt`。
- 图标要认得准，就在测试画面里另画一个一样的当参照，比两者的笔画。「这一块里有没有笔画」不够：把回形针去掉以后名字左移，量到的是胶囊左端的圆弧，照样有笔画（2026-12-10 变异时发现）。
- 这里的 JUnit 只有「消息在前」的写法：`assertTrue("说明", 条件)`，写反了编译不过。
- 这里的 `compose.waitUntil` 只收返回布尔值的条件、自己不返回值，要取值等完再取。
- 连着调两次 `addAttachments`，两批附件谁先落进待发送是不定的（各起一个协程在 IO 上拷文件）。用例里要把几个附件放进同一次调用。
- 某一格的「移除」键用 `onNode(hasContentDescription("移除") and hasAnySibling(hasText(名字)))` 找；附件条是名字往上第一个带 `SemanticsActions.ScrollBy` 的节点，它的高就是最高的那一格的高。

## Lint 的误报

- `ObsoleteSdkInt` 说 `mipmap-anydpi-v26` 的版本限定多余。照它改 AAPT 会打不出包：自适应图标只能放在带版本限定的目录里。
- `BatteryLife` 是 Play 商店的政策提醒。这是不进商店的个人工具，申请忽略电池优化正是它要做的事。
- `SelectedPhotoAccess` 提醒没有处理 Android 14 的「仅选中照片」。应用声明了 `READ_MEDIA_IMAGES`、没声明 `READ_MEDIA_VISUAL_USER_SELECTED`，系统按兼容模式走：用户在系统对话框里选「仅选中照片」时，这一会儿 `READ_MEDIA_IMAGES` 算已授予，开关会被存成开，但媒体库只给选中的那几张，多半列不出截图；应用退到后台以后系统把权限收走，设置页会提示权限没了，再打开时选「允许所有照片」才用得了。取截图要读所有截图，部分授权帮不上忙。这是按 2026-12-10 读的官方文档推出来的，没有上真机验过，小米的对话框是不是三个选项也不知道。
