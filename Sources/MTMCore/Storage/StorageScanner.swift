import Foundation
import Darwin

struct InodeKey: Hashable { let dev: Int32; let ino: UInt64 }

final class ScanContext: @unchecked Sendable {
    let rules: StorageRules
    let expected: UInt64
    private let lock = NSLock()
    private var _cancelled = false
    private var roots: [StorageCategory: [SizeNode]] = [:]
    private var catBytes: [StorageCategory: UInt64] = [:]
    private var catLogical: [StorageCategory: UInt64] = [:]
    private var catFiles: [StorageCategory: Int] = [:]
    private var scanned: UInt64 = 0
    private var files = 0
    private var restricted: [String] = []
    private var seen = Set<InodeKey>()
    private var large: [LargeFile] = []
    private var archives: [SizeNode] = []
    private var current = ""
    static let pruneBelow: UInt64 = 256 * 1024
    static let keepFileAbove: UInt64 = 1024 * 1024
    static let maxChildren = 300
    static let largeThreshold: UInt64 = 100_000_000

    init(rules: StorageRules, expected: UInt64) { self.rules = rules; self.expected = expected }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    func cancel() { lock.lock(); _cancelled = true; lock.unlock() }

    func firstTimeSeen(_ k: InodeKey) -> Bool { lock.lock(); defer { lock.unlock() }; return seen.insert(k).inserted }
    func noteRestricted(_ p: String) { lock.lock(); if restricted.count < 500 { restricted.append(p) }; lock.unlock() }
    func addRoot(_ c: StorageCategory, _ n: SizeNode) { lock.lock(); roots[c, default: []].append(n); lock.unlock() }
    func addArchive(_ n: SizeNode) { lock.lock(); archives.append(n); lock.unlock() }
    func noteLarge(_ f: LargeFile) {
        lock.lock(); large.append(f)
        if large.count > 400 { large.sort { $0.allocated > $1.allocated }; large.removeLast(large.count - 200) }
        lock.unlock()
    }
    func add(_ c: StorageCategory, bytes: UInt64, logical: UInt64, files n: Int, path: String) {
        lock.lock()
        catBytes[c, default: 0] += bytes; catLogical[c, default: 0] += logical; catFiles[c, default: 0] += n
        scanned += bytes; files += n; current = path
        lock.unlock()
    }
    func progress() -> ScanProgress {
        lock.lock(); defer { lock.unlock() }
        return ScanProgress(scannedBytes: scanned, fileCount: files, expectedBytes: expected, currentPath: current, categoryBytes: catBytes)
    }

    func category(forDirectory path: String, name: String, inherited: StorageCategory) -> StorageCategory {
        if let c = rules.exactRules[path] { return c }
        if let c = rules.directoryNameRules[name], [.other, .documents, .desktop, .downloads].contains(inherited) { return c }
        return inherited
    }
    func shouldSkip(_ path: String) -> Bool { rules.skipPrefixes.contains { path == $0 || path.hasPrefix($0 + "/") } }

    // MARK: walk

