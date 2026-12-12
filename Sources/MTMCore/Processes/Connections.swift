import Foundation
import Darwin

public enum TransportProtocol: String, Sendable { case tcp = "TCP", udp = "UDP" }
public enum ConnectionState: String, Sendable {
    case listen = "Listen", established = "Established", synSent = "SYN sent", synReceived = "SYN received",
         finWait1 = "FIN wait 1", finWait2 = "FIN wait 2", closeWait = "Close wait", closing = "Closing",
         lastAck = "Last ACK", timeWait = "Time wait", closed = "Closed", bound = "Bound (UDP)", unknown = "Unknown"
}
public enum ConnectionDirection: String, Sendable { case incoming, outgoing, listening, unknown }
public enum ConnectionScope: String, Sendable { case localhost, external, none }
public enum Reachability: Equatable, Sendable { case thisMacOnly, allInterfaces, specific(String) }

public struct ConnectionRow: Identifiable, Hashable, Sendable {
    public var id: String { "\(pid)-\(fd)-\(proto.rawValue)" }
    public let pid: Int32
    public let fd: Int32
    public let processName: String
    public let proto: TransportProtocol
    public let isIPv6: Bool
    public let state: ConnectionState
    public let localAddress: String
    public let localPort: UInt16
    public let remoteAddress: String
    public let remotePort: UInt16
    public var direction: ConnectionDirection = .unknown
    public var hasRemote: Bool { remotePort != 0 || (!remoteAddress.isEmpty && remoteAddress != "*") }
    public var isListening: Bool { state == .listen || (proto == .udp && !hasRemote) }
    public var scope: ConnectionScope {
        guard hasRemote else { return .none }
        return ConnectionClassifier.isLoopback(remoteAddress) || ConnectionClassifier.isLoopback(localAddress) && remoteAddress == localAddress ? .localhost : .external
    }
    public var reachability: Reachability {
        if ConnectionClassifier.isLoopback(localAddress) { return .thisMacOnly }
        if localAddress == "*" { return .allInterfaces }
        return .specific(localAddress)
    }
    public var localEndpoint: String { "\(localAddress):\(localPort)" }
    public var remoteEndpoint: String { hasRemote ? "\(remoteAddress):\(remotePort)" : "—" }
}

public struct ConnectionSnapshot: Sendable {
    public var rows: [ConnectionRow]
    /// Processes whose sockets could not be inspected (other users' / protected processes).
    public var unreadableProcessCount: Int
    public var date: Date
}

public enum ConnectionClassifier {
    public static func isLoopback(_ a: String) -> Bool { a.hasPrefix("127.") || a == "::1" }

    /// Direction rules (documented in ARCHITECTURE.md). Anything not provable stays `.unknown`.
    public static func classify(_ rows: [ConnectionRow]) -> [ConnectionRow] {
        let listenPorts = Set(rows.filter { $0.proto == .tcp && $0.state == .listen }.map { "\($0.pid):\($0.localPort)" })
        return rows.map { r in
            var r = r
            if r.isListening { r.direction = .listening }
            else if r.proto == .tcp, listenPorts.contains("\(r.pid):\(r.localPort)") { r.direction = .incoming }
            else if r.localPort >= 49152, r.remotePort > 0, r.remotePort < 49152 { r.direction = .outgoing }
            else if r.proto == .udp, r.hasRemote, r.localPort >= 49152 { r.direction = .outgoing }
            else { r.direction = .unknown }
            return r
        }
    }
}

/// Native socket enumeration with libproc (no shell). Unprivileged callers see only their own processes' sockets.
public final class ConnectionMonitor {
    public init() {}

    private static func addr(_ i: in_sockinfo, local: Bool) -> String {
        let v6 = (i.insi_vflag & 0x2) != 0
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if v6 {
            var a = local ? i.insi_laddr.ina_6 : i.insi_faddr.ina_6
            inet_ntop(AF_INET6, &a, &buf, socklen_t(INET6_ADDRSTRLEN))
        } else {
            var a = local ? i.insi_laddr.ina_46.i46a_addr4 : i.insi_faddr.ina_46.i46a_addr4
            inet_ntop(AF_INET, &a, &buf, socklen_t(INET6_ADDRSTRLEN))
        }
        let s = String(cString: buf)
        return (s == "0.0.0.0" || s == "::") ? "*" : s
    }
    private static func port(_ v: Int32) -> UInt16 { UInt16(bigEndian: UInt16(truncatingIfNeeded: v)) }

    private static func tcpState(_ s: Int32) -> ConnectionState {
        switch s {
        case 0: return .closed; case 1: return .listen; case 2: return .synSent; case 3: return .synReceived
        case 4: return .established; case 5: return .closeWait; case 6: return .finWait1; case 7: return .closing
        case 8: return .lastAck; case 9: return .finWait2; case 10: return .timeWait
        default: return .unknown
        }
    }

