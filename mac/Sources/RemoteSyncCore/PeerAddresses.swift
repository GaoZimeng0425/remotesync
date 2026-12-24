import Foundation
import RemoteLinkCore

/// 两台设备互相报的地址怎么收、怎么排（SPEC §3.1、§4「挑地址」）
public enum PeerAddresses {
    static let limit = 8

    /// 对端报来的只收三种网里的 IP，回环和公网的丢掉，规范形式去重
    public static func accepted(_ raw: [String]) -> [String] {
        let usable = raw.compactMap { NetAddress($0)?.description }.filter { PeerChannel.of($0) != nil }
        return Array(unique(usable).prefix(limit))
    }

    /// 报来的加上实际打通的那个：来源不在它报的里面时补在最后
    static func accepted(_ raw: [String], seenAt source: String) -> [String] {
        let reported = accepted(raw)
        return accepted(Array(reported.prefix(limit - 1)) + [source] + reported.suffix(from: min(limit - 1, reported.count)))
    }

    /// 发送时的候选。Tailscale 的排前面并且只留第一个，同一条隧道问一遍就够；其余的保持原来的先后
    public static func candidates(host: String, addresses: [String]?) -> [String] {
        let all = unique([HostName.canonical(host)] + accepted(addresses ?? []))
        let isPreferred = { (address: String) in PeerChannel.of(address)?.isPreferred == true }
        return all.filter(isPreferred).prefix(1) + all.filter { !isPreferred($0) }
    }

    private static func unique(_ addresses: [String]) -> [String] {
        addresses.reduce(into: []) { kept, address in
            if !kept.contains(address) { kept.append(address) }
        }
    }
}

public extension Peer {
    /// 发给它时可以走的地址，按先后排好
    var candidates: [String] { PeerAddresses.candidates(host: host, addresses: addresses) }

    /// 按记下的地址判的渠道。此刻实际走的是哪种，问 NetworkLink
    var channel: PeerChannel? { PeerChannel.of(host: host, addresses: addresses) }
}
