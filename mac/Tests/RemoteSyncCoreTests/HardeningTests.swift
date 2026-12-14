import Foundation
import Network
import Testing
@testable import RemoteSyncCore

/// 只发一半请求、或者读对方关连接前留下的字节，URLSession 做不了这些
final class RawConnection: @unchecked Sendable {
    let connection: NWConnection

    init(port: Int) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
    }

    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = Box(false)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard !resumed.value else { return }
                    resumed.value = true
                    continuation.resume()
                case .failed(let error):
                    guard !resumed.value else { return }
                    resumed.value = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            connection.start(queue: .global())
        }
    }

    func send(_ text: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(text.utf8), completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    private var buffer = Data()

    /// 长连接上按条读：读完响应头，再按 Content-Length 读够正文
    func readResponse() async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { [self] in
                while true {
                    if let response = Self.takeResponse(from: &buffer) { return response }
                    let chunk: Data? = await withCheckedContinuation { continuation in
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
                            continuation.resume(returning: data)
                        }
                    }
                    guard let chunk, !chunk.isEmpty else { return "" }
                    buffer.append(chunk)
                }
            }
            group.addTask { [self] in
                try await Task.sleep(for: .seconds(5))
                connection.cancel()
                throw TimeoutError()
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }

    private static func takeResponse(from buffer: inout Data) -> String? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
        var length = 0
        for line in head.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0].lowercased() == "content-length" { length = Int(parts[1]) ?? 0 }
        }
        let bodyStart = end.upperBound
        guard buffer.count - bodyStart >= length else { return nil }
        let bodyEnd = bodyStart + length
        let response = String(decoding: buffer[..<bodyEnd], as: UTF8.self)
        buffer.removeSubrange(..<bodyEnd)
        return response
    }

    /// 读到对方关连接为止；对方一直不关就超时
    func readToEnd() async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { [self] in
                var received = Data()
                while true {
                    let chunk: Data? = await withCheckedContinuation { continuation in
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
                            continuation.resume(returning: data)
                        }
                    }
                    guard let chunk, !chunk.isEmpty else { return received }
                    received.append(chunk)
                }
            }
            group.addTask { [self] in
                try await Task.sleep(for: .seconds(5))
                // 挂着的 receive 只认连接取消，不认任务取消
                connection.cancel()
                throw TimeoutError()
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }

    func cancel() {
        connection.cancel()
    }

    /// 只关写端（发 FIN），读的那半边照旧能用
    func closeWrite() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(content: nil, contentContext: .finalMessage, completion: .contentProcessed { _ in
                continuation.resume()
            })
        }
    }
}

