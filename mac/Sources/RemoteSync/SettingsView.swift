import AppKit
import RemoteSyncCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    @State private var deviceName = ""
    @State private var port: Int = LocalConfig.defaultPort
    @State private var showsToken = false
    @State private var confirmsRegenerate = false
    @State private var launchAtLogin = false
    @State private var message: String?

    private var hasPendingChanges: Bool {
        deviceName != model.config.config.deviceName || port != model.config.config.port
    }

    var body: some View {
        Form {
            Section("本机") {
                TextField("设备名", text: $deviceName)
                    .onSubmit { Task { await apply() } }
                LabeledContent("接收端口") {
                    HStack(spacing: 8) {
                        TextField("端口", value: $port, format: .number.grouping(.never))
                            .labelsHidden()
                            .frame(width: 100)
                            .onSubmit { Task { await apply() } }
                        Text("对方通过这个端口连接这台 Mac。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("应用修改") {
                        Task { await apply() }
                    }
                    .disabled(!hasPendingChanges)
                    Text("修改端口后会重新开始接收。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let failure = applyFailure {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("访问令牌") {
                HStack(spacing: 8) {
                    Text(showsToken ? model.config.config.token : String(repeating: "•", count: 24))
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        showsToken.toggle()
                    } label: {
                        Image(systemName: showsToken ? "eye.slash" : "eye")
                    }
                    .help(showsToken ? "隐藏令牌" : "显示令牌")
                    Button {
                        Pasteboard.copy(model.config.config.token)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .help("拷贝令牌")
                    Button("重新生成…") {
                        confirmsRegenerate = true
                    }
                }
                Text("配对时对方会自动拿到令牌，一般不用手动提供。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("接收") {
                LabeledContent("状态") {
                    Label(model.serverState.label, systemImage: model.serverState.symbol)
                }
                if case .failed(let reason) = model.serverState {
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.red)
                    Button("重试") {
                        Task { await model.restartServer() }
                    }
                }
                LabeledContent("收到的文件") {
                    Button("在访达中显示") {
                        model.revealReceivedFolder()
                    }
                }
                // 连接方式决定地址行显示什么，两行要挨着（SPEC §5.5）
                Picker("连接方式", selection: Binding(
                    get: { model.connectionMode },
                    set: {
                        if let failure = model.setConnectionMode($0) {
                            message = failure
                        }
                    }
                )) {
                    ForEach(ConnectionMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text("选飞连时，两台设备都连着飞连，或者在同一个局域网里，就能互发。换过来以后要重新扫码配对一次。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("这台 Mac 的地址") {
                    HStack(spacing: 6) {
                        Text(selfAddress)
                            .foregroundStyle(.secondary)
                        Button {
                            Pasteboard.copy(selfAddress)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .help("拷贝地址")
                        .disabled(selfAddress.isEmpty)
                    }
                }
                Text("在 Android 设备的 RemoteSync 里「添加设备」时填这个地址。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("通用") {
                Toggle("登录时启动", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        if let failure = model.setLaunchAtLogin(enabled) {
                            launchAtLogin = !enabled
                            message = failure
                        }
                    }
                Toggle("回车发送", isOn: Binding(
                    get: { model.enterToSend },
                    set: {
                        if let failure = model.setEnterToSend($0) {
                            message = failure
                        }
                    }
                ))
                Text("打开以后，输入框里按回车就发送，换行用 Shift+回车。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("提示音和 Dock 弹跳", isOn: Binding(
                    get: { model.arrivalSoundAndBounce },
                    set: {
                        if let failure = model.setArrivalSoundAndBounce($0) {
                            message = failure
                        }
                    }
                ))
                Text("关掉以后，收到消息只弹提示条，不响铃，Dock 图标也不弹跳。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 500)
        .onAppear(perform: load)
        .alert("重新生成访问令牌？", isPresented: $confirmsRegenerate) {
            Button("取消", role: .cancel) {}
            Button("重新生成", role: .destructive) {
                model.regenerateToken()
            }
        } message: {
            Text("所有已配对的设备都会失效，需要重新配对。")
        }
    }

    private var selfAddress: String {
        switch model.connectionMode {
        case .tailscale:
            model.tailscale?.selfDevice.dnsName ?? model.tailscale?.selfDevice.addresses.first ?? ""
        case .feilian:
            LocalAddresses.advertised(model.readLocalAddresses(), defaultInterface: model.readDefaultInterface()) ?? ""
        }
    }

    @State private var applyFailure: String?

    private func load() {
        deviceName = model.config.config.deviceName
        port = model.config.config.port
        launchAtLogin = model.launchAtLogin
        Task { await model.refreshTailscale() }
    }

    private func apply() async {
        applyFailure = await model.applyConfig(deviceName: deviceName, port: port)
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.serverState.label)
        Divider()
        Section("最近收到") {
            let recent = model.messages.recentlyReceived(limit: 10)
            if recent.isEmpty {
                Text("还没有收到过消息")
            }
            ForEach(recent) { message in
                Button {
                    act(on: message)
                } label: {
                    Label(
                        "\(model.peers.peer(id: message.peerID)?.displayName ?? "未知设备")：\(message.summary)",
                        systemImage: message.kind == .text ? "text.bubble" : Theme.fileSymbol(message)
                    )
                }
            }
        }
        // macOS 27 起菜单栏菜单默认不显示 SF Symbols 图标
        .labelStyle(.titleAndIcon)
        Divider()
        Button("打开 RemoteSync") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        SettingsLink {
            Text("设置…")
        }
        Divider()
        Button("退出 RemoteSync") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    /// 文字复制，文件打开
    private func act(on message: Message) {
        switch message.kind {
        case .text:
            Pasteboard.copy(message.text ?? "")
        case .file:
            if let url = message.fileURL {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
