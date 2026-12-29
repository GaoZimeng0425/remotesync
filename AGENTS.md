# AGENTS.md — RemoteSync 仓库工作规则

像聊天工具一样，在自己的 Mac 与 Android 设备之间互发文字与文件。Tailscale、飞连、局域网同时可用，哪种相通走哪种，规则见 design/SPEC.md §4「挑地址」。两端对等，每一端既能发也能收。

## 目录

```
design/SPEC.md   需求、线协议、架构、设计规范的唯一事实源
design/BACKLOG.md 还没做的功能清单，每项带现状、做法和来源，加新功能前先看这里
mac/             Mac 端，SwiftPM，入口见 mac/AGENTS.md
android/         Android 端，Gradle，入口见 android/AGENTS.md
.github/workflows/ release.yml，改动进 main 后在 GitHub 上打 Release 包、做成 DMG，发到 Releases 上 tag 为 continuous 的那一条
.agents/skills/  pstack skill 集合（来自 github.com/cursor/plugins 的 pstack 插件 v0.15.2，MIT）
../remote-link/  公共库，不在本仓库里，要放在旁边。地址、网段、网卡、令牌来自它，几个应用共用，口径见 design/SPEC.md §4「公共库」
README.md        英文说明，默认版。README.zh-CN.md 是对应的中文版，两份内容对应，改一份要同步另一份
```

## 动手之前

- 改任何行为前先读 `design/SPEC.md` 对应的小节。规范与代码不一致时，先判断哪边是对的，再把两边改成一致。
- 进入 `mac/` 或 `android/` 工作前，先读那个目录下的 `AGENTS.md`。里面有那一端已验证的构建、测试与真机验证命令。
- 界面上要放控件时，先在两端找同类实现。有就复用，没有再按 SPEC §5 的设计规范做。Android 端先组装 `android/app/src/main/kotlin/dev/local/remotesync/ui/Common.kt` 里的标准件，不够用先补 SPEC §5.5 再补标准件。图标只用 SF Symbols（macOS）和 Material Icons（Android），不用 emoji。

## 跨端规则

- 协议在 SPEC §3。任何字段名、状态码、错误码的改动都按这个顺序：先改 SPEC，再改 `mac/Sources/RemoteSyncCore`，再改 `android/app/src/main` 对应的协议层，最后两端的单测都要补上同样的用例。两端不齐的改动不算完成。
- 两端的纯逻辑单测覆盖同一组用例（编解码字段名、准入网段表、地址规范化、文件名净化、令牌格式）。一端加了用例，另一端同步加。
- 测试只留核心的。一条用例挡得住这五类回归才留：两台设备之间收发不通、不该放进来的来源放进来、本地记录坏了或丢了、两端的约定对不上、给 AI 用的入口不通。挡界面、文案、截图、诊断、改名这类的不算，不加。各端留了哪些见 `mac/AGENTS.md` 和 `android/AGENTS.md` 的「测试留哪些」。
- 时间一律是 Unix 毫秒。消息 ID 一律是 UUID 字符串。
- 来源地址按规范形式比较（IPv4-mapped IPv6 还原成 IPv4，IPv6 用压缩小写，域名小写）。不要直接比字符串，双栈监听下回环来源是 `::ffff:127.0.0.1`。
- 认对端先看请求头 `X-RemoteSync-From` 里的令牌，再看来源地址；按来源地址认时同时查 `host` 与 `addresses`。按令牌认出来以后，对方在 `X-RemoteSync-Addresses` 里报了地址就整份记下，没报（旧版本）而来源地址变了就把 `host` 换成新地址，否则换网以后就找不到它。私网地址在不同的局域网里会重复，不能只凭它把两条记录并成一台。
- 同一条消息按 `id` 去重。重发必须安全。

## 代码风格

- 注释只留代码表达不了的原因，中文，一句话说清。不写复述代码的注释，不写教学式注释，不写「第一步」「第二步」这类叙述。
- 界面文案与注释用简体中文。错误信息要说出发生了什么、该怎么办，例如「请在对方设备打开 RemoteSync 后重试」。
- 不留 TODO、占位、未使用的代码。
- 回复用户时用短句。不用长破折号。每个结论带上它的证据，或者标明是实测、推断还是猜测。格式规则见 `.agents/skills/unslop/SKILL.md`。

## pstack

`.agents/skills/` 里是 pstack 全套 skill，ZCode 会从 `<repo>/.agents/skills/` 加载。常用：

- `poteto-mode`：非平凡任务的入口，按 playbook 走。
- `no-comments`：提交前审注释。
- `interrogate`：有争议的设计做多视角评审。
- `unslop`：写任何文字都适用。

其中 `setup-pstack` 以及依赖 Cursor 子代理和模型分派的部分只在 Cursor 里有效。

## 验证口径

每一端改完都要跑到绿才算完。具体命令在各端的 `AGENTS.md` 里。跨端改动还要做一次真机联调，步骤见 `README.zh-CN.md` 的「联调验收」。

## 共用工具包 `.kit/`

- 签名、装机、提交检查和 AI 护栏来自 `macos-playbook/kit`,各 Mac 项目共用。不在这里手改,用那边的 `kit.sh sync` 更新;本项目的差异写在 `kit.conf`。
- 签名只走 `.kit/sign.sh`,装机只走 `.kit/install-app.sh`:统一的苹果开发证书,签名失败就停,不换别的证书。
- 发给别人的 DMG(CI,或只加 `--dmg` 不装机)仍是 ad-hoc 签名。
