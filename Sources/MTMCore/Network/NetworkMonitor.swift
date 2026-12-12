import Foundation
import Darwin
import SystemConfiguration
import CoreWLAN

public enum InterfaceKind: String, Sendable { case wifi, ethernet, vpn, other }

public struct InterfaceRate: Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let kind: InterfaceKind
    public let downBps: Double
    public let upBps: Double
    public let totalRx: UInt64   // accumulated since launch
    public let totalTx: UInt64
}

public struct NetworkSnapshot: Sendable {
    /// nil on the first sample (no baseline yet) — never a fake zero.
    public var downBps: Double?
    public var upBps: Double?
    public var sessionRx: UInt64
    public var sessionTx: UInt64
    public var interfaces: [InterfaceRate]
}

/// Interface byte counters via getifaddrs. Only *physical* interfaces (en*, pdp_ip*) are summed;
/// utun/ipsec/ppp/bridge/awdl/llw/lo are excluded so VPN traffic is never counted twice.
public final class NetworkMonitor {
    struct Raw { var rx: UInt64; var tx: UInt64 }
    private var last: [String: Raw] = [:]
    private var totals: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var lastTime: UInt64 = 0
    private var kinds: [String: InterfaceKind] = [:]
    private var kindsStamp = Date.distantPast
    public init() {}

    public func reset() { last = [:]; lastTime = 0 }

    public static func isPhysical(_ name: String) -> Bool {
        if name.hasPrefix("pdp_ip") { return true }
        guard name.hasPrefix("en"), name.dropFirst(2).allSatisfy(\.isNumber), name.count > 2 else { return false }
        return true
    }
    public static func isVPN(_ name: String) -> Bool {
        ["utun", "ipsec", "ppp", "tun", "tap", "gif"].contains { name.hasPrefix($0) }
    }

    static func counters() -> [String: Raw] {
        var out: [String: Raw] = [:]
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var count = 0
        if sysctl(&mib, 6, nil, &count, nil, 0) == 0, count > 0 {
            var buffer = [UInt8](repeating: 0, count: count)
            buffer.withUnsafeMutableBytes { raw in
                guard sysctl(&mib, 6, raw.baseAddress, &count, nil, 0) == 0 else { return }
                var pos = 0
                while pos + 4 <= count {
                    let length = Int(raw.loadUnaligned(fromByteOffset:pos,as:UInt16.self))
                    guard length >= 4, pos + length <= count else { return }
                    if raw[pos+3] == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size {
                        let info = raw.loadUnaligned(fromByteOffset:pos,as:if_msghdr2.self)
                        var name = [CChar](repeating:0,count:Int(IF_NAMESIZE))
                        if info.ifm_flags & IFF_UP != 0, if_indextoname(UInt32(info.ifm_index),&name) != nil {
                            out[String(cString:name)] = Raw(rx:info.ifm_data.ifi_ibytes,tx:info.ifm_data.ifi_obytes)
                        }
                    }
                    pos += length
                }
            }
            if !out.isEmpty { return out }
        }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return out }
        defer { freeifaddrs(head) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            guard let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  (cur.pointee.ifa_flags & UInt32(IFF_UP)) != 0,
                  let data = cur.pointee.ifa_data else { continue }
            let name = String(cString: cur.pointee.ifa_name)
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            out[name] = Raw(rx: UInt64(d.ifi_ibytes), tx: UInt64(d.ifi_obytes))   // Compatibility fallback.
        }
        return out
    }

    public func sample() -> NetworkSnapshot {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let cur = Self.counters()
        refreshKinds()
        let dt = lastTime == 0 ? 0 : Double(now - lastTime) / 1e9
        var rates: [InterfaceRate] = []
        var down = 0.0, up = 0.0
        for (name, c) in cur {
            var dRx: UInt64 = 0, dTx: UInt64 = 0
            if let p = last[name] { dRx = c.rx >= p.rx ? UInt64(c.rx - p.rx) : 0; dTx = c.tx >= p.tx ? UInt64(c.tx - p.tx) : 0 }   // A decreasing counter establishes a new baseline.
            var t = totals[name] ?? (0, 0)
            t.rx += dRx; t.tx += dTx; totals[name] = t
            let rx = dt > 0 ? Double(dRx) / dt : 0, tx = dt > 0 ? Double(dTx) / dt : 0
            let kind = Self.isVPN(name) ? InterfaceKind.vpn : (kinds[name] ?? .other)
            rates.append(InterfaceRate(name: name, kind: kind, downBps: rx, upBps: tx, totalRx: t.rx, totalTx: t.tx))
            if Self.isPhysical(name) { down += rx; up += tx }
        }
        last = cur; lastTime = now
        let phys = totals.filter { Self.isPhysical($0.key) }.values
        return NetworkSnapshot(downBps: dt > 0 ? down : nil, upBps: dt > 0 ? up : nil,
                               sessionRx: phys.reduce(0) { $0 + $1.rx }, sessionTx: phys.reduce(0) { $0 + $1.tx },
                               interfaces: rates.sorted { $0.name < $1.name })
    }

    private func refreshKinds() {
        guard Date().timeIntervalSince(kindsStamp) > 30 else { return }
        kindsStamp = Date()
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return }
        for i in all {
            guard let bsd = SCNetworkInterfaceGetBSDName(i) as String?, let t = SCNetworkInterfaceGetInterfaceType(i) as String? else { continue }
            if t == kSCNetworkInterfaceTypeIEEE80211 as String { kinds[bsd] = .wifi }
            else if t == kSCNetworkInterfaceTypeEthernet as String { kinds[bsd] = .ethernet }
            else { kinds[bsd] = .other }
        }
    }
}

