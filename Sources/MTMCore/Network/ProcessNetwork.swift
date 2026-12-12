import Foundation

public struct NettopRow: Equatable, Sendable { public let name: String; public let pid: Int32; public let bytesIn: UInt64; public let bytesOut: UInt64 }

/// Incremental parser for `nettop -P -L … -x -J bytes_in,bytes_out` CSV output. Pure, unit-tested.
/// A header line (containing "bytes_in") starts a new sample; `feed` returns the *previous* sample's rows.
public struct NettopParser {
    private var idxIn = 2, idxOut = 3, nameIdx = 1
    private var rows: [NettopRow] = []
    public init() {}

    public mutating func feed(_ line: String) -> [NettopRow]? {
        let f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        if line.contains("bytes_in") {
            if let i = f.firstIndex(of: "bytes_in"), let o = f.firstIndex(of: "bytes_out") { idxIn = i; idxOut = o }
            nameIdx = (f.first == "time") ? 1 : 0
            return flush()
        }
        guard f.count > max(idxIn, idxOut), f.count > nameIdx else { return nil }
        let field = f[nameIdx]
        guard let dot = field.lastIndex(of: "."), let pid = Int32(field[field.index(after: dot)...]),
              let bi = UInt64(f[idxIn]), let bo = UInt64(f[idxOut]) else { return nil }
        rows.append(NettopRow(name: String(field[..<dot]), pid: pid, bytesIn: bi, bytesOut: bo))
        return nil
    }
    public mutating func flush() -> [NettopRow]? {
        defer { rows = [] }
        return rows.isEmpty ? nil : rows
    }
}

public struct ProcessNetUsage: Identifiable, Sendable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    public let totalIn: UInt64       // cumulative as reported by nettop for this process
    public let totalOut: UInt64
    public let downBps: Double?      // nil = no baseline yet (unavailable), not zero
    public let upBps: Double?
}

public enum ProcessNetworkState: Sendable { case stopped, running, unavailable(String) }

/// Runs one long-lived `nettop` child (system tool, no privileges) while the Network screen is visible.
public final class ProcessNetworkMonitor: @unchecked Sendable {
    private var process: Process?
    private var parser = NettopParser()
    private var buffer = Data()
    private var prev: [Int32: (inB: UInt64, outB: UInt64, t: TimeInterval, name: String)] = [:]
    private var pendingFlush: DispatchWorkItem?
    private let queue = DispatchQueue(label: "mtm.nettop")
    private var gotData = false
    public var onSample: (([ProcessNetUsage]) -> Void)?
    public var onState: ((ProcessNetworkState) -> Void)?

    public init() {}
    public var isRunning: Bool { queue.sync { process?.isRunning ?? false } }

    public func start(interval: Int) {
        queue.async { [self] in
            guard process == nil else { return }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
            p.arguments = ["-n", "-P", "-L", "0", "-s", String(max(1, interval)), "-x", "-J", "bytes_in,bytes_out"]
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            parser = NettopParser(); buffer = Data(); prev = [:]; gotData = false
            out.fileHandleForReading.readabilityHandler = { [weak self, weak p] h in
                let d = h.availableData
                self?.queue.async { [weak self, weak p] in guard let self, let p, self.process === p else { return }; self.consume(d) }
            }
            p.terminationHandler = { [weak self] proc in
                self?.queue.async {
                    guard let self else { return }
                    out.fileHandleForReading.readabilityHandler = nil
                    guard self.process === proc else { return }; self.process = nil
                    if proc.terminationReason == .exit, proc.terminationStatus != 0 || !self.gotData {
                        self.onState?(.unavailable("nettop exited (status \(proc.terminationStatus)). Per-application traffic is unavailable."))
                    } else { self.onState?(.stopped) }
                }
            }
            do { try p.run(); process = p; onState?(.running) }
            catch { onState?(.unavailable("nettop could not be started: \(error.localizedDescription)")) }
        }
    }

    public func stop() {
        queue.async { [self] in
            pendingFlush?.cancel()
            if let p = process, p.isRunning { p.terminate() }
            process = nil
        }
    }

