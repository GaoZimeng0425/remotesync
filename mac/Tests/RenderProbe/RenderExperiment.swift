import AppKit
import RemoteSyncCore
import SwiftUI
import Testing
@testable import RemoteSync

// 临时实验：真实的会话页带一个附件，离屏渲一张。配合 bisect.sh 在会话页上逐个拿掉修饰符做对照。做完就删
@MainActor
struct RenderExperiment {
    @Test func experiment() throws {
        guard let raw = ProcessInfo.processInfo.environment["REMOTESYNC_RENDER_EXP"], !raw.isEmpty else { return }
        let out = URL(filePath: raw, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appending(path: "remotesync-render-exp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let model = AppModel(paths: AppPaths(root: scratch.appending(path: "data")))
        let pad = try model.peers.upsert(Peer(name: "小米平板", host: "100.64.1.8", port: 57_290, token: Tokens.generate(), platform: "android"))
        let attachment = scratch.appending(path: "会议纪要.docx")
        try Data(repeating: 0, count: 48_128).write(to: attachment)
        model.attach(urls: [attachment], to: pad.id)
        model.selectedPeerID = pad.id
        try shot("real", ChatView(peer: pad), model, out, window: false, appearance: "dark")
    }

    private func shot<V: View>(_ mode: String, _ view: V, _ model: AppModel, _ out: URL, window: Bool, appearance: String) throws {
        let hosting = NSHostingView(rootView: view
            .environment(model)
            .background(Color(nsColor: .windowBackgroundColor)))
        hosting.frame = NSRect(x: 0, y: 0, width: 660, height: 600)
        hosting.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        let deadline = Date.now.addingTimeInterval(0.8)
        while Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()
        }
        let bounds = hosting.bounds
        if let rep = hosting.bitmapImageRepForCachingDisplay(in: bounds) {
            hosting.cacheDisplay(in: bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: out.appending(path: "exp-\(mode).png"))
            }
        }
    }
}
