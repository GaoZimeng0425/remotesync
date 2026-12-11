import RemoteSyncCore
import SwiftUI

@main
struct RemoteSyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    private var model: AppModel { AppModel.shared }

    init() {
        // `RemoteSync --mcp` 是 MCP 客户端经 stdio 拉起的转发进程，只搬运请求，不建界面、不读消息
        if CommandLine.arguments.contains("--mcp") {
            AgentForwarder.runAndExit(
                endpointFile: ControlEndpointFile(url: AppPaths.standard().controlFile),
                fallback: AgentServer(backend: nil, version: AppModel.appVersion)
            )
        }
    }

    var body: some Scene {
        Window("RemoteSync", id: "main") {
            ContentView()
                .frame(minWidth: 680, minHeight: 460)
                .environment(model)
        }
        .defaultSize(width: 880, height: 600)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("添加设备…") { model.isAddingPeer = true }
                    .keyboardShortcut("n")
            }
            CommandGroup(after: .toolbar) {
                Button("打开接收文件夹") { model.revealReceivedFolder() }
                Toggle("窗口置顶", isOn: Binding(
                    get: { model.mainWindowFloating },
                    set: { model.setMainWindowFloating($0) }
                ))
                .keyboardShortcut("p", modifiers: [.command, .option])
            }
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
        } label: {
            Image(systemName: model.serverState.symbol)
                .help(model.serverState.label)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 关掉窗口后继续在后台接收
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in await AppModel.shared.start() }
    }

    /// 文件拖到 Dock 图标上
    func application(_ application: NSApplication, open urls: [URL]) {
        NotificationCenter.default.post(name: .filesDroppedOnDock, object: urls)
    }
}
