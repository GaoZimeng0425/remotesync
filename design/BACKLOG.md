# RemoteSync 功能待办

> 2026-12-05 对照约 20 个同类产品整理出的「同类有、我们还没有」的功能。我们这边的现状是当天读两端代码确认的。同类的做法来自它们的官方文档、README 和更新日志，其中 LocalSend 的更新日志、Taildrop 的文档、小米的官网页、tailcat 和 Tailchat 的仓库抓原页面复核过，其余来自调研摘录，没有逐条复核，动手前按条目里的链接再看一眼。

## 怎么用

- 做哪一项之前先读 `design/SPEC.md` 对应的小节。
- 标了「改协议」的项按根目录 `AGENTS.md` 的跨端顺序走：先改 SPEC §3，再改 `mac/Sources/RemoteSyncCore`，再改 `android/app/src/main` 的协议层，最后两端的单测补同样的用例。
- 标了「改 v1 范围」的项列在 SPEC §1 的「v1 不做」和 `README.zh-CN.md` 的「这一版不做的」里。做的时候把两处一起改掉。
- 做完一项，按 `mac/AGENTS.md` 和 `android/AGENTS.md` 里的命令跑到绿，然后从这里删掉这一项。
- 分组的顺序是整理时定的建议，理由写在各组的第一段里。
- 动手之前先确认 `README.zh-CN.md` 的「联调验收」在真机上全部通过。

## 总表

| 编号 | 功能 | 改动在哪 | 改协议 | 改 v1 范围 |
| --- | --- | --- | --- | --- |
| F1 | 从系统分享菜单发送 | 两端 | 否 | 是 |
| F2 | 文字里的链接可点 | 两端界面 | 否 | 否 |
| F3 | 删除单条消息、清空会话 | 两端存储与界面 | 否 | 否 |
| F4 | 传输速度和剩余时间 | 两端发送层与界面 | 否 | 否 |
| F5 | 中途取消发送 | 两端发送层 | 否 | 否 |
| F6 | Android 通知上的操作按钮 | Android | 否 | 否 |
| F7 | 粘贴截图或图片直接发 | 两端界面 | 否 | 是 |
| F8 | 一键发送剪贴板 | 两端 | 否 | 否 |
| F9 | 设备改名 | 两端 | 否 | 否 |
| F10 | 发送文件夹 | 两端 | 可选 | 是 |
| F11 | 多个文件合成一条消息 | 两端 | 可选 | 是 |
| F12 | 设备列表显示在线状态 | Mac 为主 | 否 | 否 |
| F13 | 接收前确认，或自动接收可选 | 两端 | 是 | 否 |
| F14 | 对方不装 RemoteSync 也能收 | 两端 | 是 | 否 |
| F15 | 命令行 | Mac | 否 | 是 |
| F16 | 断点续传 | 两端 | 是 | 否 |
| F17 | 剪贴板同步 | 两端 | 是 | 否 |
| F18 | 通知同步 | 两端 | 是 | 否 |
| F19 | 在电脑上回短信 | 两端 | 是 | 否 |
| F20 | 遥控、媒体控制、找手机 | 两端 | 是 | 否 |
| F21 | iOS、Windows、Linux 客户端 | 新的一端 | 否 | 否 |
| F22 | AI 代发的长传输体验 | Mac | 否 | 否 |

## 先做

这三项贴合「互发文字与文件」的定位，改动小，日常用得上。

### F1 从系统分享菜单发送