// MARK: - Connection info (IP, Wi-Fi, VPN)

public struct WiFiDetails: Sendable {
    public var ssid: String?           // nil unless Location permission is granted (macOS privacy rule)
    public var rssi: Int?
    public var txRateMbps: Double?
    public var channel: Int?
}
public struct VPNInterface: Identifiable, Sendable { public var id: String { name }; public let name: String; public let address: String? }

public struct NetworkInfo: Sendable {
    public var primaryInterface: String?
    public var kind: InterfaceKind
    public var localIPv4: String?
    public var localIPv6: String?
    public var gateway: String?
    public var linkSpeedMbps: Double?
    public var wifi: WiFiDetails?
    public var vpn: [VPNInterface]
    public var isConnected: Bool { primaryInterface != nil }
}

public enum NetworkInfoProvider {
    public static func read() -> NetworkInfo {
        var primary: String?, router: String?
        if let store = SCDynamicStoreCreate(nil, "MacThermalMonitor" as CFString, nil, nil),
           let g = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] {
            primary = g["PrimaryInterface"] as? String
            router = g["Router"] as? String
        }
        var v4: [String: String] = [:], v6: [String: String] = [:], baud: [String: UInt32] = [:]
        var head: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&head) == 0, let first = head {
            var p: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = p {
                defer { p = cur.pointee.ifa_next }
                let name = String(cString: cur.pointee.ifa_name)
                guard let a = cur.pointee.ifa_addr else { continue }
                if a.pointee.sa_family == UInt8(AF_LINK), let d = cur.pointee.ifa_data {
                    baud[name] = d.assumingMemoryBound(to: if_data.self).pointee.ifi_baudrate
                    continue
                }
                guard a.pointee.sa_family == UInt8(AF_INET) || a.pointee.sa_family == UInt8(AF_INET6) else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let s = String(cString: host)
                    if a.pointee.sa_family == UInt8(AF_INET) { v4[name] = s }
                    else if !s.hasPrefix("fe80") { v6[name] = s }
                }
            }
            freeifaddrs(head)
        }
        var kind: InterfaceKind = .other
        var wifi: WiFiDetails?
        if let primary {
            if let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
               let m = all.first(where: { (SCNetworkInterfaceGetBSDName($0) as String?) == primary }),
               let t = SCNetworkInterfaceGetInterfaceType(m) as String? {
                kind = t == (kSCNetworkInterfaceTypeIEEE80211 as String) ? .wifi : (t == (kSCNetworkInterfaceTypeEthernet as String) ? .ethernet : .other)
            }
            if kind == .wifi, let i = CWWiFiClient.shared().interface(withName: primary) {
                wifi = WiFiDetails(ssid: i.ssid(), rssi: i.rssiValue() == 0 ? nil : i.rssiValue(),
                                   txRateMbps: i.transmitRate() > 0 ? i.transmitRate() : nil,
                                   channel: i.wlanChannel()?.channelNumber)
            }
        }
        let vpn = Set(v4.keys).union(v6.keys).filter { NetworkMonitor.isVPN($0) }.sorted().map { VPNInterface(name: $0, address: v4[$0] ?? v6[$0]) }
        let link: Double? = (kind == .ethernet) ? primary.flatMap { baud[$0] }.map { Double($0) / 1_000_000 } : nil
        return NetworkInfo(primaryInterface: primary, kind: kind, localIPv4: primary.flatMap { v4[$0] },
                           localIPv6: primary.flatMap { v6[$0] }, gateway: router,
                           linkSpeedMbps: (link ?? 0) > 0 ? link : nil, wifi: wifi, vpn: vpn)
    }
}

/// Optional, user-initiated external lookup (disabled by default; see Settings > Network).
public enum PublicIPService {
    public static let endpoint = URL(string: "https://api.ipify.org")!
    public static func lookup() async throws -> String {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.httpCookieStorage = nil; cfg.urlCache = nil
        let (data, _) = try await URLSession(configuration: cfg).data(from: endpoint)
        let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.range(of: "^[0-9a-fA-F:.]{3,45}$", options: .regularExpression) != nil else { throw URLError(.cannotParseResponse) }
        return s
    }
}
