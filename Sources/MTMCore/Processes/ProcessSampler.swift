import Foundation
import Darwin
import AppKit

public struct ProcessRow: Identifiable, Hashable, Sendable {
    public enum Source: String, Sendable { case libproc, ps, none }
    public var id: Int32 { pid }
    public let pid: Int32
    public let ppid: Int32
    public let name: String
    public let path: String?
    public let uid: UInt32
    public let userName: String
    public let cpu: Double?              // percent of one core (Activity Monitor convention); nil = unavailable
    public let memoryBytes: UInt64?
    public let started: Date
    public let source: Source
    public let appPath: String?
    public let appName: String?
    public let bundleID: String?
    public var cpuSort: Double { cpu ?? -1 }
    public var memorySort: UInt64 { memoryBytes ?? 0 }
    public var runningSeconds: TimeInterval { Date().timeIntervalSince(started) }
    public var displayName: String { appName ?? name }
}

/// Process list via sysctl(KERN_PROC_ALL) + libproc. For processes the user may not inspect
/// (root/system daemons) CPU/memory fall back to one `ps` call, flagged via `source == .ps`.
public final class ProcessSampler {
    private var prevCPU: [Int32: UInt64] = [:]
    private var prevWall: UInt64 = 0
    private var userCache: [UInt32: String] = [:]
    private var pathCache: [String: String?] = [:]

    public init() {}
    public func reset() { prevCPU = [:]; prevWall = 0 }

    private func userName(_ uid: UInt32) -> String {
        if let u = userCache[uid] { return u }
        let n = getpwuid(uid).map { String(cString: $0.pointee.pw_name) } ?? String(uid)
        userCache[uid] = n
        return n
    }

    public static func path(pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    private func allKinfo() -> [kinfo_proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else {
            var own = kinfo_proc()
            mib = [CTL_KERN,KERN_PROC,KERN_PROC_PID,getpid()]
            size = MemoryLayout.size(ofValue:own)
            if sysctl(&mib,4,&own,&size,nil,0) == 0, size > 0 { return [own] }
            return []
        }
        let count = size / MemoryLayout<kinfo_proc>.stride + 32
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        size = count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return Array(procs.prefix(size / MemoryLayout<kinfo_proc>.stride))
    }

    public func sample(allowPsFallback: Bool = true) -> [ProcessRow] {
        let kinfos = allKinfo()
        let wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let dt = prevWall == 0 ? 0 : Double(wall - prevWall)
        var newCPU: [Int32: UInt64] = [:]
        var rows: [ProcessRow] = []
        var needPs = false

        for k in kinfos {
            let pid = k.kp_proc.p_pid
            let comm = Sys.string(fromTuple: k.kp_proc.p_comm)
            let uid = k.kp_eproc.e_ucred.cr_uid
            let started = Date(timeIntervalSince1970: TimeInterval(k.kp_proc.p_starttime.tv_sec))
            var name = comm
            var nbuf = [CChar](repeating: 0, count: 256)
            if proc_name(pid, &nbuf, 256) > 0 { name = String(cString: nbuf) }
            let path = pid > 0 ? Self.path(pid: pid) : nil
            let ident = AppIdentityResolver.shared.identity(forExecutablePath: path)

            var cpu: Double?, mem: UInt64?, source = ProcessRow.Source.none
            var ti = proc_taskinfo()
            let sz = Int32(MemoryLayout<proc_taskinfo>.size)
            if pid > 0, proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, sz) == sz {
                let ns = UInt64(Double(ti.pti_total_user &+ ti.pti_total_system) * Sys.machToNs)
                newCPU[pid] = ns
                if dt > 0, let p = prevCPU[pid], ns >= p { cpu = Double(ns - p) / dt * 100 }
                mem = UInt64(ti.pti_resident_size)
                var ru = rusage_info_v4()
                let ok = withUnsafeMutablePointer(to: &ru) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
                }
                if ok == 0, ru.ri_phys_footprint > 0 { mem = ru.ri_phys_footprint }
                source = .libproc
            } else { needPs = true }
            rows.append(ProcessRow(pid: pid, ppid: k.kp_eproc.e_ppid, name: name, path: path, uid: uid, userName: userName(uid),
                                   cpu: cpu, memoryBytes: mem, started: started, source: source,
                                   appPath: ident?.appPath, appName: ident?.name, bundleID: ident?.bundleID))
        }
        prevCPU = newCPU; prevWall = wall

