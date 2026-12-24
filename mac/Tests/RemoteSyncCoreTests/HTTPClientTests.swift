import Foundation
import enum RemoteLinkCore.AccessToken
import Synchronization
import Testing
@testable import RemoteSyncCore

/// 通用的 HTTP 客户端对着通用的接收端（SPEC §4）：中间只有请求、应答和线上的错误信封，没有任何 RemoteSync 的业务。
/// 和 Android 的 HTTPClientTest 是同一组用例
@MainActor
struct HTTPClientTests {
    private struct Thing: Codable, Equatable, Sendable {
        let id: String
    }

    private nonisolated static let token = AccessToken.generate()

    /// 只登记三条业务无关的路由：回一个 JSON 的、回 403 的、收一个文件的
    private func serving() async throws -> (client: HTTPClient, stop: () async -> Void) {
        var routes = RouteTable(authorize: { _ in true })
        routes.route("GET", "/v1/things", requiresToken: false) { _, _ in .json(Thing(id: "7")) }
        routes.route("GET", "/v1/secret", requiresToken: false) { _, _ in throw ProtocolError.forbiddenNetwork("测试：不放行") }
        routes.route("POST", "/v1/upload", body: .upload) { request, _ in
            var seen = "收到文件"
            if request.uploadURL == nil { seen = "没有文件" }
            if request.headers["x-thing"] != "1" { seen = "没带头" }
            return .json(Thing(id: seen))
        }
        let server = HTTPServer(
            routes: routes,
            options: .init(port: 0, incomingDirectory: makeTempDirectory(), bearer: BearerToken(Self.token))
        )
        let port = try await server.start()
        let token = Self.token
        let client = HTTPClient(
            baseURL: { URL(string: "http://127.0.0.1:\(port)") },
            headers: { ["Authorization": "Bearer \(token)", "X-Thing": "1"] }
        )
        return (client, { await server.stop() })
    }

    /// 这台 Mac 开着系统代理时也直连对端
    @Test func theSystemProxyIsIgnored() {
        #expect(HTTPClient.makeConfiguration().connectionProxyDictionary?.isEmpty == true)
    }

    @Test func a2xxReplyIsDecoded() async throws {
        let (client, stop) = try await serving()
        defer { Task { await stop() } }
        #expect(try await client.json("GET", "/v1/things", as: Thing.self) == Thing(id: "7"))
    }

    /// 对方回的不是 2xx：状态码和错误信封里的错误码、那句话原样带走
    @Test func aRejectionCarriesTheStatusAndTheEnvelope() async throws {
        let (client, stop) = try await serving()
        defer { Task { await stop() } }
        await #expect(throws: HTTPClient.Rejected(status: 403, code: "forbidden_network", message: "测试：不放行")) {
            try await client.json("GET", "/v1/secret", as: Thing.self)
        }
        await #expect(throws: HTTPClient.Rejected(status: 404, code: "not_found", message: "接口不存在")) {
            try await client.json("GET", "/v1/nowhere", as: Thing.self)
        }
    }

    /// 正文不是错误信封时只剩状态码
    @Test func aRejectionWithoutAnEnvelopeKeepsOnlyTheStatus() {
        #expect(throws: HTTPClient.Rejected(status: 502, code: nil, message: nil)) {
            try HTTPClient.decode(Thing.self, status: 502, data: Data("<html>bad gateway</html>".utf8))
        }
    }

    /// 地址拼不出来（主机里有空格这类）时说清是地址的事；IPv6 字面量要带方括号
    @Test func anAddressThatCannotBeBuiltIsReportedAsSuch() async {
        let client = HTTPClient(baseURL: { HTTPClient.baseURL(host: "bad host", port: 1) })
        await #expect(throws: HTTPClient.Failure.badAddress) {
            try await client.json("GET", "/v1/things", as: Thing.self)
        }
        #expect(HTTPClient.baseURL(host: "fe80::1", port: 57_290) == URL(string: "http://[fe80::1]:57290"))
    }

    /// 上传带着每个请求都有的头，文件原样到对方，进度一路报到了头
    @Test func anUploadSendsTheFileAndReportsProgress() async throws {
        let (client, stop) = try await serving()
        defer { Task { await stop() } }
        let fileURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data(repeating: 0xAB, count: 300_000).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let reports = Mutex<[(sent: Int64, total: Int64)]>([])
        let reply = try await client.upload(
            "/v1/upload",
            fileURL: fileURL,
            contentType: "application/octet-stream",
            progress: { sent, total in reports.withLock { $0.append((sent: sent, total: total)) } }
        )
        #expect(try HTTPClient.decode(Thing.self, status: reply.status, data: reply.data) == Thing(id: "收到文件"))
        let last = try #require(reports.withLock { $0.last })
        #expect(last.sent == last.total)
        #expect(last.total >= 300_000)
    }
}