    private func consume(_ d: Data) {
        guard !d.isEmpty else { return }
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...nl)
            if let rows = parser.feed(line.trimmingCharacters(in: .whitespacesAndNewlines)) { emit(rows) }
        }
        // Debounce: emit the sample shortly after its last row instead of waiting for the next header.
        pendingFlush?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            var copy = self.parser
            guard let rows = copy.flush() else { return }
            self.parser = copy
            self.emit(rows)
        }
        pendingFlush = w
        queue.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    private func emit(_ rows: [NettopRow]) {
        gotData = true
        let now = ProcessInfo.processInfo.systemUptime
        var out: [ProcessNetUsage] = []
        for r in rows {
            var down: Double?, up: Double?
            if let p = prev[r.pid], p.name == r.name, now - p.t > 0.2 {
                let dt = now - p.t
                down = r.bytesIn >= p.inB ? Double(r.bytesIn - p.inB) / dt : nil
                up = r.bytesOut >= p.outB ? Double(r.bytesOut - p.outB) / dt : nil
            }
            prev[r.pid] = (r.bytesIn, r.bytesOut, now, r.name)
            out.append(ProcessNetUsage(pid: r.pid, name: r.name, totalIn: r.bytesIn, totalOut: r.bytesOut, downBps: down, upBps: up))
        }
        let current = Set(rows.map(\.pid))
        prev = prev.filter { current.contains($0.key) }
        onSample?(out)
    }
}

public struct AppNetworkRow: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let appPath: String?
    public let pids: [Int32]
    public let downBps: Double?
    public let upBps: Double?
    public let totalIn: UInt64
    public let totalOut: UInt64
    public let connections: [ConnectionRow]
    public var remoteAddresses: [String] { Array(Set(connections.filter { $0.hasRemote && $0.scope == .external }.map(\.remoteAddress))).sorted() }
    public var bandwidth: Double { (downBps ?? 0) + (upBps ?? 0) }
}

public enum AppNetworkAggregator {
    /// Groups helper processes under their parent .app bundle (via executable path) — otherwise by process name.
    public static func aggregate(usages: [ProcessNetUsage], processes: [ProcessRow], connections: [ConnectionRow]) -> [AppNetworkRow] {
        let procByPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var groups: [String: (name: String, path: String?, pids: [Int32], us: [ProcessNetUsage])] = [:]
        for u in usages {
            let p = procByPID[u.pid]
            let key = p?.appPath ?? "proc:\(u.name)"
            var g = groups[key] ?? (p?.appName ?? u.name, p?.appPath, [], [])
            g.pids.append(u.pid); g.us.append(u); groups[key] = g
        }
        return groups.map { key, g in
            let known = g.us.compactMap(\.downBps)
            let knownUp = g.us.compactMap(\.upBps)
            let set = Set(g.pids)
            return AppNetworkRow(id: key, name: g.name, appPath: g.path, pids: g.pids.sorted(),
                                 downBps: known.isEmpty ? nil : known.reduce(0, +),
                                 upBps: knownUp.isEmpty ? nil : knownUp.reduce(0, +),
                                 totalIn: g.us.reduce(0) { $0 + $1.totalIn }, totalOut: g.us.reduce(0) { $0 + $1.totalOut },
                                 connections: connections.filter { set.contains($0.pid) && !$0.isListening })
        }.sorted { $0.bandwidth > $1.bandwidth }
    }
}

/// Reverse DNS with an in-memory cache. Only used if the user enables hostname resolution.
public actor HostnameResolver {
    private var cache: [String: String?] = [:]
    public init() {}
    public func resolve(_ ip: String) async -> String? {
        if let c = cache[ip] { return c }
        let result: String? = await Task.detached(priority: .utility) {
            var hints = addrinfo(); hints.ai_flags = AI_NUMERICHOST
            var res: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(ip, nil, &hints, &res) == 0, let r = res else { return nil }
            defer { freeaddrinfo(res) }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(r.pointee.ai_addr, r.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD) == 0 else { return nil }
            return String(cString: host)
        }.value
        cache[ip] = .some(result)
        return result
    }
}
