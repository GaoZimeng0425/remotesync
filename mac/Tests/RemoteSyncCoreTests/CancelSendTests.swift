import Darwin
import Foundation
import Testing
@testable import RemoteSyncCore

/// 只接连接、一个字节都不读的假对端，对方的写会卡在半路
private final class SilentPeer: @unchecked Sendable {
    private let listener: Int32
    let port: Int

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        // 接收缓冲放大一点，对方一定收得下头几个进度点
        var receiveBuffer = 1 << 20
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &receiveBuffer, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in
            getsockname(fd, UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: sockaddr.self), &length)
        }
        guard bound == 0, named == 0, listen(fd, 1) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        listener = fd
        port = Int(UInt16(bigEndian: address.sin_port))
    }

    /// 接下一条连接。对方一直不来就超时抛错
    func accept() throws -> Int32 {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            let peer = Darwin.accept(listener, nil, nil)
            if peer >= 0 {
                // 接下来的连接继承了不阻塞，读的时候要挡得住
                _ = fcntl(peer, F_SETFL, fcntl(peer, F_GETFL) & ~O_NONBLOCK)
                return peer
            }
            guard errno == EAGAIN || errno == EWOULDBLOCK else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            usleep(10_000)
        } while ContinuousClock.now < deadline
        throw TimeoutError()
    }

    /// 一直读到对方关连接。关的时候还有没读的数据，对方发来的是重置，也算关了。一直不关就超时抛错
    static func expectClosed(_ peer: Int32) throws {
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = recv(peer, &buffer, buffer.count, 0)
            if count == 0 { return }
            guard count < 0, errno != EINTR else { continue }
            let code = errno
            guard code == ECONNRESET else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            return
        }
    }

    func close() {
        _ = Darwin.close(listener)
    }
}

/// 中途取消发送（SPEC §4.3）：先删记录再停上传，接收端不落半截文件，迟到的失败不落地，取消以后还能接着发
@MainActor
@Suite struct CancelSendTests {
    private struct Env {
        let receiver: Harness
        let server: HTTPServer
        let senderRoot: URL
        let sender: Sender
        let peers: PeerStore
        let messages: MessageStore
        let peer: Peer
    }

    /// 接收方起在随机端口上。发送端有自己的一套库，接收端也按来源地址登记一条
    private func makeEnv() async throws -> Env {
        let receiver = try Harness(deviceName: "甲")
        let server = HTTPServer(routes: receiver.service.routes, options: .init(port: 0, incomingDirectory: receiver.paths.incomingDirectory, bearer: receiver.config.bearer))
        let port = try await server.start()
        let senderRoot = makeTempDirectory()
        let peers = PeerStore(fileURL: senderRoot.appending(path: "peers.json"))
        let messages = MessageStore(fileURL: senderRoot.appending(path: "messages.json"))
        let peer = Peer(name: "甲", host: "127.0.0.1", port: port, token: receiver.config.config.token)
        try peers.upsert(peer)
        try receiver.peers.upsert(Peer(name: "乙", host: "127.0.0.1", port: 1, token: Tokens.generate()))
        return Env(
            receiver: receiver,
            server: server,
            senderRoot: senderRoot,
            sender: Sender(peers: peers, messages: messages, link: { TailscaleLink(read: { nil }) }),
            peers: peers,
            messages: messages,
            peer: peer
        )
    }

