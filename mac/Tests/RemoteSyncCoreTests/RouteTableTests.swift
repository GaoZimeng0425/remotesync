import Foundation
import Synchronization
import Testing
@testable import RemoteSyncCore

/// 连接层的路由表（SPEC §3.2、§3.5）：业务登记端点，准入、令牌、分派、把拒绝翻成响应都由它做。
/// 和 Android 的 RouteTableTest 是同一组用例 */
@Suite struct RouteTableTests {
    private static let rightToken = "对的令牌"

    private final class Calls: Sendable {
        private let count = Mutex(0)
        func note() { count.withLock { $0 += 1 } }
        var total: Int { count.withLock { $0 } }
    }

    private struct Secret: Error {}

    private func knock(
        _ method: String = "GET",
        _ path: String = "/v1/things",
        token: String? = Self.rightToken,
        from source: String = "127.0.0.1",
        senderToken: String? = nil
    ) -> HTTPRequest {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        if let senderToken { headers["x-remotesync-from"] = senderToken }
        return HTTPRequest(method: method, path: path, headers: headers, remoteHost: source)
    }

    private func arrived(_ response: HTTPResponse) -> Bool {
        response.status == 200 && response.body == Data("到了".utf8)
    }

    private func error(_ response: HTTPResponse) throws -> ErrorResponse {
        try Wire.decode(ErrorResponse.self, from: response.body)
    }

    private func serving(_ calls: Calls = Calls()) -> RouteTable {
        var table = RouteTable(authorize: { $0 == Self.rightToken })
        table.route("GET", "/v1/things") { _, _ in
            calls.note()
            return HTTPResponse(status: 200, body: Data("到了".utf8))
        }
        return table
    }

    @Test func aRegisteredRouteIsServed() async {
        #expect(arrived(await serving().handle(knock())))
    }

    @Test func theHandlerSeesWhoKnocked() async throws {
        let seen = Mutex<RemoteHost?>(nil)
        var table = RouteTable(authorize: { _ in true })
        table.route("GET", "/v1/things", requiresToken: false) { _, remote in
            seen.withLock { $0 = remote }
            return HTTPResponse(status: 200)
        }
        _ = await table.handle(knock(senderToken: "发送方的令牌"))
        let remote = try #require(seen.withLock { $0 })
        #expect(remote.address == "127.0.0.1")
        #expect(remote.senderToken == "发送方的令牌")
    }

    @Test func anUnregisteredPathIs404AndNoHandlerRuns() async throws {
        let calls = Calls()
        let table = serving(calls)
        let response = await table.handle(knock("GET", "/v1/elsewhere"))
        #expect(response.status == 404)
        #expect(try error(response).error == "not_found")
        #expect(calls.total == 0)
    }

    @Test func theMethodHasToMatchToo() async {
        #expect(await serving().handle(knock("POST")).status == 404)
    }

    @Test func aRouteThatNeedsATokenTurnsAwayBadTokens() async throws {
        let calls = Calls()
        let table = serving(calls)
        let missing = await table.handle(knock(token: nil))
        #expect(missing.status == 401)
        #expect(try error(missing).error == "unauthorized")
        #expect(await table.handle(knock(token: "错的令牌")).status == 401)
        #expect(calls.total == 0)
    }

    @Test func aRouteThatNeedsNoTokenServesAStranger() async {
        var table = RouteTable(authorize: { _ in false })
        table.route("POST", "/v1/pair", requiresToken: false) { _, _ in HTTPResponse(status: 200, body: Data("到了".utf8)) }
        #expect(arrived(await table.handle(knock("POST", "/v1/pair", token: nil))))
    }

    @Test func aSourceTheNetworkDoesNotAdmitIs403InItsOwnWords() async throws {
        let calls = Calls()
        let table = serving(calls)
        let response = await table.handle(knock(from: "100.64.1.1"), admission: ConnectionMode.feilian.network)
        #expect(response.status == 403)
        #expect(try error(response).message == "只接受来自飞连或局域网的连接")
        #expect(calls.total == 0)
    }

    @Test func aRejectionThrownByTheHandlerBecomesItsResponse() async throws {
        var table = RouteTable(authorize: { _ in true })
        table.route("POST", "/v1/things", requiresToken: false) { _, _ in throw ProtocolError.badRequest("缺东西") }
        let response = await table.handle(knock("POST", "/v1/things", token: nil))
        #expect(response.status == 400)
        #expect(try error(response).error == "bad_request")
    }

    @Test func anyOtherErrorIs500WithoutItsDetails() async throws {
        var table = RouteTable(authorize: { _ in true })
        table.route("GET", "/v1/things", requiresToken: false) { _, _ in throw Secret() }
        let response = await table.handle(knock(token: nil))
        #expect(response.status == 500)
        #expect(try error(response).error == "internal")
    }

    @Test func theLastRegistrationOfTheSameRouteWins() async {
        var table = serving()
        table.route("GET", "/v1/things", requiresToken: false) { _, _ in HTTPResponse(status: 200, body: Data("换了人".utf8)) }
        let response = await table.handle(knock(token: nil))
        #expect(response.status == 200 && response.body == Data("换了人".utf8))
    }

    @Test func matchTellsTheServerHowToReadTheBody() {
        var table = RouteTable(authorize: { _ in true })
        table.route("GET", "/v1/info") { _, _ in HTTPResponse(status: 200) }
        table.route("POST", "/v1/messages", body: .small) { _, _ in HTTPResponse(status: 200) }
        table.route("POST", "/v1/files", body: .upload) { _, _ in HTTPResponse(status: 200) }
        #expect(table.match(method: "GET", path: "/v1/info")?.body == .empty)
        #expect(table.match(method: "POST", path: "/v1/messages")?.body == .small)
        #expect(table.match(method: "POST", path: "/v1/files")?.body == .upload)
        #expect(table.match(method: "GET", path: "/v1/files") == nil)
        #expect(table.match(method: "POST", path: "/v1/pair") == nil)
    }

    /// 方法、路径、要不要令牌、请求体长什么样，每个端点只有这一份（SPEC §3.2） */
    @Test func endpointsCarryTheirOwnRules() {
        let expected: [(Endpoint, String, String, Bool, RouteTable.BodyShape)] = [
            (.info, "GET", "/v1/info", true, .empty),
            (.pair, "POST", "/v1/pair", false, .small),
            (.messages, "POST", "/v1/messages", true, .small),
            (.files, "POST", "/v1/files", true, .upload),
            (.screenshotList, "GET", "/v1/screenshots", true, .empty),
            (.screenshotThumbnail, "GET", "/v1/screenshots/{id}/thumbnail", true, .empty),
            (.screenshotFetch, "POST", "/v1/screenshots/{id}/fetch", true, .empty),
        ]
        for (endpoint, method, path, requiresToken, body) in expected {
            #expect(endpoint.method == method, "\(endpoint)")
            #expect(endpoint.path == path, "\(endpoint)")
            #expect(endpoint.requiresToken == requiresToken, "\(endpoint)")
            #expect(endpoint.body == body, "\(endpoint)")
        }
        #expect(Endpoint.textLimit == 1 << 20)
    }

    @Test func screenshotPathsAreFilledFromTheTemplate() {
        #expect(Endpoint.screenshotThumbnail.path(id: "7") == "/v1/screenshots/7/thumbnail")
        #expect(Endpoint.screenshotFetch.path(id: "7") == "/v1/screenshots/7/fetch")
    }
}
