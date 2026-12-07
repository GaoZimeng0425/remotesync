import Foundation

public struct TailscaleDevice: Identifiable, Sendable, Hashable {
    public var key: String
    public var hostName: String
    /// 完整 MagicDNS 名；没开 MagicDNS 时为 nil
    public var dnsName: String?
    public var os: String
    public var addresses: [String]
    public var online: Bool
    public var isSelf: Bool

    public var id: String { key }

    /// MagicDNS 名的第一段，如 xiaomi-pad-9-pro-max
    public var dnsLabel: String? {
        dnsName?.split(separator: ".").first.map(String.init)
    }

    /// 连它用的地址：MagicDNS 名最稳，没有就用第一个 IP
    public var preferredHost: String {
        if let dnsName { return dnsName }
        return addresses.first ?? hostName
    }
}

public struct TailscaleStatus: Sendable {
    public let selfDevice: TailscaleDevice
    public let peers: [TailscaleDevice]
    public let magicDNSSuffix: String?

    /// 按 IP 找设备（配对时把来源 IP 换成 MagicDNS 名用）
    public func device(address: String) -> TailscaleDevice? {
        ([selfDevice] + peers).first { device in
            device.addresses.contains { NetPolicy.sameAddress($0, address) }
        }
    }

    public enum Failure: Error, Sendable {
        case executableNotFound
        case commandFailed(Int32)
        case unexpectedOutput
    }

    public static var executableCandidates: [URL] {
        [
            URL(filePath: "/usr/local/bin/tailscale"),
            URL(filePath: "/opt/homebrew/bin/tailscale"),
            URL(filePath: "/Applications/Tailscale.app/Contents/MacOS/Tailscale"),
        ]
    }

    public static func current() async throws -> TailscaleStatus {
        guard let executable = executableCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw Failure.executableNotFound
        }
        let data: Data = try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = executable
            process.arguments = ["status", "--json"]
            let stdout = Pipe()
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            try process.run()
            let output = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Failure.commandFailed(process.terminationStatus) }
            return output
        }.value
        return try parse(data)
    }

    public static func parse(_ data: Data) throws -> TailscaleStatus {
        let root: [String: Any]
        do {
            root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        } catch {
            throw Failure.unexpectedOutput
        }
        guard !root.isEmpty else { throw Failure.unexpectedOutput }
        func device(_ dict: [String: Any]?, isSelf: Bool) -> TailscaleDevice? {
            guard let hostName = dict?["HostName"] as? String else { return nil }
            let dnsName = (dict?["DNSName"] as? String).flatMap { $0.isEmpty ? nil : String($0.dropLast(1)) }
            return TailscaleDevice(
                key: (dict?["StableID"] as? String) ?? hostName,
                hostName: hostName,
                dnsName: dnsName,
                os: (dict?["OS"] as? String) ?? "",
                addresses: (dict?["TailscaleIPs"] as? [String]) ?? [],
                online: (dict?["Online"] as? Bool) ?? false,
                isSelf: isSelf
            )
        }
        guard let selfDevice = device(root["Self"] as? [String: Any], isSelf: true) else {
            throw Failure.unexpectedOutput
        }
        var peers: [TailscaleDevice] = []
        if let peerDicts = root["Peer"] as? [String: [String: Any]] {
            peers = peerDicts.values.compactMap { device($0, isSelf: false) }
        }
        // 与系统语言无关的确定顺序（中文 locale 下 localizedStandardCompare 会把中文排在前）
        peers.sort(by: { $0.hostName < $1.hostName })
        return TailscaleStatus(
            selfDevice: selfDevice,
            peers: peers,
            magicDNSSuffix: root["MagicDNSSuffix"] as? String
        )
    }
}
