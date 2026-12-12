import Foundation
import Synchronization
import Testing
@testable import RemoteSyncCore

/// 会话替身：请求不出网，按测试给的应答回。init(peer:session:) 注入带替身的会话
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handler = Mutex<(@Sendable (URLRequest) -> (Int, [String: String], Data))?>(nil)
    private static let requests = Mutex<[URLRequest]>([])

    static func set(status: Int, headers: [String: String], body: Data) {
        requests.withLock { $0 = [] }
        handler.withLock { $0 = { _ in (status, headers, body) } }
    }

    static var recorded: [URLRequest] {
        requests.withLock { $0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        guard let url = request.url,
              let reply = Self.handler.withLock({ $0 })?(request),
              let response = HTTPURLResponse(url: url, statusCode: reply.0, httpVersion: "HTTP/1.1", headerFields: reply.1)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.2)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct ScreenshotClientTests {
    private let peer = Peer(name: "平板", host: "100.64.1.8", port: 57_290, token: "peer-token-0123456789-abcdefghij")
    private static let json = ["Content-Type": "application/json; charset=utf-8"]

    private func client() -> PeerClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return PeerClient(peer: peer, ownToken: { "" }, session: URLSession(configuration: configuration))
    }

    @Test func screenshotsDecodesThePageOnSuccess() async throws {
        let json = #"{"items":[{"id":"9","fileName":"b.png","mimeType":"image/png","fileSize":2,"createdAt":1733300001000,"width":10,"height":20},{"id":"8","fileName":"a.jpg","mimeType":"image/jpeg","fileSize":1,"createdAt":1733300000000,"width":1,"height":2}]}"#
        StubURLProtocol.set(status: 200, headers: Self.json, body: Data(json.utf8))
        let items = try await client().screenshots()
        #expect(items == [
            Screenshot(id: "9", fileName: "b.png", mimeType: "image/png", fileSize: 2, createdAt: 1_733_300_001_000, width: 10, height: 20),
            Screenshot(id: "8", fileName: "a.jpg", mimeType: "image/jpeg", fileSize: 1, createdAt: 1_733_300_000_000, width: 1, height: 2),
        ])
        let request = try #require(StubURLProtocol.recorded.last)
        #expect(request.url?.path == "/v1/screenshots")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(peer.token)")
    }

    @Test func rejectionCarriesStatusAndCode() async {
        StubURLProtocol.set(status: 403, headers: Self.json, body: Data(#"{"error":"screenshots_off","message":"开关关着"}"#.utf8))
        do {
            _ = try await client().screenshots()
            Issue.record("应当被拒")
        } catch let failure as SendFailure {
            #expect(failure == .rejected(status: 403, code: "screenshots_off", message: "开关关着"))
        } catch {
            Issue.record("错误类型不对：\(error)")
        }
    }

    @Test func thumbnailBytesComeBackAsIs() async throws {
        let bytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x7F, 0x00, 0x11])
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "image/jpeg"], body: bytes)
        let data = try await client().screenshotThumbnail(id: "7")
        #expect(data == bytes)
        let request = try #require(StubURLProtocol.recorded.last)
        #expect(request.url?.path == "/v1/screenshots/7/thumbnail")
        #expect(request.httpMethod == "GET")
    }

    @Test func thumbnailRejectsNonJPEGReply() async {
        StubURLProtocol.set(status: 200, headers: Self.json, body: Data("{}".utf8))
        do {
            _ = try await client().screenshotThumbnail(id: "7")
            Issue.record("应当抛错")
        } catch let failure as SendFailure {
            #expect(failure == .transport("缩略图读不出来"))
        } catch {
            Issue.record("错误类型不对：\(error)")
        }
    }

    @Test func thumbnailRejectionCarriesStatusAndCode() async {
        StubURLProtocol.set(status: 404, headers: Self.json, body: Data(#"{"error":"not_found","message":"接口不存在"}"#.utf8))
        do {
            _ = try await client().screenshotThumbnail(id: "7")
            Issue.record("应当被拒")
        } catch let failure as SendFailure {
            #expect(failure == .rejected(status: 404, code: "not_found", message: "接口不存在"))
        } catch {
            Issue.record("错误类型不对：\(error)")
        }
    }

    @Test func fetchScreenshotReturnsTheMessageID() async throws {
        let json = #"{"id":"6f9619ff-8b86-d011-b42d-00c04fc964ff"}"#
        StubURLProtocol.set(status: 200, headers: Self.json, body: Data(json.utf8))
        let got = try await client().fetchScreenshot(id: "7")
        #expect(got == UUID(uuidString: "6f9619ff-8b86-d011-b42d-00c04fc964ff"))
        let request = try #require(StubURLProtocol.recorded.last)
        #expect(request.url?.path == "/v1/screenshots/7/fetch")
        #expect(request.httpMethod == "POST")
    }

    @Test func fetchScreenshotRejectsNotFound() async {
        StubURLProtocol.set(status: 404, headers: Self.json, body: Data(#"{"error":"not_found","message":"接口不存在"}"#.utf8))
        do {
            _ = try await client().fetchScreenshot(id: "7")
            Issue.record("应当被拒")
        } catch let failure as SendFailure {
            #expect(failure == .rejected(status: 404, code: "not_found", message: "接口不存在"))
        } catch {
            Issue.record("错误类型不对：\(error)")
        }
    }
}
