# RemoteSync

[English](README.md) | **简体中文**

像聊天工具一样，在自己的 Mac 和 Android 设备之间通过 Tailscale 互发文字与文件。两端对等，每一端既能发也能收，各自保留聊天记录。

## 能做什么

- 双向互发文字和文件。文件类型不限，图片带缩略图。
- 配对一次，双方互信。配对时对方会弹出确认框。
- Mac 端是原生 SwiftUI 窗口。把文件拖进窗口就能发，关掉窗口后继续在后台接收，菜单栏图标显示接收状态。菜单里列出最近收到的内容，点一条文字就复制，点一个文件就打开。来消息时右上角弹出提示条，可以直接复制或打开。会话里的文字消息能一键复制，Mac 上鼠标悬停后出现按钮，Android 上按钮在时间戳旁边。
- Android 端是聊天式会话，平板横屏时左边设备列表、右边会话。前台服务常驻接收，熄屏也能收，来消息时有通知。在别的应用里点「分享」可以选 RemoteSync，图片、文件和文字进入当前会话的待发送，点了发送才发出。
- 只接受 Tailscale 网段内的连接，其余一律拒绝。每个请求都要带令牌。
- 给 AI 用。Mac 端内置 MCP server，AI 助手通过它列出已配对的设备、发文字、发文件。发出去的消息进会话，和手动发的一样。接法见下面「让 AI 代发」。

## 准备

两台设备登录同一个 Tailscale 网络。Android 上把 Tailscale 开关打开。

## 构建与安装

### Mac 端

```sh
zsh mac/build.sh --install
```

装进 `/Applications` 并打开。数据在 `~/Library/Application Support/RemoteSync/`，收到的文件在其中的 `Received` 目录。

不装也能直接跑。`zsh mac/build.sh` 会把应用组到 `mac/build/RemoteSync.app`。

### Android 端