- 现状（2026-12-05）：Android 这一半已实现，只差真机验收。`MainActivity` 在清单里接了 `SEND` 和 `SEND_MULTIPLE`，分享来的文件进当前会话的待发送附件，文字并入输入框，然后打开这个会话，点了发送才发出。处理过的分享由 `ShareGuard` 记下指纹，Activity 重建时同一份不再加。单测在 `ShareIntentTest.kt`。Mac 这一半没做，`Info.plist` 没有分享扩展，也没有服务菜单。
- 同类：LocalSend 在 Android、iOS、macOS、Windows 四端都接了系统分享菜单，见[更新日志](https://localsend.org/changelog)的 v1.2.0、v1.3.0、v1.16.0、v1.18.0。Taildrop 在 macOS 用右键的分享菜单，在 Android 用系统的分享按钮，见[文档](https://tailscale.com/docs/features/taildrop)。NearDrop、PairDrop、Warpinator 的 Android 端也有。这是查到的同类里最普遍的一项。
- 做法（Android，已实现）：已配对的设备有多台时进当前选中的会话，和 Mac 上把文件拖到 Dock 图标一致。选中的不是想发的那台时，要删掉附件，换个会话重新分享。
- 目标（Mac）：在访达里对文件用右键菜单发给 RemoteSync，文件进当前会话的待发送附件。做法在分享扩展和服务菜单之间选。分享扩展要改 `mac/build.sh` 的组包方式，这一点没有验证过。
- 可以复用：Android 的 `AppViewModel.addAttachments` 已经能把一组 `Uri` 拷进待发送目录。Mac 的 `AppModel.attach(urls:to:)` 同理。
- 要先定（Mac）：扩展和主应用怎么共用已配对的设备，要不要开沙盒。
- Android 待真机验收。实现时平板没连 adb，下面五条都没在真机上跑过：
  1. 在相册里对一张图点分享，面板里出现 RemoteSync。选它以后应用打开到会话，图片在待发送附件里，这时 Mac 上还没有东西。点发送，Mac 收到。
  2. 分享一段文字，文字出现在输入框里。
  3. 分享以后转屏，再退到后台、从最近任务回来，附件都没有重复。
  4. 双栏时右侧停在设置页，连着分享两次，两次都回到会话页。
  5. 一台设备都没配对时，提示「还没有已配对的设备，先添加设备再分享」。
- 验收（Mac）：在访达里右键一个文件发给 RemoteSync，另一端收到。做的时候补进 `README.zh-CN.md` 的联调验收。Android 的那一步已经是联调验收的第 11 步。

### F2 文字里的链接可点

- 现状（2026-12-08）：两端已实现，只差真机验收。认网址的口径在 SPEC §5.5，Mac 在 `RemoteSyncCore` 的 `Links.swift`，Android 在 `data` 的 `Links.kt`，两端的单测是同一组用例。Mac 的气泡把网址拼成带 `.link` 的 `AttributedString` 交给 `Text`，Android 用 `LinkAnnotation`，点了交给系统打开。联调验收里是第 13 步。
- 没有照原计划用 `NSDataDetector`。2026-12-08 在 macOS 27.2 上实测，它把裸域名、邮箱、`ftp:`、`file:` 和自定义方案都认成链接，Android 那边对不齐；网址后面不加空格直接接中文时，中文被吞进主机，`中文https://example.com中文` 认出的链接打不开。现在两端各写一份同样的规则。
- 待真机验收，下面都没有在真机上跑过。已经验过的有：两端认出的范围，Android 上点了交给系统的地址，两端两种气泡里链接的样子。
  1. Mac 的文字气泡开着文字选择，点链接是不是直接打开，点了交给系统的地址对不对。
  2. 两端发出的气泡里链接认不认得出来。都是和正文同色的字加下划线。
  3. 没有浏览器能打开时，Android 提示「没有能打开这个链接的应用」。
- 同类：KDE Connect 和 Pushbullet 把链接当单独的消息类型。我们不用加类型，在文字里认出链接就够。
- 验收：发一条带网址的文字，两端点它都用默认浏览器打开。长链接折行以后整条都能点。

### F3 删除单条消息、清空会话

- 现状：只有「移除设备」会清记录，它把会话和收到的文件一起删掉，见 Mac 的 `AppModel.removePeer` 和 Android 的 `AppViewModel.removePeer`。发错的消息只能留着。
- 同类：Feem 有一键清除会话，消息 48 小时自动销毁，见 [feem.io](https://feem.io)。
- 做法：Mac 在消息上点右键，Android 长按消息，菜单里放「删除」。侧栏和设备列表的菜单里放「清空会话」，点之前确认。删收到的文件时连文件一起删。
- 要先定：Android 现在长按设备直接弹「移除」，要改成菜单。要不要像 Feem 那样限时自动清理。
- 验收：删一条文字，删一条收到的文件（文件也从磁盘上消失），清空一个会话。另一端的记录不受影响。重启应用后没有回来。

## 其次

这一组也贴合定位。有的要动发送层的代码，有的要先做小的设计决定，所以排在后面。

### F4 传输速度和剩余时间

- 现状：`TransferProgress.fractions` 只存比例。Mac 的 `UploadDelegate` 和 Android 的 `PeerClient.sendFile` 都只把比例往上报，字节数和时间留在原地。界面上只有百分比。
- 做法：进度回调把已传的字节数一起上报，`Sender` 记下时间算速度，文件气泡显示速度和大约还要多久。多个文件一起发时可以再加一个总进度。
- 验收：传一个大文件，速度稳定显示，传完以后不残留。

### F5 中途取消发送

- 现状：`Sender` 没有取消。Mac 的 `UploadTask.run` 不响应任务取消，Android 的 `PeerClient.exchange` 只在结束时断开。
- 已有的保证：接收端对传了一半的文件不落记录，临时文件会清掉，见 SPEC §3.4。所以发送端中途断开是安全的。
- 要先定：取消以后这条消息是消失，还是留一条「已取消」。
- 验收：传一个大文件时点取消。接收端不出现这条文件，临时目录里没有残留，发送端能接着发别的。

### F6 Android 通知上的操作按钮

- 现状：Android 的新消息通知只能点开进会话，见 `Notifications.showMessage`。Mac 的提示条已经有「复制」和「打开」，Android 这边是对齐它。同类的做法这次没有查。
- 做法：文字通知加「复制」，文件通知加「打开」。再进一步是在通知里直接回复。
- 验收：Android 在后台时收到一条文字，在通知上点复制，剪贴板里是全文。收到一个文件，点打开能弹出打开方式。

### F7 粘贴截图或图片直接发

- 现状：两端的输入框都只收文字。
- 同类：PairDrop 可以粘贴文件或文字，再选接收方，见 [README](https://github.com/schlagmichdoch/PairDrop)。
- 做法：Mac 上剪贴板里是图片时，按 ⌘V 把它存成 PNG 放进待发送附件，走现有的文件发送。Android 处理输入法粘贴进来的图片 `Uri`，交给 `addAttachments`。Mac 用 SwiftUI 的 `onPaste` 还是接管粘贴命令，动手时验证哪个可行。
- 范围：改 v1 范围，SPEC §1 里的「图片直接粘贴」。不改协议。

### F8 一键发送剪贴板

- 现状：没有。
- 同类：KDE Connect 在 Android 10 起有通知栏按钮，Android 14 起有快捷磁贴，见[用户手册](https://userbase.kde.org/KDEConnect)。
- 做法：Android 加一个快捷磁贴，或者在常驻的「正在接收」通知上加按钮。Mac 在菜单栏菜单里加「发送剪贴板」。文字和文件都支持。
- 要先定：已配对的设备有多台时怎么选。

### F9 设备改名

- 现状：名称取自配对时对方报上来的 `deviceName`，两端都在调用 `PeerStore.upsert` 的地方写入。两端都没有改名入口。
- 同类：PairDrop 的配对可以改名。
- 做法：Mac 侧栏的右键菜单和 Android 设备的长按菜单里放「改名」。
- 要先定：重新配对时对方报来的名称要不要覆盖自己改的。

## 再次

这一组要改 v1 的范围，或者要先做设计决定。

### F10 发送文件夹

- 现状：Mac 选文件时不能选文件夹，拖进来的文件夹会提示先压缩，见 `AppModel.attach` 抛出的 `SenderError.folderUnsupported`。Android 用 `OpenMultipleDocuments`，同样选不了文件夹。
- 同类：LocalSend 递归发送文件夹并保留嵌套路径，见更新日志的 v1.9.0。Warpinator 可以发整个目录。
- 做法：第一步可以发送前压成一个 zip，当成普通文件发，协议不用动。要保留目录结构，就得给 `FileMeta` 加相对路径字段，那是改协议。
- 范围：改 v1 范围，SPEC §1 里的「文件夹打包」。

### F11 多个文件合成一条消息

- 现状：一次选多个文件，每个文件各成一条消息，接收端也是各一条。见两端发送输入内容的地方，Mac 是 `AppModel.sendDraft`，Android 是 `AppViewModel.send`。
- 同类：PairDrop 一次发多个文件，接收时自动打包成 ZIP。LocalSend 一次传输可以带多个文件。
- 做法：和 F10 共用一套。压成一个 zip 发，协议不用动。要在一条消息里保留多个文件，就得改协议。
- 范围：改 v1 范围，SPEC §1 里的「多条文件合并成一条消息」。

### F12 设备列表显示在线状态

- 现状：只有 Mac 的「添加设备」弹窗列出在线和离线，它读 `tailscale status --json`。配对以后的设备列表不显示，Android 完全没有。
- 同类：LocalSend 列出当前在线的设备。
- 要先定：Tailscale 节点在线不等于 RemoteSync 在运行。显示「在线」，还是显示「最近一次联系上的时间」。Android 读不到 `tailscale status`，只能定期请求对方的 `/v1/info`。

## 可不做

每一项都有具体的原因，写在该项的「评价」里。有人要的时候再做。

### F13 接收前确认，或自动接收可选

- 现状：收到即存，没有开关。
- 同类：LocalSend 对收藏的设备自动接收，其余要确认。Warpinator 默认要批准。Taildrop 直接进下载目录。
- 评价：每个对端都是用户亲手点过「同意」配对的，又有令牌和来源地址两道检查。这项能防的是已配对的设备误发，价值不大。这是推断。
- 范围：改协议。接收端要能告诉发送方「在等对方确认」。

### F14 对方不装 RemoteSync 也能收

- 同类：LocalSend 可以生成浏览器链接，见更新日志的 v1.9.0。PairDrop 本身是网页。Feem WebShare 用浏览器加 PIN 码接收。Send Anywhere 的链接用浏览器打开就能下载。
- 做法：发送方起一个临时的下载地址，带一次性的凭证。
- 评价：接收端只接受 Tailscale 网段内的连接，见 SPEC §3.1，所以对方的浏览器要在 tailnet 里的设备上打开。它只在发给没装 RemoteSync 的电脑时有用，价值有限。这是推断。
- 范围：改协议，新增端点。

### F15 命令行

- 现状（2026-12-06）：给 AI 用的入口已经做了，走的是 MCP 而不是命令行，见 SPEC §4.4 和 `README.zh-CN.md` 的「让 AI 代发」。当时卡住的「本机进程直接调用会被接收端拒」也解决了：应用进程里多了一条只绑 `127.0.0.1` 的回环通道，令牌和端口记在数据目录的 `control.json` 里。命令行本身仍然没有。
- 同类：LocalSend 有独立的命令行工具，能发文字、文件和目录。Taildrop 在 Linux 上用 `tailscale file cp`。[tailcat](https://github.com/tailscale/tailcat) 是 Tailscale 官方的纯命令行工具。
- 做法：`RemoteSync` 加几个子命令，读 `control.json`，把命令 POST 到 `/mcp`。通道、工具和等结果都是现成的，缺的只是参数解析和给人看的输出。要做的话先把「一行命令」对应到 `AgentCommand` 这一层，别再开第二套协议。
- 评价：AI 代发已经由 MCP 覆盖，命令行剩下的用处是写脚本和不依赖 MCP 客户端。有人要的时候再做。这是推断。
- 范围：改 v1 范围，SPEC §1 里的「CLI」。
- Android 那一端用不上。

### F22 AI 代发的长传输体验

- 现状（2026-12-06）：`send_file` 等对方收完才返回，等多久由 MCP 客户端的 `timeoutMs` 决定。ZCode 默认 30 秒，走中继传大文件会超时。超时后传输照常进行，消息在会话里，但 AI 拿不到结果。没有进度通知，取消通知也不生效，原因见 SPEC §4.4。
- 做法：`send_file` 入队就返回消息 ID，另给一个按消息 ID 查发送状态的工具。或者让转发进程支持服务器到客户端的通知，把传输进度推给 AI。
- 验收：走慢链路传一个 100 MB 的文件。AI 先拿到「已入队」，稍后查到「已送达」。

### F16 断点续传

- 现状：失败后点「重试」是从头传，见 `Sender.retry`。应用重启后 `requeueInterrupted` 也是从头传。
- 同类：Taildrop 失败后 1 小时内可以续传，Mac 和 iOS 作接收端时不支持。Feem 也支持。
- 做法：接收端要能从偏移量接着写，发送端要把已传的偏移量存下来。两端都要动，是这份清单里最重的一项。
- 范围：改协议。

## 不建议做

F17 到 F20 是 KDE Connect、Pushbullet、手机连接这一类「连接套件」的功能，偏离了「互发文字与文件」的定位。

| 编号 | 功能 | 谁有 | 理由 |
| --- | --- | --- | --- |
| F17 | 剪贴板同步，一端复制另一端直接能贴 | KDE Connect、Pushbullet | 剪贴板里常有密码。LocalSend 和 Taildrop 的文档里都没有这一项。我的理解是 Android 10 起应用只有在前台才能读剪贴板，KDE Connect 因此改用通知栏按钮，动手前查官方文档确认。 |
| F18 | 通知同步 | KDE Connect、Pushbullet | 要申请读取全部通知的权限。 |
| F19 | 在电脑上回短信 | KDE Connect、Pushbullet、手机连接 | 要短信权限，偏离定位。 |
| F20 | 手机当触摸板和键盘、媒体控制、找手机 | KDE Connect | 遥控和媒体控制偏离定位。找手机比较轻，要做就单独拎出来，新增一个让对端响铃的端点。 |

F21 是给 iOS、Windows、Linux 新开一端。协议是明文 HTTP 加 JSON，新的一端照 SPEC §3 实现就能互通。LocalSend、KDE Connect、Feem、LANDrop 都有 iOS 客户端。这是新开一端而不是加功能，先把现有两端的验收收口。

## 不算差距，不用补

历史搜索和已读回执。LocalSend 的更新日志和 PairDrop 的文档里都没有这两项，SPEC §1 也写明不做。

## 顺带发现的疑点

Mac 的 `RemoteSyncApp.swift` 里 `application(_:open:)` 处理「文件拖到 Dock 图标」，但 `Info.plist` 没有声明文档类型，这条路径可能不会被系统触发。2026-12-05 没有实测。验证的方法是把一个文件拖到 Dock 的 RemoteSync 图标上，看图标接不接受拖放，应用有没有把它放进待发送附件。不接受的话，要么在 `Info.plist` 里声明 `CFBundleDocumentTypes`，要么删掉这段代码。

## 界面上还没改的

- Mac 会话页每来一条新消息都滚到底，不管人是不是正在往上翻，见 `mac/Sources/RemoteSync/ChatView.swift` 里 `onChange(of: messages.count)`。Android 那边 2026-12-05 改成了只在本来就在底部、或者新来的一条是自己发的时才跟。Mac 要改得读滚动位置，离屏渲染的 `ScrollView` 滚不动，得等能上真机时做。这一条是读代码得出的，没有实际操作过。
- Android 只有深色一套，取值都在 `ui/Theme.kt` 的 `Palette` 和 SPEC §5.2。2026-12-06 做毛玻璃版时声明「先只做深色，浅色以后再说」，这是我提的默认，用户没有另说。要做的话得先在 SPEC §5.2 补浅色的取值，再让 `Palette` 跟随 `isSystemInDarkTheme()`。玻璃的底、高光和 Haze 的着色在浅色下都要另调，系统栏图标也要跟着切。

## 对照过的产品

| 产品 | 定位 | 对「Mac 加 Android」 | 来源 |
| --- | --- | --- | --- |
| LocalSend | 局域网互传，文件、文件夹、文字 | 适用 | [README](https://github.com/localsend/localsend)、[更新日志](https://localsend.org/changelog) |
| PairDrop | 浏览器里的互传，可跨网 | 适用 | [README](https://github.com/schlagmichdoch/PairDrop) |
| LANDrop | 局域网互传，已闭源 | 适用 | [README](https://github.com/LANDrop/LANDrop) |
| Warpinator | Linux Mint 的局域网互传 | 没查到 Mac 版 | [README](https://github.com/linuxmint/warpinator) |
| Feem | 商业闭源，互传加聊天 | 适用 | [官网](https://feem.io) |
| Taildrop | Tailscale 自带的文件互传 | 适用 | [文档](https://tailscale.com/docs/features/taildrop) |
| KDE Connect | 设备连接套件 | 适用，Mac 有官方版 | [用户手册](https://userbase.kde.org/KDEConnect) |
| Pushbullet | 经服务器中转的推送和通知镜像 | 官方下载页没有列 Mac 客户端 | [API 文档](https://docs.pushbullet.com/) |
| NearDrop | Mac 上接收 Quick Share 的第三方工具 | 适用，限同一 Wi-Fi | [README](https://github.com/grishka/NearDrop) |
| Send Anywhere | 靠 6 位数字或链接传文件 | 适用 | [帮助页](https://support.send-anywhere.com/hc/en-us) |
| Syncthing | 文件夹同步，没有聊天 | 适用，Android 官方应用已停更 | [官网](https://syncthing.net/) |
| 小米互联服务 | 小米的跨设备互联 | Mac 版要 Apple 芯片 | [官网](https://hyperos.mi.com/continuity) |
| 荣耀互联 | 荣耀的跨设备互联 | 适用，没有复核 | [官网](https://www.honor.com/cn/tech/connect) |
| tailcat | Tailscale 官方的命令行工具，含文件传输 | 没有列 Android | [README](https://github.com/tailscale/tailcat) |
| Tailchat | tailnet 上的开源聊天，没写文件传输 | 适用 | [README](https://github.com/cylonix/tailchat) |
| AirDrop、通用剪贴板、接力 | 苹果设备之间 | 不适用，只支持苹果设备 | [苹果支持](https://support.apple.com/en-us/102430) |
| Quick Share | Google 的近场互传 | 没有官方 Mac 客户端 | [帮助页](https://support.google.com/android/answer/9286773) |
| 手机连接 | Windows 与手机的协同 | 不适用，[官方页](https://www.microsoft.com/en-us/windows/sync-across-your-devices)写明 macOS 不可用 | 同左 |
| Samsung Flow | 三星手机与 Windows 电脑 | 不适用，只支持 Windows | [官网](https://www.samsung.com/us/support/owners/app/samsung-flow) |
| 华为多屏协同 | 华为手机与华为电脑 | 不适用，只支持 Windows | [官网](https://consumer.huawei.com/cn/support/huaweishareonehop) |