@MainActor
@Suite struct UploadHardeningTests {
    private func incomingFiles(_ harness: Harness) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: harness.paths.incomingDirectory.path)) ?? []
    }

    private func startServer(
        _ harness: Harness,
        port: Int = 0,
        configure: (inout HTTPServer.Options) -> Void = { _ in }
    ) async throws -> HTTPServer {
        var options = HTTPServer.Options(port: port, incomingDirectory: harness.paths.incomingDirectory, bearer: harness.config.bearer)
        configure(&options)
        let server = HTTPServer(routes: harness.service.routes, options: options)
        _ = try await server.start()
        return server
    }

    private func uploadRequest(to port: Int, token: String?, fileName: String = "大文件.bin", byteCount: Int) throws -> URLRequest {
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)\(Endpoint.files.path)")))
        request.httpMethod = "POST"
        request.setValue(token.map { "Bearer \($0)" }, forHTTPHeaderField: "Authorization")
        let meta = FileMeta(fileName: fileName, mimeType: "application/octet-stream", fileSize: Int64(byteCount))
        request.setValue(meta.headerValue, forHTTPHeaderField: FileMeta.headerName)
        request.httpBody = Data(repeating: 0x41, count: byteCount)
        return request
    }

    private func uploadHead(token: String, byteCount: Int) -> String {
        let meta = FileMeta(fileName: "传一半.bin", mimeType: "application/octet-stream", fileSize: Int64(byteCount))
        let lines = [
            "POST \(Endpoint.files.path) HTTP/1.1",
            "Host: localhost",
            "Content-Length: \(byteCount)",
            "Authorization: Bearer \(token)",
            "\(FileMeta.headerName): \(meta.headerValue)",
        ]
        return lines.joined(separator: "\r\n") + "\r\n\r\n"
    }

    @Test func unauthorizedUploadNeverTouchesDisk() async throws {
        let host = try Harness(deviceName: "甲")
        let server = try await startServer(host)
        defer { Task { await server.stop() } }
        try host.registerPeer(host: "127.0.0.1")
        let port = try #require(server.port)

        for token in [nil, "wrong-token"] {
            let reply = try await send(try uploadRequest(to: port, token: token, byteCount: 1 << 20))
            #expect(reply.status == 401)
        }
        #expect(incomingFiles(host).isEmpty)
        #expect(host.messages.messages.isEmpty)
    }

    @Test func oversizedRejectedBodyIsDiscardedUpToTheLimitThenClosed() async throws {
        let host = try Harness(deviceName: "甲")
        let server = try await startServer(host) { $0.discardLimit = 1 << 10 }
        defer { Task { await server.stop() } }
        let port = try #require(server.port)
        let wrong = "wrong-token-wrong-token-wrong-token"

        let connection = RawConnection(port: port)
        try await connection.open()
        // 对方关连接后剩下的字节发不出去也无所谓
        try? await connection.send(uploadHead(token: wrong, byteCount: 2 << 20) + String(repeating: "a", count: 2 << 20))
        let reply = try await connection.readToEnd()
        // 断开可能先于响应送达，送达了就必须是 401
        if !reply.isEmpty {
            #expect(reply.starts(with: Data("HTTP/1.1 401".utf8)))
        }
        #expect(incomingFiles(host).isEmpty)
    }

    @Test func fileOverTheLimitIsRejectedWithoutLeftovers() async throws {
        let host = try Harness(deviceName: "甲")
        let server = try await startServer(host) { $0.maxFileBytes = 1 << 10 }
        defer { Task { await server.stop() } }
        try host.registerPeer(host: "127.0.0.1")
        let port = try #require(server.port)

        let reply = try await send(try uploadRequest(to: port, token: host.config.config.token, byteCount: 4 << 10))
        #expect(reply.status == 413)
        #expect(incomingFiles(host).isEmpty)
        #expect(host.messages.messages.isEmpty)
    }

    @Test func droppedUploadLeavesNoTemporaryFile() async throws {
        let host = try Harness(deviceName: "甲")
        let server = try await startServer(host) { $0.idleTimeout = .milliseconds(400) }
        defer { Task { await server.stop() } }
        try host.registerPeer(host: "127.0.0.1")
        let port = try #require(server.port)

        let connection = RawConnection(port: port)
        try await connection.open()
        try await connection.send(uploadHead(token: host.config.config.token, byteCount: 1_000_000) + String(repeating: "a", count: 1_000))
        try await waitUntil { incomingFiles(host).count == 1 }
        connection.cancel()
        try await waitUntil { incomingFiles(host).isEmpty }
    }

    /// 对方只关写端时读到的是正常的 EOF，不是硬断开。解析器不认请求体收完，不落记录
    @Test func halfUploadClosedGracefullyLeavesNoRecord() async throws {
        let host = try Harness(deviceName: "甲")
        let server = try await startServer(host)
        defer { Task { await server.stop() } }
        try host.registerPeer(host: "127.0.0.1")
        let port = try #require(server.port)

        let connection = RawConnection(port: port)
        try await connection.open()
        try await connection.send(uploadHead(token: host.config.config.token, byteCount: 1_000_000) + String(repeating: "a", count: 1_000))
        try await waitUntil { incomingFiles(host).count == 1 }
        await connection.closeWrite()
        let leftover = try await connection.readToEnd()
        #expect(leftover.isEmpty)
        try await waitUntil { incomingFiles(host).isEmpty }
        #expect(host.messages.messages.isEmpty)
        connection.cancel()
    }

    /// 守住 closeWrite 的含义：关的只是写端，对方的响应还读得到。不然上面那条量的是硬断开
    @Test func closingTheWriteSideKeepsTheReadSideUsable() async throws {
        let host = try Harness(deviceName: "甲")
        let server = try await startServer(host)
        defer { Task { await server.stop() } }
        try host.registerPeer(host: "127.0.0.1")
        let port = try #require(server.port)

        let connection = RawConnection(port: port)
        try await connection.open()
        try await connection.send(uploadHead(token: host.config.config.token, byteCount: 1_000) + String(repeating: "a", count: 1_000))
        try await waitUntil { host.messages.messages.count == 1 }
        // 记录落下以后响应才写出来，等它进接收缓冲
        try await Task.sleep(for: .milliseconds(200))
        await connection.closeWrite()
        let reply = try await connection.readToEnd()
        #expect(String(decoding: reply.prefix(12), as: UTF8.self) == "HTTP/1.1 200")
        connection.cancel()
    }

    @Test func stalledUploadIsClosedAfterTheIdleTimeout() async throws {
        let host = try Harness(deviceName: "甲")
        let server = try await startServer(host) { $0.idleTimeout = .milliseconds(300) }
        defer { Task { await server.stop() } }
        try host.registerPeer(host: "127.0.0.1")
        let port = try #require(server.port)

        let connection = RawConnection(port: port)
        try await connection.open()
        try await connection.send(uploadHead(token: host.config.config.token, byteCount: 1_000_000) + String(repeating: "a", count: 1_000))
        try await waitUntil { incomingFiles(host).count == 1 }
        // 跨过第一个定时窗口后继续传：定时器要重新排，停下来的那次才查得出
        try await Task.sleep(for: .milliseconds(450))
        try await connection.send(String(repeating: "b", count: 1_000))
        let leftover = try await connection.readToEnd()
        #expect(leftover.isEmpty)
        try await waitUntil { incomingFiles(host).isEmpty }
    }

    /// Android 的 HTTP 客户端会复用连接：传完文件后，下一个带请求体的请求还走这条连接
    @Test func connectionStaysUsableAfterAnUpload() async throws {
        let host = try Harness(deviceName: "甲")
        let server = try await startServer(host)
        defer { Task { await server.stop() } }
        try host.registerPeer(host: "127.0.0.1")
        let port = try #require(server.port)

        let connection = RawConnection(port: port)
        try await connection.open()
        let upload = Data(repeating: 0x41, count: 64)
        try await connection.send(uploadHead(token: host.config.config.token, byteCount: upload.count) + String(decoding: upload, as: UTF8.self))
        let uploaded = try await connection.readResponse()
        #expect(uploaded.hasPrefix("HTTP/1.1 200"))

        let json = try JSONEncoder().encode(TextPayload(id: UUID(), text: "传完文件接着发", createdAt: 1))
        let head = [
            "POST \(Endpoint.messages.path) HTTP/1.1",
            "Host: localhost",
            "Content-Type: application/json",
            "Content-Length: \(json.count)",
            "Authorization: Bearer \(host.config.config.token)",
        ].joined(separator: "\r\n") + "\r\n\r\n"
        try await connection.send(head + String(decoding: json, as: UTF8.self))
        let sent = try await connection.readResponse()
        #expect(sent.hasPrefix("HTTP/1.1 200"))
        #expect(host.messages.messages.count == 2)
    }
}

