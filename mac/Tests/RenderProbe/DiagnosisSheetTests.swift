import AppKit
import RemoteSyncCore
import SwiftUI
import TestScratch
import Testing
@testable import RemoteSync

/// 诊断页接到 `AppModel.diagnose` 上（SPEC §5.5「设备连接诊断」）。要问外面的三处换成定死的，不碰真的 Tailscale 和网络
@MainActor
@Suite struct DiagnosisSheetTests {
    private static let refused = "对方多半没有打开 RemoteSync。请在对方设备打开 RemoteSync 后重试"
    private static let notConnected = "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试"

    /// 连对方那一步挂起，等用例放行
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var opened = false
        private var isEntered = false

        func wait() async {
            await withCheckedContinuation { continuation in
                lock.lock()
                isEntered = true
                // 已经放行过就不再挂
                if opened {
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiters.append(continuation)
                    lock.unlock()
                }
            }
        }

        /// 等到连对方那一步真的开始挂起
        func awaitEntered() async {
            let deadline = ContinuousClock.now + .seconds(5)
            while !isEntered, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        func open() {
            lock.lock()
            opened = true
            let pending = waiters
            waiters = []
            lock.unlock()
            pending.forEach { $0.resume() }
        }
    }

    private nonisolated static func status(backend: String = "Running") throws -> TailscaleStatus {
        let text = """
        {
          "BackendState": "\(backend)",
          "Self": {"ID": "s", "HostName": "mac", "DNSName": "mac.tail-net.ts.net.", "OS": "macOS", "TailscaleIPs": ["100.64.0.1"]}
        }
        """
        return try TailscaleStatus.parse(Data(text.utf8))
    }

