import Foundation
import Darwin

/// Inspect only open file metadata. A partial file that grows across observations is
/// evidence of a likely transfer. Multiple transfers may share one process counter.
public struct PartialDownload: Identifiable, Sendable {
    public var id: String { "\(pid):\(path)" }
    public let pid: Int32
    public let path: String
    public let bytes: Int64
    public let identity: UInt64
    public let device: UInt32
    public let observed: TimeInterval

    public var container: String? {
        let root = NSHomeDirectory() + "/Library/Containers/"
        guard path.hasPrefix(root) else { return nil }
        return path.dropFirst(root.count).split(separator: "/").first.map(String.init)
    }
    public func growth(since previous: PartialDownload?) -> Double? {
        guard let previous, previous.id == id, previous.identity == identity, previous.device == device,
              bytes > previous.bytes, observed > previous.observed else { return nil }
        return Double(bytes - previous.bytes) / (observed - previous.observed)
    }
    public static func inspect(_ pids: [Int32]) -> [PartialDownload] {
        var results: [PartialDownload] = []
        for pid in Set(pids) where pid > 0 {
            let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            let stride = MemoryLayout<proc_fdinfo>.stride
            guard size > 0 else { continue }
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: min(Int(size) / stride + 16, 4096))
            let copied = descriptors.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
            guard copied > 0 else { continue }
            for fd in descriptors.prefix(Int(copied) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
                var vnode = vnode_fdinfowithpath()
                let n = Int32(MemoryLayout.size(ofValue: vnode))
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnode, n) == n else { continue }
                let path = Sys.string(fromTuple: vnode.pvip.vip_path)
                let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
                guard ["crdownload","part","download"].contains(ext),
                      vnode.pvip.vip_vi.vi_stat.vst_mode & UInt16(S_IFMT) == UInt16(S_IFREG) else { continue }
                let stat = vnode.pvip.vip_vi.vi_stat
                results.append(Self(pid: pid, path: path, bytes: stat.vst_size, identity: stat.vst_ino,
                                    device: stat.vst_dev, observed: ProcessInfo.processInfo.systemUptime))
            }
        }
        return Array(Dictionary(results.map { ($0.id,$0) }, uniquingKeysWith: { _,new in new }).values)
    }
}

public enum ServiceDirectory {
    public static let roles = [
        "nsurlsessiond":"Background transfers for other applications",
        "softwareupdated":"macOS software updates", "cloudd":"iCloud services",
        "bird":"iCloud Drive synchronization", "appstoreagent":"App Store operations",
        "storedownloadd":"Store downloads", "mDNSResponder":"DNS and local service discovery",
        "apsd":"Apple push notifications", "mediaanalysisd":"Media analysis",
        "trustd":"Certificate trust evaluation", "helpd":"Help content",
        "photolibraryd":"Photos library operations", "backupd":"Time Machine backups"
    ]
    public static func role(for p: ProcessRow) -> String? {
        guard let path = p.path, path.hasPrefix("/System/") || path.hasPrefix("/usr/") else { return nil }
        return roles[URL(fileURLWithPath: path).lastPathComponent]
    }
}