@MainActor
@Suite struct InterruptedDeliveryTests {
    private func settled(_ store: MessageStore, id: UUID) -> Bool {
        switch store.find(id: id)?.state {
        case .delivered, .failed: true
        default: false
        }
    }

    @Test func interruptedMessagesAreRedeliveredAtLaunch() async throws {
        let hostA = try Harness(deviceName: "甲")
        let serverA = HTTPServer(routes: hostA.service.routes, options: .init(port: 0, incomingDirectory: hostA.paths.incomingDirectory, bearer: hostA.config.bearer))
        let portA = try await serverA.start()
        defer { Task { await serverA.stop() } }
        hostA.service.pairApprover = ScriptedApprover(decision: true)
        let accepted = try await PeerClient.pair(host: "127.0.0.1", port: portA, announcing: LocalConfig(deviceName: "乙"))
        let peerA = Peer(name: "甲", host: "127.0.0.1", port: portA, token: accepted.token)

        let messagesB = MessageStore(fileURL: makeTempDirectory().appending(path: "m.json"))
        let peersB = PeerStore(fileURL: makeTempDirectory().appending(path: "p.json"))
        try peersB.upsert(peerA)

        // 盘上留着上次退出时的现场：两条没发完的、两条已有结果的、一条对端已被移除的
        try messagesB.append(Message(peerID: peerA.id, direction: .sent, kind: .text, text: "传到一半", createdAt: 1, state: .sending))
        try messagesB.append(Message(peerID: peerA.id, direction: .sent, kind: .text, text: "还没轮到", createdAt: 2, state: .queued))
        try messagesB.append(Message(peerID: peerA.id, direction: .sent, kind: .text, text: "早发完了", createdAt: 3, state: .delivered))
        try messagesB.append(Message(peerID: peerA.id, direction: .sent, kind: .text, text: "早失败了", createdAt: 4, state: .failed(message: "旧原因")))
        let orphan = Message(peerID: UUID(), direction: .sent, kind: .text, text: "对端没了", createdAt: 5, state: .queued)
        try messagesB.append(orphan)

        let senderB = Sender(peers: peersB, messages: messagesB, link: { TailscaleLink(read: { nil }) })
        senderB.requeueInterrupted()

        for message in messagesB.messages.prefix(2) {
            try await waitUntil { settled(messagesB, id: message.id) }
            #expect(messagesB.find(id: message.id)?.state == .delivered)
        }
        try await waitUntil { settled(messagesB, id: orphan.id) }
        #expect(messagesB.find(id: orphan.id)?.state == .failed(message: "对端已被移除"))
        #expect(hostA.messages.messages.map(\.text) == ["传到一半", "还没轮到"])
        #expect(messagesB.messages[2].state == .delivered)
        #expect(messagesB.messages[3].state == .failed(message: "旧原因"))
    }
}