    public func snapshot(names: [Int32: String] = [:]) -> ConnectionSnapshot {
        let bytes = proc_listallpids(nil, 0)
        guard bytes > 0 else { return ConnectionSnapshot(rows: [], unreadableProcessCount: 0, date: Date()) }
        var pids = [Int32](repeating: 0, count: Int(bytes) + 64)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride)))
        var rows: [ConnectionRow] = []
        var unreadable = 0
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            let need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            if need <= 0 { unreadable += 1; continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(need) / MemoryLayout<proc_fdinfo>.stride + 8)
            let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.stride))
            guard got > 0 else { unreadable += 1; continue }
            var name = names[pid]
            for fd in fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var si = socket_fdinfo()
                let sz = Int32(MemoryLayout<socket_fdinfo>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, sz) == sz else { continue }
                let family = si.psi.soi_family
                guard family == AF_INET || family == AF_INET6 else { continue }
                let ini: in_sockinfo, proto: TransportProtocol, state: ConnectionState
                switch si.psi.soi_kind {
                case 2:  // SOCKINFO_TCP
                    ini = si.psi.soi_proto.pri_tcp.tcpsi_ini
                    proto = .tcp; state = Self.tcpState(si.psi.soi_proto.pri_tcp.tcpsi_state)
                case 1 where si.psi.soi_protocol == 17:  // SOCKINFO_IN + UDP
                    ini = si.psi.soi_proto.pri_in
                    proto = .udp; state = .bound
                default: continue
                }
                if name == nil {
                    var nb = [CChar](repeating: 0, count: 256)
                    name = proc_name(pid, &nb, 256) > 0 ? String(cString: nb) : "pid \(pid)"
                }
                let rp = Self.port(ini.insi_fport)
                rows.append(ConnectionRow(pid: pid, fd: fd.proc_fd, processName: name ?? "?", proto: proto,
                                          isIPv6: (ini.insi_vflag & 0x2) != 0 && (ini.insi_vflag & 0x1) == 0, state: state,
                                          localAddress: Self.addr(ini, local: true), localPort: Self.port(ini.insi_lport),
                                          remoteAddress: rp == 0 ? "*" : Self.addr(ini, local: false), remotePort: rp))
            }
        }
        return ConnectionSnapshot(rows: ConnectionClassifier.classify(rows), unreadableProcessCount: unreadable, date: Date())
    }
}

// MARK: - Port knowledge

public struct PortInsight: Sendable {
    public enum Criticality: Sendable { case essentialSystem, systemComponent, userApplication, unknown }
    public let serviceName: String?
    /// Localization key describing why the port is typically open.
    public let whyKey: String
    public let criticality: Criticality
    public let eligibility: ProcessEligibility
}

public enum PortKnowledge {
    static let services: [UInt16: (String, String)] = [
        5000: ("AirPlay Receiver", "why.airplay"), 7000: ("AirPlay Receiver", "why.airplay"),
        22: ("SSH (Remote Login)", "why.ssh"), 80: ("HTTP", "why.web"), 443: ("HTTPS", "why.web"),
        445: ("SMB File Sharing", "why.smb"), 548: ("AFP File Sharing", "why.smb"), 631: ("CUPS Printing", "why.cups"),
        5353: ("Bonjour (mDNS)", "why.bonjour"), 5900: ("Screen Sharing (VNC)", "why.vnc"), 3000: ("Dev server", "why.dev"),
        3306: ("MySQL", "why.dev"), 5432: ("PostgreSQL", "why.dev"), 6379: ("Redis", "why.dev"), 8000: ("Dev server", "why.dev"),
        8080: ("Dev server / proxy", "why.dev"), 8888: ("Jupyter / dev server", "why.dev"), 27017: ("MongoDB", "why.dev"), 49152: ("Dynamic port", "why.dynamic")
    ]
    static let processWhy: [String: String] = [
        "rapportd": "why.continuity", "sharingd": "why.sharing", "replicatord": "why.replicator", "mDNSResponder": "why.bonjour",
        "ControlCenter": "why.controlcenter", "identityservicesd": "why.continuity", "UserEventAgent": "why.system", "airportd": "why.wifi"
    ]

    public static func insight(for row: ConnectionRow, path: String?, uid: UInt32) -> PortInsight {
        let svc = services[row.localPort]
        let elig = ProcessGuard.evaluate(pid: row.pid, uid: uid, path: path, name: row.processName)
        var crit: PortInsight.Criticality = .unknown
        switch elig {
        case .essentialSystem: crit = .essentialSystem
        default:
            if let p = path, p.hasPrefix("/System/") || p.hasPrefix("/usr/") { crit = .systemComponent }
            else if path?.contains(".app/") == true { crit = .userApplication }
        }
        let why = processWhy[row.processName] ?? svc?.1 ?? (row.localPort >= 49152 ? "why.dynamic" : "why.generic")
        return PortInsight(serviceName: svc?.0, whyKey: why, criticality: crit, eligibility: elig)
    }
}