本机没有 Android Studio，全程用命令行构建，再用 adb 装到设备上。手机或平板要先打开 USB 调试。

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
cd android && ./gradlew :app:assembleDebug
~/Library/Android/sdk/platform-tools/adb install -r app/build/outputs/apk/debug/app-debug.apk
```

打开应用时会申请通知权限，建议允许。扫码配对时会申请相机权限，不给也能手动填地址。它还要在后台常驻，小米等系统上要额外放行，见下面「小米设备上要保持接收」。

## 配对

配一次两边就都配好了，下面三种方式任选一种。两边都要先打开 RemoteSync，Android 那边要在前台。

**扫码**

1. Mac 点窗口工具栏上的「添加设备」，再点「显示二维码」。
2. Android 点右上角的「添加设备」，再点「扫码配对」，对准 Mac 上的二维码。
3. Mac 上弹出确认框，点「同意」。

**从 Mac 发起**

Mac 点「添加设备」，列表里会列出 Tailscale 网络里的设备。选中 Android 设备，点「发起配对」，然后在 Android 上点「同意」。列表里没有的话，在下面手动填对方的 MagicDNS 名或 Tailscale IP。

**从 Android 发起**

Android 点「添加设备」，填 Mac 的地址并发起配对，然后在 Mac 上点「同意」。地址写在 Mac 的二维码下面，也在 Mac 的设置里，点一下就能拷贝。

对方的应用不在前台时配对会失败，提示「请在对方设备打开 RemoteSync 后重试」。二维码里只有地址和设备名，不含令牌，所以扫了码对方仍然要点「同意」。

## 联调验收

1. Mac 发一条文字，Android 上一秒内出现。
2. Android 退到后台，Mac 再发一条，Android 出现通知。
3. Mac 拖一个文件进窗口，Android 上出现文件卡片，点一下弹出打开方式，选个应用能打开。
4. Android 发一条文字和一个文件，Mac 上出现，文件名和原来的一样。
5. 两边都重启应用，历史消息还在。
6. Android 扫 Mac 上的二维码发起配对，Mac 点同意后，两边都出现对方。
7. 在 Android 上填 Mac 的 MagicDNS 名（不是 IP）发起配对，Mac 点同意后，两边都出现对方。再从 Mac 发一条文字，Android 上照常出现，不提示配对已失效。
8. Mac 在后台时 Android 发一条文字，Mac 屏幕右上角弹出提示条，前台应用不变。点「复制」，找地方粘贴，贴出来的是这条文字。
9. Mac 菜单栏菜单里列出刚才那条，点一下，剪贴板里是它的全文。
10. Android 上点文字消息时间戳旁的「复制」，找地方粘贴，贴出来的是这条文字。
11. Android 在相册里对一张图片点分享，选 RemoteSync。应用打开到会话，图片在输入框上方的待发送附件里，Mac 上还没有东西。点发送，Mac 上出现这张图片。
12. AI 助手接上 RemoteSync 之后，对它说「把某个文件发到某台设备」。对方收到，Mac 的会话里出现这条文件消息。关掉 RemoteSync 应用再说一次，AI 回报「RemoteSync 没有运行」。
13. 一端发一条带网址的文字，两端的会话里点这个网址，默认浏览器打开它。网址后面不加空格直接接中文时，中文不算进网址。

接收端的协议行为不用手工点。`zsh mac/scripts/verify-app.sh` 会起真实的应用并用 curl 打一遍，38 项全过说明 Mac 的接收端和给 AI 用的入口正常；屏幕锁着时查不到到达提示条，会跳过其中 3 项，这时 35 项全过就行。跑之前要先退出开着的应用，它占着同一个端口。Android 的接收端由单测覆盖同一组用例，在电脑上跑 `cd android && ./gradlew :app:testDebugUnitTest`。装到真机上之后，`zsh android/scripts/verify-device.sh` 会对它打一遍，它只对调试包有效，一共 17 项。这台电脑已和平板配对时，「未配对的来源发消息被拒」会跳过，这时 16 项全过说明接收端正常。

## 让 AI 代发

Mac 端内置一个 MCP server。ZCode、Cursor 这类 AI 助手接上以后，说一句「把某个文件发到平板」，AI 就代你发，发出去的消息同样出现在会话里。

以 ZCode 为例，把下面这一条加进 `~/.zcode/cli/config.json` 的 `mcp.servers` 里，和已有的条目并列。字段名不能多写，多一个未知的字段整条会被丢弃。改完重开会话。

```json
"remotesync": {
  "type": "stdio",
  "command": "/Applications/RemoteSync.app/Contents/MacOS/RemoteSync",
  "args": ["--mcp"],
  "timeoutMs": 600000
}
```

- 三个工具。`list_devices` 列出已配对的设备。`send_text` 发文字。`send_file` 发文件。
- `device` 写设备名或名字的一部分，只有一台已配对的设备时可以省略。`path` 写绝对路径，开头的 `~` 可以展开。
- `send_text` 和 `send_file` 要等对方收到才返回。`timeoutMs` 是等一次调用最长多久，默认 30 秒，传大文件时不够，所以上面写成了 10 分钟。
- RemoteSync 应用没打开时，工具调用会回报「RemoteSync 没有运行」。先打开应用再试。

## 小米设备上要保持接收

- 在 RemoteSync 的设置里点「请求忽略电池优化」。或者在系统设置里把 RemoteSync 的省电策略改成「无限制」。
- 允许 RemoteSync 自启动。否则重启后要手动打开一次才开始接收。
- 在最近任务里把 RemoteSync 锁定，免得一键清理时被杀掉。

## 这一版不做的

文件夹打包、命令行工具（AI 代发走 MCP，不需要命令行）、Mac 上的分享扩展、已读回执、自动重发、历史搜索、直接粘贴图片。

## 目录

```
design/SPEC.md   需求、线协议、架构、设计规范的唯一事实源
design/BACKLOG.md 还没做的功能清单，每项带现状、做法和来源
mac/             Mac 端，SwiftPM
android/         Android 端，Gradle
AGENTS.md        给 AI 代理的工作规则，mac/ 与 android/ 下各有一份
.zcode/config.json   这个仓库自己的 ZCode 配置，注册了 RemoteSync 的 MCP server，在这个仓库里开的会话自动连上
.agents/skills/  pstack skill 集合
```

## 许可证

RemoteSync 以 [MIT 许可证](LICENSE) 发布。`.agents/skills/` 下的 pstack skill 保留自己的 MIT 条款，见 [`.agents/skills/pstack-LICENSE`](.agents/skills/pstack-LICENSE)。