        if needPs, allowPsFallback {
            let ps = Self.psSnapshot()
            rows = rows.map { r in
                guard r.source == .none, let v = ps[r.pid] else { return r }
                return ProcessRow(pid: r.pid, ppid: r.ppid, name: r.name, path: r.path, uid: r.uid, userName: r.userName,
                                  cpu: v.cpu, memoryBytes: v.rss, started: r.started, source: .ps,
                                  appPath: r.appPath, appName: r.appName, bundleID: r.bundleID)
            }
        }
        return rows
    }

    /// `ps` gives a decayed average CPU% and RSS (not footprint) — used only as a labelled fallback.
    static func psSnapshot() -> [Int32: (cpu: Double, rss: UInt64)] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,pcpu=,rss="]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var out: [Int32: (Double, UInt64)] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 3, let pid = Int32(f[0]), let c = Double(f[1]), let r = UInt64(f[2]) else { continue }
            out[pid] = (c, r * 1024)
        }
        return out
    }
}

// MARK: - Safety

public enum ProcessEligibility: Equatable, Sendable {
    case eligible
    case selfProcess
    case essentialSystem(String)
    case notOwnedByUser
    case gone
    case identityChanged
}

public struct ProcessIdentity: Equatable, Sendable {
    public let pid: Int32
    public let startSeconds: Int64
    public let path: String?
    public let name: String
    public let uid: UInt32
}

public enum ProcessGuard {
    /// Names that must never be offered for termination.
    public static let protectedNames: Set<String> = [
        "launchd", "kernel_task", "WindowServer", "loginwindow", "Dock", "SystemUIServer", "ControlCenter", "mds", "mds_stores",
        "coreservicesd", "opendirectoryd", "configd", "notifyd", "securityd", "trustd", "distnoted", "cfprefsd", "UserEventAgent",
        "launchservicesd", "powerd", "diskarbitrationd", "syspolicyd", "logd", "fseventsd", "hidd", "coreaudiod", "bluetoothd",
        "airportd", "mDNSResponder", "WindowManager", "universalaccessd", "runningboardd", "amfid", "endpointsecurityd", "tccd"
    ]
    public static let protectedPathPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/bin/", "/usr/bin/", "/Library/Apple/", "/private/var/db/"]

    public static func evaluate(pid: Int32, uid: UInt32, path: String?, name: String, currentUID: UInt32 = getuid(), selfPID: Int32 = getpid()) -> ProcessEligibility {
        if pid == selfPID { return .selfProcess }
        if pid <= 1 { return .essentialSystem("launchd / kernel") }
        if protectedNames.contains(name) { return .essentialSystem(name) }
        if let path, protectedPathPrefixes.contains(where: { path.hasPrefix($0) }) { return .essentialSystem(path) }
        if uid != currentUID { return .notOwnedByUser }
        return .eligible
    }

    public static func capture(pid: Int32) -> ProcessIdentity? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        var nbuf = [CChar](repeating: 0, count: 256)
        let name = proc_name(pid, &nbuf, 256) > 0 ? String(cString: nbuf) : Sys.string(fromTuple: info.kp_proc.p_comm)
        return ProcessIdentity(pid: pid, startSeconds: Int64(info.kp_proc.p_starttime.tv_sec),
                               path: ProcessSampler.path(pid: pid), name: name, uid: info.kp_eproc.e_ucred.cr_uid)
    }

    public static func evaluate(_ id: ProcessIdentity) -> ProcessEligibility {
        evaluate(pid: id.pid, uid: id.uid, path: id.path, name: id.name)
    }
}

public enum TerminationResult: Equatable, Sendable {
    case requested
    case refused(ProcessEligibility)
    case failed(String)
}

public enum ProcessController {
    /// Re-validates identity (PID reuse protection) and eligibility immediately before acting.
    /// `force == false` asks politely (NSRunningApplication.terminate / SIGTERM). Never called automatically.
    public static func terminate(_ expected: ProcessIdentity, force: Bool) -> TerminationResult {
        guard let now = ProcessGuard.capture(pid: expected.pid) else { return .refused(.gone) }
        guard now.startSeconds == expected.startSeconds, now.path == expected.path, now.uid == expected.uid else { return .refused(.identityChanged) }
        if now.pid == getpid() { return .refused(.selfProcess) }; guard let path = now.path, path.hasPrefix("/") else { return .refused(.identityChanged) }; let e = ProcessGuard.evaluate(now)
        guard e == .eligible else { return .refused(e) }
        if let app = NSRunningApplication(processIdentifier: expected.pid) {
            let ok = force ? app.forceTerminate() : app.terminate()
            return ok ? .requested : .failed("The application did not accept the request.")
        }
        if kill(expected.pid, force ? SIGKILL : SIGTERM) == 0 { return .requested }
        return .failed(String(cString: strerror(errno)))
    }
}