    private func makeModel() throws -> (model: AppModel, peer: Peer) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = TestScratch.make("RemoteSyncDiagnosis")
        let model = AppModel(paths: AppPaths(root: root))
        let peer = try model.peers.upsert(Peer(name: "平板", host: "100.64.1.8", port: 57_290, token: Tokens.generate()))
        return (model, peer)
    }

    private func probes(tailscale: @escaping @Sendable () async throws -> TailscaleStatus = { try TailscaleStatus.parse(Data("{\"Self\": {\"ID\": \"s\", \"HostName\": \"mac\"}}".utf8)) },
                        connect: @escaping @Sendable (Peer, TimeInterval) async throws -> Diagnoser.Reply = { _, _ in throw URLError(.cannotConnectToHost) }) -> Diagnoser.Probes {
        Diagnoser.Probes(
            tailscale: tailscale,
            lookup: { _ in [] },
            connect: connect
        )
    }

    @Test func diagnosingFillsInFourStepsAndAVerdict() async throws {
        let (model, peer) = try makeModel()
        model.diagnosisProbes = probes(tailscale: { try Self.status(backend: "Stopped") })
        model.peerPendingDiagnosis = peer

        await model.diagnose(peer)

        #expect(model.diagnosis?.steps.map(\.outcome) == [.failed, .skipped, .skipped, .skipped])
        #expect(model.diagnosis?.verdict == Self.notConnected)
        #expect(!model.isDiagnosing)
    }

    @Test func aResultThatArrivesAfterThePageIsClosedIsDropped() async throws {
        let (model, peer) = try makeModel()
        model.peerPendingDiagnosis = peer
        // 先有一份查完的结果，再查一遍
        await model.diagnose(peer)
        #expect(model.diagnosis != nil)
        let gate = Gate()
        model.diagnosisProbes = probes(connect: { _, _ in
            await gate.wait()
            throw URLError(.cannotConnectToHost)
        })
        let running = Task { await model.diagnose(peer) }
        await gate.awaitEntered()
        #expect(model.isDiagnosing)
        // 重新检查的这一遍还没查完，上一份结果不留在页面上
        #expect(model.diagnosis == nil)

        model.peerPendingDiagnosis = nil
        gate.open()
        await running.value

        #expect(model.diagnosis == nil)
    }

    @Test func aResultForAnotherDeviceDoesNotOverwriteThePage() async throws {
        let (model, peer) = try makeModel()
        let other = try model.peers.upsert(Peer(name: "手机", host: "100.64.1.9", port: 57_290, token: Tokens.generate()))
        let gate = Gate()
        model.diagnosisProbes = probes(connect: { _, _ in
            await gate.wait()
            throw URLError(.cannotConnectToHost)
        })
        model.peerPendingDiagnosis = other
        let running = Task { await model.diagnose(peer) }
        await gate.awaitEntered()

        gate.open()
        await running.value

        #expect(model.diagnosis == nil)
    }

    @Test func outcomeSymbolsAndColorsFollowTheSpec() {
        #expect(DiagnosisSteps.symbol(.ok) == "checkmark.circle")
        #expect(DiagnosisSteps.symbol(.warning) == "exclamationmark.triangle")
        #expect(DiagnosisSteps.symbol(.failed) == "xmark.circle")
        #expect(DiagnosisSteps.symbol(.skipped) == "minus.circle")
        #expect(DiagnosisSteps.color(.ok) == Color.green)
        #expect(DiagnosisSteps.color(.warning) == Color.orange)
        #expect(DiagnosisSteps.color(.failed) == Color.red)
        #expect(DiagnosisSteps.color(.skipped) == Color.secondary)
    }

    // MARK: - 离屏渲染

    private struct Picture {
        let scale: CGFloat
        let columns: Int
        let rows: Int
        let pixels: [UInt8]

        func count(_ isKind: (Int, Int, Int) -> Bool) -> Int {
            var total = 0
            for i in stride(from: 0, to: pixels.count, by: 4) where isKind(Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2])) {
                total += 1
            }
            return total
        }
    }

    private func render(_ view: some View, name: String, until settled: () -> Bool = { true }) async throws -> Picture {
        let width: CGFloat = 520, height: CGFloat = 400
        let hosting = NSHostingView(rootView: view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor)))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.appearance = NSAppearance(named: .darkAqua)
        // 至少等 0.2 秒让版式稳定；[settled] 为假说明页面上的 .task 还在跑，等它，最多 10 秒。
        // 用 async 的 sleep 而不是转 RunLoop：.task 里那一次诊断要跳回主线程才走得完，主线程得真的空出来
        let start = ContinuousClock.now
        while true {
            try await Task.sleep(for: .milliseconds(50))
            hosting.layoutSubtreeIfNeeded()
            let now = ContinuousClock.now
            if now >= start + .seconds(10) || (now >= start + .milliseconds(200) && settled()) { break }
        }
        let bounds = hosting.bounds
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: bounds))
        hosting.cacheDisplay(in: bounds, to: rep)
        if let dir = ProcessInfo.processInfo.environment["REMOTESYNC_RENDER_DIR"], !dir.isEmpty {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try #require(rep.representation(using: .png, properties: [:])).write(to: URL(filePath: dir).appending(path: name))
        }
        let image = try #require(rep.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        drawn?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Picture(scale: CGFloat(image.width) / width, columns: image.width, rows: image.height, pixels: pixels)
    }

    /// 一步的结果，按 SPEC 的顺序
    private func diagnosis(_ outcomes: [ConnectionDiagnosis.Outcome]) async -> ConnectionDiagnosis {
        let steps = zip(ConnectionDiagnosis.StepName.allCases, outcomes).map { name, outcome in
            ConnectionDiagnosis.Step(name: name, outcome: outcome, detail: outcome == .skipped ? "前面有一步没过，没查" : "说明")
        }
        return ConnectionDiagnosis(steps: steps, verdict: "结论")
    }

    private let isGreen: @Sendable (Int, Int, Int) -> Bool = { r, g, b in g > r + 40 && g > b + 40 }
    private let isRed: @Sendable (Int, Int, Int) -> Bool = { r, g, b in r > g + 60 && r > b + 60 }
    private let isOrange: @Sendable (Int, Int, Int) -> Bool = { r, g, b in r > 200 && g > 110 && g < 190 && b < 90 }

    @Test func fourChecksShowGreenAndNothingElse() async throws {
        let picture = try await render(DiagnosisSteps(diagnosis: await diagnosis([.ok, .ok, .ok, .ok]), checking: false), name: "diagnosis_steps_ok.png")

        #expect(picture.count(isGreen) > 20)
        #expect(picture.count(isRed) == 0)
        #expect(picture.count(isOrange) == 0)
    }

    @Test func aFailedStepShowsRed() async throws {
        let picture = try await render(DiagnosisSteps(diagnosis: await diagnosis([.failed, .skipped, .skipped, .skipped]), checking: false), name: "diagnosis_steps_local_off.png")

        #expect(picture.count(isRed) > 20)
        #expect(picture.count(isGreen) == 0)
        #expect(picture.count(isOrange) == 0)
    }

    @Test func anOfflinePeerShowsOrangeAndARefusedConnectionRed() async throws {
        let picture = try await render(DiagnosisSteps(diagnosis: await diagnosis([.ok, .warning, .ok, .failed]), checking: false), name: "diagnosis_steps_offline_refused.png")

        #expect(picture.count(isGreen) > 20)
        #expect(picture.count(isOrange) > 10)
        #expect(picture.count(isRed) > 20)
    }

    @Test func checkingShowsNoOutcomeColors() async throws {
        let picture = try await render(DiagnosisSteps(diagnosis: nil, checking: true), name: "diagnosis_steps_checking.png")

        #expect(picture.count(isGreen) == 0)
        #expect(picture.count(isRed) == 0)
        #expect(picture.count(isOrange) == 0)
    }

    /// 整页的样子留一张图给人看。上面按钮用的是强调色，跟这台机器的系统设置走，所以颜色只在上面的四步上数
    @Test func theWholeSheetRenders() async throws {
        let (model, peer) = try makeModel()
        model.diagnosisProbes = probes(tailscale: { try Self.status() })
        model.peerPendingDiagnosis = peer
        await model.diagnose(peer)

        // 页面一出现，它自己的 .task 会再查一遍，等这一遍查完再拍
        let picture = try await render(
            DiagnosisSheet(peer: peer).environment(model), name: "diagnosis_sheet.png",
            until: { !model.isDiagnosing && model.diagnosis != nil }
        )

        #expect(model.diagnosis?.verdict == Self.refused)
    }
}
