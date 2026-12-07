import Darwin
import Foundation

/// `RemoteSync --mcp` 转发进程：stdin 每行 JSON-RPC 交给运行中的应用，响应写回 stdout。
/// 端点与工具的真正处理都在应用进程里，这里只做搬运。进程模型照 Curator 在 ZCode 上已跑通的 WikiMCPForwarder。
public enum AgentForwarder: Sendable {
    public enum Outcome: Sendable, Hashable {
        /// 应用已处理：有响应体则写回；nil = 通知类消息，无回包
        case reply(String?)
        /// 应用没运行或不可达：交 fallback 应答
        case appUnavailable
    }

    /// 客户端可以把工具等待上限配到几十分钟，请求超时要远大于它
    private static let requestTimeout: TimeInterval = 86_400

    /// 读端点文件找到运行中的应用，把一行 JSON-RPC 交过去。应用没运行或不可达都是 appUnavailable。
    public static func forward(_ line: String, endpointFile: ControlEndpointFile) async -> Outcome {
        guard let endpoint = endpointFile.read(), isAlive(pid: endpoint.pid),
              let url = URL(string: "http://127.0.0.1:\(endpoint.port)\(ControlServer.mcpPath)") else {
            return .appUnavailable
        }
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(endpoint.token, forHTTPHeaderField: ControlServer.tokenHeader)
        request.httpBody = Data(line.utf8)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .appUnavailable }
            switch http.statusCode {
            case 200: return .reply(String(decoding: data, as: UTF8.self))
            case 204: return .reply(nil)
            default: return .appUnavailable
            }
        } catch {
            return .appUnavailable
        }
    }

    /// `RemoteSync --mcp` 的入口。stdin 每行先转发，应用不在时交 fallback 应答，结果写 stdout。
    /// stdin 关闭即 exit(0)。stdout 只许出现协议行，任何日志都不打。
    public static func runAndExit(endpointFile: ControlEndpointFile, fallback: AgentServer) -> Never {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            switch awaited({ await forward(trimmed, endpointFile: endpointFile) }) {
            case .reply(let reply):
                if let reply { writeLine(reply) }
            case .appUnavailable:
                if let reply = awaited({ await fallback.handle(line: trimmed) }) {
                    writeLine(reply)
                }
            }
        }
        exit(0)
    }

    /// pid 存活探测：kill(pid, 0) 成功或无权限（进程在但非本用户）都算活着
    private static func isAlive(pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// 阻塞的 stdin 循环里等一个 async 结果：信号量在回写之后才放行，有 happens-before。
    /// 必须是 detached：Task {} 会继承创建处的隔离，这个函数哪天被标成 @MainActor 就会自己等自己
    private static func awaited<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let box = ResultBox<T>()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await work()
            semaphore.signal()
        }
        semaphore.wait()
        return box.value!
    }

    private static func writeLine(_ reply: String) {
        FileHandle.standardOutput.write(Data((reply + "\n").utf8))
    }
}

private final class ResultBox<T: Sendable>: @unchecked Sendable {
    var value: T?
}