    func walk(_ path: String, name: String, category: StorageCategory, depth: Int) -> SizeNode {
        var node = SizeNode(path: path, name: name, isDirectory: true)
        guard depth < 80, let dir = opendir(path) else {
            node.restricted = true
            if depth < 80 { noteRestricted(path) }
            return node
        }
        defer { closedir(dir) }
        var dirs: [SizeNode] = [], bigFiles: [SizeNode] = []
        var localBytes: UInt64 = 0, localLogical: UInt64 = 0, localFiles = 0
        var archiveBytes: UInt64 = 0, archiveLogical: UInt64 = 0, archiveCount = 0
        var small: UInt64 = 0, smallCount = 0

        while let ent = readdir(dir) {
            if isCancelled { break }
            let childName = withUnsafePointer(to: &ent.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if childName == "." || childName == ".." { continue }
            let childPath = (path == "/" ? "" : path) + "/" + childName
            var st = stat()
            guard lstat(childPath, &st) == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK { continue }                         // never follow symlinks
            if kind == S_IFDIR {
                if shouldSkip(childPath) { continue }
                let childCat = self.category(forDirectory: childPath, name: childName, inherited: category)
                var child = walk(childPath, name: childName, category: childCat, depth: depth + 1)
                child.modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                if childCat == category {
                    node.allocated += child.allocated; node.logical += child.logical; node.fileCount += child.fileCount
                    dirs.append(child)
                } else { addRoot(childCat, child) }                 // counted once, in its own category
            } else if kind == S_IFREG {
                if st.st_nlink > 1, !firstTimeSeen(InodeKey(dev: st.st_dev, ino: UInt64(st.st_ino))) { continue }   // hard links
                let alloc = UInt64(max(0, st.st_blocks)) * 512
                let logical = UInt64(max(0, st.st_size))
                let ext = (childName as NSString).pathExtension.lowercased()
                if alloc >= Self.largeThreshold {
                    noteLarge(LargeFile(path: childPath, allocated: alloc, category: rules.archiveExtensions.contains(ext) && rules.archiveOverridable.contains(category) ? .archives : category,
                                        modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))))
                }
                if rules.archiveExtensions.contains(ext), rules.archiveOverridable.contains(category) {
                    var leaf = SizeNode(path: childPath, name: childName, isDirectory: false)
                    leaf.allocated = alloc; leaf.logical = logical; leaf.fileCount = 1
                    leaf.modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                    addArchive(leaf)
                    archiveBytes += alloc; archiveLogical += logical; archiveCount += 1
                    continue
                }
                node.allocated += alloc; node.logical += logical; node.fileCount += 1
                localBytes += alloc; localLogical += logical; localFiles += 1
                if alloc >= Self.keepFileAbove {
                    var leaf = SizeNode(path: childPath, name: childName, isDirectory: false)
                    leaf.allocated = alloc; leaf.logical = logical; leaf.fileCount = 1
                    leaf.modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                    bigFiles.append(leaf)
                } else { small += alloc; smallCount += 1 }
            }
        }
        add(category, bytes: localBytes, logical: localLogical, files: localFiles, path: path)
        if archiveCount > 0 { add(.archives, bytes: archiveBytes, logical: archiveLogical, files: archiveCount, path: path) }

        if node.allocated >= Self.pruneBelow {
            var kids = (dirs + bigFiles).sorted { $0.allocated > $1.allocated }
            if kids.count > Self.maxChildren {
                for k in kids[Self.maxChildren...] { small += k.allocated; smallCount += max(1, k.fileCount) }
                kids = Array(kids.prefix(Self.maxChildren))
            }
            node.children = kids
            node.hiddenBytes = small; node.hiddenCount = smallCount
        }
        return node
    }

    func finalize(volume: VolumeInfo, started: Date, fullDiskAccess: Bool, snapshots: [String]) -> StorageScanResult {
        lock.lock()
        var roots = self.roots
        // Retain the real paths so every archive can be inspected.
        if !archives.isEmpty { roots[.archives] = archives }
        var summaries: [CategorySummary] = []
        for c in StorageCategory.allCases {
            let nodes = roots[c] ?? []
            let alloc = nodes.reduce(0) { $0 + $1.allocated }
            if alloc > 0 || c == .other || c == .system || c == .systemData {
                summaries.append(CategorySummary(category: c, allocated: alloc, logical: nodes.reduce(0) { $0 + $1.logical }, fileCount: nodes.reduce(0) { $0 + $1.fileCount }))
            }
        }
        let measured = summaries.reduce(0) { $0 + $1.allocated }
        let unattributed = volume.used > measured ? volume.used - measured : 0
        let over = measured > volume.used ? measured - volume.used : 0
        let res = StorageScanResult(
            volume: volume, summaries: summaries.sorted { $0.allocated > $1.allocated },
            roots: roots.mapValues { $0.sorted { $0.allocated > $1.allocated } },
            restrictedPaths: restricted, largeFiles: large.sorted { $0.allocated > $1.allocated }.prefix(200).map { $0 },
            unattributed: unattributed, overcount: over, localSnapshots: snapshots, finished: Date(),
            duration: Date().timeIntervalSince(started), cancelled: _cancelled, hasFullDiskAccess: fullDiskAccess)
        lock.unlock()
        return res
    }
}

