import Foundation
import Testing
@testable import RemoteSyncCore

@MainActor
@Suite struct ControlEndpointFileTests {
    @Test func writesReadsAndDeletesIdempotently() throws {
        let url = makeTempDirectory().appending(path: "control.json")
        let file = ControlEndpointFile(url: url)
        #expect(file.read() == nil)
        let endpoint = ControlEndpoint(port: 45_678, token: "control-token-1234567890", pid: 123)
        try file.write(endpoint)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
        #expect(permissions.intValue == 0o600)
        #expect(file.read() == endpoint)
        file.delete()
        file.delete()
        #expect(file.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func garbageContentReadsAsNil() throws {
        let url = makeTempDirectory().appending(path: "control.json")
        let file = ControlEndpointFile(url: url)
        try Data("这不是 JSON".utf8).write(to: url)
        #expect(file.read() == nil)
        try Data(#"{"port":"不是数字"}"#.utf8).write(to: url)
        #expect(file.read() == nil)
    }

    @Test func controlFileLivesInTheDataRoot() {
        let root = makeTempDirectory()
        #expect(AppPaths(root: root).controlFile == root.appending(path: "control.json"))
    }
}

@MainActor
@Suite struct ControlServerTests {
    private static let token = "control-token-1234567890"
    private static let reply = #"{"id":1,"jsonrpc":"2.0","result":{}}"#

    private func recordingServer(recorder: LineRecorder, reply: String?) -> ControlServer {
        ControlServer(handler: { line in
            recorder.record(line)
            return reply
        }, bearer: BearerToken(Self.token))
    }

    private func mcpRequest(port: Int, token: String?, method: String = "POST", path: String = "/mcp", body: String?) throws -> URLRequest {
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)\(path)")))
        request.httpMethod = method
        if let token { request.setValue(token, forHTTPHeaderField: "X-RemoteSync-Token") }
        request.httpBody = body.map { Data($0.utf8) }
        return request
    }

