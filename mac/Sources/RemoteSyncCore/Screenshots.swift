import Foundation

public extension Peer {
    /// Mac 自己不提供取截图的端点，已知对方是别的系统就不显示入口。
    /// 对方的系统不知道（platform 为 nil 或空串）时也显示，列表回了 404 才知道对方不是 Android
    var offersScreenshots: Bool {
        guard let platform, !platform.isEmpty else { return true }
        return platform.lowercased() == "android"
    }
}

/// 取截图失败时给用户看的话（SPEC §5.5）。对方明确回的 403、404 有固定的话，
/// 不问 Tailscale；其余的连接类失败要先问好 Tailscale 再把状态传进来
public enum ScreenshotText {
    private static let off = "对方设备没有允许取截图。请在对方设备打开 RemoteSync，在设置里打开「允许已配对的设备取截图」。"

    public static func listFailure(_ error: any Error, host: String, status: TailscaleStatus?) -> String {
        if isRejected(error, status: 403, code: "screenshots_off") { return off }
        if isRejected(error, status: 404) { return "对方设备不支持取截图，只有 Android 设备可以。" }
        return "没能读取截图：" + sentence(FailureText.describe(error, host: host, status: status))
    }

    public static func fetchFailure(_ error: any Error, host: String, status: TailscaleStatus?) -> String {
        if isRejected(error, status: 404) { return "没能取回这张截图：这张截图已经不在对方设备上了。" }
        if isRejected(error, status: 403, code: "screenshots_off") { return off }
        return "没能取回这张截图：" + sentence(FailureText.describe(error, host: host, status: status))
    }

    /// 对方明确拒绝的请求才看得出状态码和错误码。[code] 是 nil 时不看错误码
    private static func isRejected(_ error: any Error, status: Int, code: String? = nil) -> Bool {
        guard case let .rejected(got, gotCode, _) = error as? SendFailure else { return false }
        return got == status && (code == nil || gotCode == code)
    }

    /// 原因的末尾自己带着句号时不再加一个
    private static func sentence(_ reason: String) -> String {
        guard let last = reason.last, !"。.!！?？".contains(last) else { return reason }
        return reason + "。"
    }
}

/// 取截图浮窗的状态。读列表、缩略图和取回都走注入的闭包，时间和网络不在里面写死
@MainActor @Observable
public final class ScreenshotPicker {
    public enum Phase: Equatable, Sendable {
        case idle
        case loading
        case loaded([Screenshot])
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var thumbnails: [String: Data] = [:]
    /// 正在取回的那一张的 id
    public private(set) var fetching: String?
    public private(set) var fetchFailure: String?
    /// 刚取回成功的那一张，界面看到它就关浮窗，takeFetched() 取走并清掉
    public private(set) var fetched: String?

    private let list: @Sendable (Peer) async throws -> [Screenshot]
    private let thumbnail: @Sendable (Peer, String) async throws -> Data
    private let deliver: @Sendable (Peer, String) async throws -> UUID
    private let tailscale: @Sendable () async -> TailscaleStatus?

    public init(
        list: @escaping @Sendable (Peer) async throws -> [Screenshot],
        thumbnail: @escaping @Sendable (Peer, String) async throws -> Data,
        fetch deliver: @escaping @Sendable (Peer, String) async throws -> UUID,
        tailscale: @escaping @Sendable () async -> TailscaleStatus? = { try? await TailscaleStatus.current() }
    ) {
        self.list = list
        self.thumbnail = thumbnail
        self.deliver = deliver
        self.tailscale = tailscale
    }

    /// 打开浮窗时现读一次列表，上一次的旧状态清掉
    public func open(for peer: Peer) async {
        phase = .loading
        thumbnails = [:]
        fetching = nil
        fetchFailure = nil
        fetched = nil
        do {
            phase = .loaded(try await list(peer))
        } catch {
            phase = .failed(await ScreenshotText.listFailure(error, host: peer.host, status: status(for: error)))
        }
    }

    /// 读不到什么都不写，那一格留着灰色占位图；已经有就不再读
    public func loadThumbnail(_ screenshot: Screenshot, for peer: Peer) async {
        guard thumbnails[screenshot.id] == nil else { return }
        guard let data = try? await thumbnail(peer, screenshot.id) else { return }
        thumbnails[screenshot.id] = data
    }

    /// 点一张是取回它。一次只取一张，正在取的时候再点别的不做
    public func fetch(_ screenshot: Screenshot, for peer: Peer) async {
        guard fetching == nil else { return }
        fetching = screenshot.id
        fetchFailure = nil
        do {
            _ = try await deliver(peer, screenshot.id)
            fetched = screenshot.id
        } catch {
            fetchFailure = await ScreenshotText.fetchFailure(error, host: peer.host, status: status(for: error))
        }
        fetching = nil
    }

    public func takeFetched() -> String? {
        let taken = fetched
        fetched = nil
        return taken
    }

    /// 连接类的失败才去问 Tailscale，能把「谁没连上」说准；对方明确拒绝的失败不问
    private func status(for error: any Error) async -> TailscaleStatus? {
        guard FailureText.isConnectionTrouble(error) else { return nil }
        return await tailscale()
    }
}