    private func incomingOf(_ env: Env) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: env.receiver.paths.incomingDirectory.path)) ?? ["读不了"]
    }

    /// 512MB 的源文件。这台机器回环上传从首次进度上报到传完约 0.33 秒，取消经 waitUntil 轮询顶多十几毫秒，够十倍余量
    private func bigFile(_ name: String) throws -> URL {
        let url = makeTempDirectory().appending(path: name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        let block = Data(repeating: 0x5A, count: 8 * 1024 * 1024)
        for _ in 0 ..< 64 { try handle.write(contentsOf: block) }
        try handle.close()
        return url
    }

    @Test func cancellingAQueuedFileSendsNothing() async throws {
        let env = try await makeEnv()
        defer { Task { await env.server.stop() } }
        let fileURL = makeTempDirectory().appending(path: "排队.bin")
        try Data(repeating: 0x5A, count: 1024).write(to: fileURL)
        let id = try env.sender.sendFile(at: fileURL, to: env.peer.id)
        let message = try #require(env.messages.find(id: id))
        try env.sender.cancelSend(message)
        // 预期什么都不发生，没有状态可轮询，等发送任务跑过一轮
        try await Task.sleep(for: .milliseconds(500))

        #expect(env.messages.find(id: id) == nil)
        #expect(env.receiver.messages.find(id: id) == nil)
        #expect(incomingOf(env).isEmpty)
    }

    @Test func cancellingAMidwayFileLeavesNothingBehind() async throws {
        let env = try await makeEnv()
        defer { Task { await env.server.stop() } }
        let fileURL = try bigFile("途中.bin")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let id = try env.sender.sendFile(at: fileURL, to: env.peer.id)
        try await waitUntil { env.sender.progress.entry(for: id) != nil }
        let message = try #require(env.messages.find(id: id))
        try env.sender.cancelSend(message)
        try await waitUntil { env.sender.progress.entry(for: id) == nil }

        // 迟到的失败不落地：库里没有这条，也没有变成失败
        #expect(env.messages.find(id: id) == nil)
        // 半截文件接收端不落记录，.part 要等连接断完才清掉
        try await waitUntil { incomingOf(env).isEmpty }
        #expect(env.receiver.messages.find(id: id) == nil)
    }

    /// 对方一个字节都不读，上传卡在半路：取消要靠停掉底层任务把连接断开
    @Test func cancellingAStuckUploadClosesTheConnection() async throws {
        let env = try await makeEnv()
        defer { Task { await env.server.stop() } }
        let fileURL = makeTempDirectory().appending(path: "卡住的上传.bin")
        try Data(repeating: 0x5A, count: 8 << 20).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let silent = try SilentPeer()
        defer { silent.close() }
        // 同一地址只留一条，upsert 会把它并到已有的那条上，要用返回的那条
        let peer = try env.peers.upsert(Peer(name: "不读的对端", host: "127.0.0.1", port: silent.port, token: Tokens.generate()))
        let id = try env.sender.sendFile(at: fileURL, to: peer.id)

        // 发送要先回到主线程才起得上，接连接不能把主线程挡住
        let stuck = try await Task.detached { try silent.accept() }.value
        defer { _ = Darwin.close(stuck) }
        // 对方收下一点以后写就卡住了
        try await waitUntil { env.sender.progress.entry(for: id) != nil }
        try await Task.sleep(for: .milliseconds(500))
        let message = try #require(env.messages.find(id: id))
        try env.sender.cancelSend(message)
        // 对方一个字节都还没读，写仍然卡着，这一格清掉说明上传已经停了
        try await waitUntil(timeout: .seconds(3)) { env.sender.progress.entry(for: id) == nil }
        try await Task.detached { try SilentPeer.expectClosed(stuck) }.value
        #expect(env.messages.find(id: id) == nil)
    }

    @Test func sendingStillWorksAfterACancel() async throws {
        let env = try await makeEnv()
        defer { Task { await env.server.stop() } }
        let fileURL = try bigFile("途中.bin")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let id = try env.sender.sendFile(at: fileURL, to: env.peer.id)
        try await waitUntil { env.sender.progress.entry(for: id) != nil }
        let message = try #require(env.messages.find(id: id))
        try env.sender.cancelSend(message)
        try await waitUntil { env.sender.progress.entry(for: id) == nil }

        let maybeID = try env.sender.sendText("取消以后还能发", to: env.peer.id)
        let textID = try #require(maybeID)
        try await waitUntil { env.messages.find(id: textID)?.state == .delivered }
        #expect(env.receiver.messages.find(id: textID)?.text == "取消以后还能发")
    }

    @Test func cancellingASettledMessageOrATextChangesNothing() async throws {
        let env = try await makeEnv()
        defer { Task { await env.server.stop() } }
        let text = Message(peerID: env.peer.id, direction: .sent, kind: .text, text: "还在路上", createdAt: 1, state: .sending)
        try env.messages.append(text)
        let delivered = Message(
            peerID: env.peer.id, direction: .sent, kind: .file,
            fileName: "已送达.pdf", fileURL: FileManager.default.temporaryDirectory.appending(path: "已送达.pdf"),
            mimeType: "application/pdf", fileSize: 16, createdAt: 2, state: .delivered
        )
        try env.messages.append(delivered)

        try env.sender.cancelSend(text)
        try env.sender.cancelSend(delivered)

        #expect(env.messages.messages == [text, delivered])
    }

    /// 菜单弹出来以后文件才传完：调用方手里那份还在路上，以库里的为准，取消什么都不做
    @Test func cancellingWithAStaleCopyOfAFinishedFileChangesNothing() async throws {
        let env = try await makeEnv()
        defer { Task { await env.server.stop() } }
        let fileURL = makeTempDirectory().appending(path: "刚传完.bin")
        try Data(repeating: 0x5A, count: 1_024).write(to: fileURL)
        let id = try env.sender.sendFile(at: fileURL, to: env.peer.id)
        let queued = try #require(env.messages.find(id: id))
        try await waitUntil { env.messages.find(id: id)?.state == .delivered }

        try env.sender.cancelSend(queued)

        #expect(env.messages.find(id: id)?.state == .delivered)
        #expect(env.receiver.messages.find(id: id) != nil)
    }

    /// 取消赶在上传建起来以前：一个字节都不发
    @Test func anUploadCancelledBeforeItStartsSendsNothing() async throws {
        let env = try await makeEnv()
        defer { Task { await env.server.stop() } }
        let fileURL = makeTempDirectory().appending(path: "没发出去.bin")
        try Data(repeating: 0x5A, count: 1 << 20).write(to: fileURL)
        let meta = FileMeta(fileName: "没发出去.bin", mimeType: "application/octet-stream", fileSize: 1 << 20, createdAt: 1)
        let handle = UploadHandle()
        handle.cancel()

        await #expect(throws: URLError.self) {
            try await PeerClient(peer: env.peer, ownToken: { "" }).sendFile(meta, fileURL: fileURL, handle: handle)
        }
        #expect(env.receiver.messages.messages.isEmpty)
        #expect(incomingOf(env).isEmpty)
    }

    @Test func aFailedRecordWriteThrowsAndTheUploadKeepsGoing() async throws {
        let env = try await makeEnv()
        defer { Task { await env.server.stop() } }
        let fileURL = try bigFile("途中.bin")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let id = try env.sender.sendFile(at: fileURL, to: env.peer.id)
        try await waitUntil { env.sender.progress.entry(for: id) != nil }
        let message = try #require(env.messages.find(id: id))
        // 发送端的数据目录只读，取消要写的记录写不进盘。以 root 跑的时候权限拦不住 root，这条用例不成立
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: env.senderRoot.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: env.senderRoot.path) }

        #expect(throws: (any Error).self) { try env.sender.cancelSend(message) }
        #expect(env.messages.find(id: id) != nil)

        try await waitUntil { env.messages.find(id: id)?.state == .delivered }
        let received = try #require(env.receiver.messages.find(id: id))
        #expect(received.fileSize == Int64(512) * 1024 * 1024)
        #expect(incomingOf(env).isEmpty)
    }
}
