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
    /// 最近一次在线的时刻。此刻在线，或者读不出来时是 nil
    public var lastSeen: Date? = nil
    /// 此刻在用的直连地址；空串是没有直连。在线但空闲的设备也是空，`Relay` 不是它的反面
    public var curAddr: String = ""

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
    /// 本机 Tailscale 后端的状态，`Running` 才是连着。旧版本的输出里没有这个键
    public var backendState: String? = nil

    /// 按 IP 找设备（配对时把来源 IP 换成 MagicDNS 名用）
    public func device(address: String) -> TailscaleDevice? {
        ([selfDevice] + peers).first { device in
            device.addresses.contains { NetPolicy.sameAddress($0, address) }
        }
    }

    /// 按对端记的地址找设备：MagicDNS 名不分区大小写和末尾的点，或者是它的一个 IP
    public func device(forHost host: String) -> TailscaleDevice? {
        let dots = CharacterSet(charactersIn: ".")
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: ".[]")).lowercased()
        return ([selfDevice] + peers).first { device in
            device.dnsName?.trimmingCharacters(in: dots).lowercased() == bare
                || device.addresses.contains { NetPolicy.sameAddress($0, bare) }
        }
    }

    /// `LastSeen` 是带小数秒的 UTC 时间，小数位数不固定，系统的时间格式化器不认。截掉小数部分再解析。在线时它是零值，不当成时刻
    private static func moment(_ raw: String?) -> Date? {
        guard let raw, !raw.hasPrefix("0001-01-01") else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let whole = raw.prefix(while: { $0 != "." })
        return formatter.date(from: whole.hasSuffix("Z") ? String(whole) : "\(whole)Z")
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
                isSelf: isSelf,
                lastSeen: moment(dict?["LastSeen"] as? String),
                curAddr: (dict?["CurAddr"] as? String) ?? ""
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
            magicDNSSuffix: root["MagicDNSSuffix"] as? String,
            backendState: root["BackendState"] as? String
        )
    }
}