public struct StorageScanner: Sendable {
    public let rules: StorageRules
    public init(rules: StorageRules = .standard()) { self.rules = rules }

    /// Background scan (utility QoS, ≤4 concurrent roots). Cooperative cancellation via Task cancellation.
    public func scan(volume: VolumeInfo? = VolumeInfo.read(), onProgress: @escaping @Sendable (ScanProgress) -> Void) async -> StorageScanResult {
        let vol = volume ?? VolumeInfo(name: "Volume", format: "", total: 0, freeStrict: 0, freeImportant: 0)
        let ctx = ScanContext(rules: rules, expected: vol.used)
        let started = Date()
        let fda = Self.hasFullDiskAccess()
        let snaps = Self.localSnapshots()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<StorageScanResult, Never>) in
                let q = DispatchQueue(label: "mtm.storage.scan", qos: .utility, attributes: .concurrent)
                let group = DispatchGroup()
                let sem = DispatchSemaphore(value: 4)
                let timer = DispatchSource.makeTimerSource(queue: q)
                timer.schedule(deadline: .now(), repeating: .milliseconds(300))
                timer.setEventHandler { onProgress(ctx.progress()) }
                timer.resume()
                let roots = rules.roots
                for r in roots where FileManager.default.fileExists(atPath: r.path) {
                    group.enter()
                    q.async {
                        sem.wait(); defer { sem.signal(); group.leave() }
                        if ctx.isCancelled { return }
                        let node = ctx.walk(r.path, name: (r.path as NSString).lastPathComponent, category: r.category, depth: 0)
                        ctx.addRoot(r.category, node)
                    }
                }
                group.notify(queue: q) {
                    timer.cancel()
                    cont.resume(returning: ctx.finalize(volume: vol, started: started, fullDiskAccess: fda, snapshots: snaps))
                }
            }
        } onCancel: { ctx.cancel() }
    }

    /// Heuristic: the TCC database is only readable with Full Disk Access.
    public static func hasFullDiskAccess() -> Bool {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { close(fd); return true }
        return false
    }

    public static func localSnapshots() -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        p.arguments = ["listlocalsnapshots", "/"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(decoding: d, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.hasPrefix("com.apple") }
    }
}

public enum StorageCache {
    static var url: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.macthermalmonitor.app", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("storage-scan-v5.json")
    }
    public static func save(_ r: StorageScanResult) { if !r.cancelled, let d = try? JSONEncoder().encode(r) { try? d.write(to: url, options: .atomic) } }
    public static func load() -> StorageScanResult? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(StorageScanResult.self, from: $0) } }
    public static func clear() { try? FileManager.default.removeItem(at: url) }
}

/// Recursive allocated size of a path (used by Leftovers). Does not follow symlinks; cancellable.
public enum DiskSize {
    public static func allocated(path: String, isCancelled: () -> Bool = { false }) -> (bytes: UInt64, restricted: Bool) {
        var st = stat()
        guard lstat(path, &st) == 0 else { return (0, true) }
        let kind = st.st_mode & S_IFMT
        if kind == S_IFLNK { return (0, false) }
        if kind != S_IFDIR { return (UInt64(max(0, st.st_blocks)) * 512, false) }
        guard let d = opendir(path) else { return (0, true) }
        defer { closedir(d) }
        var total: UInt64 = 0, restricted = false
        var seen = Set<InodeKey>()
        while let e = readdir(d) {
            if isCancelled() { break }
            let n = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) } }
            if n == "." || n == ".." { continue }
            let p = path + "/" + n
            var cs = stat()
            guard lstat(p, &cs) == 0 else { continue }
            if (cs.st_mode & S_IFMT) == S_IFDIR {
                let r = allocated(path: p, isCancelled: isCancelled); total += r.bytes; restricted = restricted || r.restricted
            } else if (cs.st_mode & S_IFMT) == S_IFREG {
                if cs.st_nlink > 1, !seen.insert(InodeKey(dev: cs.st_dev, ino: UInt64(cs.st_ino))).inserted { continue }
                total += UInt64(max(0, cs.st_blocks)) * 512
            }
        }
        return (total, restricted)
    }
}
