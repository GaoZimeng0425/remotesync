import Foundation
import Testing
@testable import TestScratch

/// 临时目录的清理本身。造几个目录放在真的临时目录里，名字用测试自己的前缀，清完各删各的
@Suite struct TestScratchTests {
    private static func fixture(_ name: String, age: TimeInterval = 0) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if age > 0 {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        return url
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    @Test func aDirectoryRecordsTheProcessThatMadeIt() throws {
        let url = TestScratch.make("RemoteSyncScratch")
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(Self.exists(url))
        #expect(TestScratch.owner(of: url.lastPathComponent) == ProcessInfo.processInfo.processIdentifier)
    }

    @Test func theOwnerIsReadFromTheName() {
        #expect(TestScratch.owner(of: "RemoteSyncTests-pid4242-7E57-4F1A-9B3C-2D6E8A0C1F22") == 4242)
        #expect(TestScratch.owner(of: "RemoteSyncTests-7E574F1A-9B3C-4F1A-9B3C-2D6E8A0C1F22") == nil)
        #expect(TestScratch.owner(of: "remotesync-pasted-7E574F1A") == nil)
    }

    @Test func sweepRemovesWhatEndedProcessesAndOldRunsLeft() throws {
        // 起一个子进程等它退出，拿一个肯定不在了的进程号
        let child = Process()
        child.executableURL = URL(filePath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        let ended = try Self.fixture("RemoteSyncFixture-pid\(child.processIdentifier)-\(UUID().uuidString)")
        let old = try Self.fixture("RemoteSyncFixture-\(UUID().uuidString)", age: 2 * 60 * 60)
        let mine = try Self.fixture("RemoteSyncFixture-pid\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
        let fresh = try Self.fixture("RemoteSyncFixture-\(UUID().uuidString)")
        defer {
            for url in [ended, old, mine, fresh] {
                try? FileManager.default.removeItem(at: url)
            }
        }

        TestScratch.sweep()

        #expect(!Self.exists(ended))
        #expect(!Self.exists(old))
        #expect(Self.exists(mine))
        #expect(Self.exists(fresh))
    }

    @Test func aRunningProcessIsToldApartFromAnEndedOne() {
        #expect(TestScratch.isRunning(ProcessInfo.processInfo.processIdentifier))
        // 1 是 launchd，一直在，但属于别的用户，kill 报 EPERM
        #expect(TestScratch.isRunning(1))
        // 系统给不出这么大的进程号
        #expect(!TestScratch.isRunning(Int32.max))
    }
}
