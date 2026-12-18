import Foundation
import Testing
@testable import RemoteSyncCore

private struct RecordingBackend: AgentBackend {
    let reply: String
    let commands: Box<[AgentCommand]>
    let failure: (any Error)?

    func run(_ command: AgentCommand) async throws -> String {
        commands.value.append(command)
        if let failure { throw failure }
        return reply
    }
}

/// 响应里的键按 .sortedKeys 排：error < id < jsonrpc < result，字面值照这个序写
@MainActor
@Suite struct AgentServerTests {
    private static let initializeResult =
        #"{"capabilities":{"tools":{}},"instructions":"通过 RemoteSync 把文字或文件发到已配对的设备。不知道设备叫什么时先调 list_devices。device 写设备名或名字的一部分，只有一台设备时可以省略。send_text 和 send_file 要等对方收到才返回，大文件会慢。","protocolVersion":"2025-11-25","serverInfo":{"name":"remotesync","version":"0.9.0-test"}}"#

    private static let toolsList =
        #"{"tools":[{"description":"列出已配对的设备。发消息前不确定设备叫什么时先调它。","inputSchema":{"properties":{},"required":[],"type":"object"},"name":"list_devices"},{"description":"发一个文件到已配对的设备，等对方收完才返回。大文件会慢。","inputSchema":{"properties":{"device":{"description":"目标设备的名字或名字的一部分。只有一台已配对的设备时可以省略","type":"string"},"path":{"description":"文件的绝对路径，不能是文件夹","type":"string"}},"required":["path"],"type":"object"},"name":"send_file"},{"description":"发一段文字到已配对的设备，等对方收到才返回。","inputSchema":{"properties":{"device":{"description":"目标设备的名字或名字的一部分。只有一台已配对的设备时可以省略","type":"string"},"text":{"description":"要发送的文字，不能为空","type":"string"}},"required":["text"],"type":"object"},"name":"send_text"}]}"#

    private func server(reply: String = "已放入会话", failure: (any Error)? = nil, commands: Box<[AgentCommand]> = Box([])) -> AgentServer {
        AgentServer(backend: RecordingBackend(reply: reply, commands: commands, failure: failure), version: "0.9.0-test")
    }

    @Test func initializeAnswersOurProtocolVersionWithNumericId() async throws {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2026-07-28","capabilities":{},"clientInfo":{"name":"zcode","version":"1"}}}"#
        let reply = await server().handle(line: line)
        #expect(reply == #"{"id":1,"jsonrpc":"2.0","result":\#(Self.initializeResult)}"#)
    }

    @Test func initializeEchoesStringIdEvenForForeignVersion() async throws {
        let line = #"{"jsonrpc":"2.0","id":"req-1","method":"initialize","params":{"protocolVersion":"2026-07-28"}}"#
        let reply = await server().handle(line: line)
        #expect(reply == #"{"id":"req-1","jsonrpc":"2.0","result":\#(Self.initializeResult)}"#)
    }

    @Test func pingAnswersAnEmptyObject() async throws {
        let reply = await server().handle(line: #"{"jsonrpc":"2.0","id":"ping-1","method":"ping"}"#)
        #expect(reply == #"{"id":"ping-1","jsonrpc":"2.0","result":{}}"#)
    }

    @Test func toolsListIsSortedByName() async throws {
        let reply = await server().handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        #expect(reply == #"{"id":2,"jsonrpc":"2.0","result":\#(Self.toolsList)}"#)
    }

    @Test func notificationsGetNoReply() async throws {
        let lines = [
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#,
            #"{"jsonrpc":"2.0","method":"完全陌生/的通知"}"#,
        ]
        for line in lines {
            #expect(await server().handle(line: line) == nil)
        }
    }

    @Test func linesThatAreNotJSONAnswerMinus32700() async throws {
        for line in ["hello", #"{"id":"#, "[1,2"] {
            #expect(await server().handle(line: line) == #"{"error":{"code":-32700,"message":"Parse error"},"id":null,"jsonrpc":"2.0"}"#)
        }
    }

    /// ZCode 先探测 server/discover，收到方法不存在就回退到 initialize 握手
    @Test func serverDiscoverIsMethodNotFound() async throws {
        let reply = await server().handle(line: #"{"jsonrpc":"2.0","id":3,"method":"server/discover"}"#)
        #expect(reply == #"{"error":{"code":-32601,"message":"Method not found"},"id":3,"jsonrpc":"2.0"}"#)
    }

    @Test func toolCallReturnsBackendText() async throws {
        let commands = Box<[AgentCommand]>([])
        let line = #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"send_text","arguments":{"text":"你好，设备","junk":"忽略"}}}"#
        let reply = await server(reply: "已发送到 MacBook", commands: commands).handle(line: line)
        #expect(reply == #"{"id":5,"jsonrpc":"2.0","result":{"content":[{"text":"已发送到 MacBook","type":"text"}],"isError":false}}"#)
        #expect(commands.value == [.sendText(device: nil, text: "你好，设备")])
    }

    @Test func agentFailureBecomesAnErrorResult() async throws {
        let failure = AgentFailure(reason: "设备不在线，请稍后再试")
        let reply = await server(failure: failure).handle(line: #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"send_file","arguments":{"path":"/tmp/报告.pdf","device":"MacBook"}}}"#)
        #expect(reply == #"{"id":6,"jsonrpc":"2.0","result":{"content":[{"text":"设备不在线，请稍后再试","type":"text"}],"isError":true}}"#)
    }

    @Test func missingBackendExplainsTheAppIsNotRunning() async throws {
        let server = AgentServer(backend: nil, version: "0.9.0-test")
        let reply = await server.handle(line: #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"send_text","arguments":{"text":"在吗"}}}"#)
        #expect(reply == #"{"id":9,"jsonrpc":"2.0","result":{"content":[{"text":"RemoteSync 没有运行。发消息由 RemoteSync 应用完成，请先打开 RemoteSync 再重试。","type":"text"}],"isError":true}}"#)
    }

    @Test func unknownToolNamesTheTool() async throws {
        let reply = await server().handle(line: #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"delete_everything"}}"#)
        #expect(reply == #"{"error":{"code":-32602,"message":"Invalid params: 未知的工具 delete_everything"},"id":7,"jsonrpc":"2.0"}"#)
    }

    @Test func missingRequiredArgumentsAreNamed() async throws {
        let missingText = await server().handle(line: #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"send_text","arguments":{"device":"MacBook"}}}"#)
        #expect(missingText == #"{"error":{"code":-32602,"message":"Invalid params: 缺少必填参数 text：要发送的文字"},"id":10,"jsonrpc":"2.0"}"#)
        let missingPath = await server().handle(line: #"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"send_file","arguments":{}}}"#)
        #expect(missingPath == #"{"error":{"code":-32602,"message":"Invalid params: 缺少必填参数 path：文件的绝对路径"},"id":13,"jsonrpc":"2.0"}"#)
        let blankText = await server().handle(line: #"{"jsonrpc":"2.0","id":16,"method":"tools/call","params":{"name":"send_text","arguments":{"text":"  \n "}}}"#)
        #expect(blankText == #"{"error":{"code":-32602,"message":"Invalid params: 缺少必填参数 text：要发送的文字"},"id":16,"jsonrpc":"2.0"}"#)
    }
}