    @Test func wrongOrMissingTokenIsUnauthorized() async throws {
        let recorder = LineRecorder()
        let server = recordingServer(recorder: recorder, reply: Self.reply)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        for token in [nil, "错误的令牌-1234567890"] {
            let reply = try await send(mcpRequest(port: port, token: token, body: #"{"jsonrpc":"2.0","method":"ping"}"#))
            #expect(reply.status == 401)
        }
        #expect(recorder.received.isEmpty)
    }

    @Test func authorizedCallReachesHandlerAndReturnsItsText() async throws {
        let recorder = LineRecorder()
        let server = recordingServer(recorder: recorder, reply: Self.reply)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
        let reply = try await send(mcpRequest(port: port, token: Self.token, body: line))
        #expect(reply.status == 200)
        #expect(reply.headers["content-type"] == "application/json; charset=utf-8")
        #expect(String(decoding: reply.data, as: UTF8.self) == Self.reply)
        try await waitUntil { recorder.received.count == 1 }
        #expect(recorder.received == [line])
    }

    @Test func nilReplyAnswers204() async throws {
        let recorder = LineRecorder()
        let server = recordingServer(recorder: recorder, reply: nil)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let reply = try await send(mcpRequest(port: port, token: Self.token, body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        #expect(reply.status == 204)
        #expect(reply.data.isEmpty)
        try await waitUntil { !recorder.received.isEmpty }
    }

    @Test func otherMethodsAndPathsAreNotFound() async throws {
        let recorder = LineRecorder()
        let server = recordingServer(recorder: recorder, reply: Self.reply)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let get = try await send(mcpRequest(port: port, token: Self.token, method: "GET", body: nil))
        #expect(get.status == 404)
        let wrongPath = try await send(mcpRequest(port: port, token: Self.token, path: "/v1/messages", body: "{}"))
        #expect(wrongPath.status == 404)
        #expect(recorder.received.isEmpty)
    }

    @Test func oversizedBodyIsRejectedWith413AndTheConnectionStaysUsable() async throws {
        let recorder = LineRecorder()
        let server = recordingServer(recorder: recorder, reply: Self.reply)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let body = String(repeating: "a", count: 2 << 20)
        let connection = RawConnection(port: port)
        try await connection.open()
        try await connection.send(Self.head(token: Self.token, body: body) + body)
        let response = try await connection.readResponse()
        #expect(response.hasPrefix("HTTP/1.1 413"))

        // 超限的请求没有连累连接：接着发一条正常的，照常到 handler
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
        try await connection.send(Self.head(token: Self.token, body: line) + line)
        let next = try await connection.readResponse()
        #expect(next.hasPrefix("HTTP/1.1 200"))
        #expect(recorder.received == [line])
        connection.cancel()
    }

    /// 令牌在请求头阶段就判完了，超限的未授权请求回的是 401，不会把「令牌是对的」泄露成 413
    @Test func unauthorizedOversizedBodyIs401Not413() async throws {
        let recorder = LineRecorder()
        let server = recordingServer(recorder: recorder, reply: Self.reply)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let request = try mcpRequest(port: port, token: "错误的令牌-1234567890", body: String(repeating: "a", count: 2 << 20))
        let reply = try await send(request)
        #expect(reply.status == 401)
        #expect(recorder.received.isEmpty)
    }

    @Test func unauthorizedFloodIsCutOffWithoutWaitingForTheEnd() async throws {
        let recorder = LineRecorder()
        let server = recordingServer(recorder: recorder, reply: Self.reply)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        // 声明 32 MiB 只发 20 MiB，永远等不到请求体结束。丢过上限就得回 401 关连接，readResponse 五秒超时会让用例失败
        let head = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(32 << 20)\r\n\r\n"
        let connection = RawConnection(port: port)
        try await connection.open()
        // 关连接时内核可能先发 RST，剩下的字节发不出去也无所谓
        try? await connection.send(head + String(repeating: "a", count: 20 << 20))
        let response = try await connection.readResponse()
        // 同一个 RST 也可能让 401 读不到，能确定的是没有干等，handler 也没被叫到
        #expect(response.hasPrefix("HTTP/1.1 401") || response.isEmpty)
        #expect(recorder.received.isEmpty)
        connection.cancel()
    }

    private static func head(token: String, body: String) -> String {
        [
            "POST /mcp HTTP/1.1",
            "Host: 127.0.0.1",
            "Content-Length: \(body.utf8.count)",
            "X-RemoteSync-Token: \(token)",
        ].joined(separator: "\r\n") + "\r\n\r\n"
    }
}

@MainActor
@Suite struct AgentForwarderTests {
    private static let token = "control-token-1234567890"

    private func startedServer(recorder: LineRecorder, reply: String?) async throws -> (ControlServer, Int) {
        let server = ControlServer(handler: { line in
            recorder.record(line)
            return reply
        }, bearer: BearerToken(Self.token))
        let port = try await server.start()
        return (server, port)
    }

    @Test func unreachablePortIsAppUnavailable() async throws {
        let file = ControlEndpointFile(url: makeTempDirectory().appending(path: "control.json"))
        try file.write(ControlEndpoint(port: 1, token: Self.token, pid: Int32(ProcessInfo.processInfo.processIdentifier)))
        let outcome = await AgentForwarder.forward(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, endpointFile: file)
        #expect(outcome == .appUnavailable)
    }

    @Test func deadPidSkipsTheRequestEntirely() async throws {
        let recorder = LineRecorder()
        let (server, port) = try await startedServer(recorder: recorder, reply: #"{"id":1,"jsonrpc":"2.0","result":{}}"#)
        defer { Task { await server.stop() } }
        let file = ControlEndpointFile(url: makeTempDirectory().appending(path: "control.json"))
        try file.write(ControlEndpoint(port: port, token: Self.token, pid: 2_000_000_000))
        let outcome = await AgentForwarder.forward(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, endpointFile: file)
        #expect(outcome == .appUnavailable)
        // 服务本身是好的：同一端口上手动发一条能到 handler，说明刚才确实没有发
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/mcp")))
        request.httpMethod = "POST"
        request.setValue(Self.token, forHTTPHeaderField: "X-RemoteSync-Token")
        let manual = #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#
        request.httpBody = Data(manual.utf8)
        #expect(try await send(request).status == 200)
        try await waitUntil { recorder.received.count == 1 }
        #expect(recorder.received == [manual])
    }

    @Test func forwardReachesARunningControlServer() async throws {
        let recorder = LineRecorder()
        let reply = #"{"id":1,"jsonrpc":"2.0","result":{"tools":[]}}"#
        let (server, port) = try await startedServer(recorder: recorder, reply: reply)
        defer { Task { await server.stop() } }
        let file = ControlEndpointFile(url: makeTempDirectory().appending(path: "control.json"))
        try file.write(ControlEndpoint(port: port, token: Self.token, pid: Int32(ProcessInfo.processInfo.processIdentifier)))
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
        let outcome = await AgentForwarder.forward(line, endpointFile: file)
        #expect(outcome == .reply(reply))
        try await waitUntil { recorder.received == [line] }
    }

    @Test func notificationForwardsTo204AndRepliesNil() async throws {
        let recorder = LineRecorder()
        let (server, port) = try await startedServer(recorder: recorder, reply: nil)
        defer { Task { await server.stop() } }
        let file = ControlEndpointFile(url: makeTempDirectory().appending(path: "control.json"))
        try file.write(ControlEndpoint(port: port, token: Self.token, pid: Int32(ProcessInfo.processInfo.processIdentifier)))
        let line = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
        let outcome = await AgentForwarder.forward(line, endpointFile: file)
        #expect(outcome == .reply(nil))
        try await waitUntil { recorder.received == [line] }
    }
}
