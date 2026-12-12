import AppKit
import Foundation
import Darwin

public protocol Trashing: Sendable {
    /// Moves an item to the Trash and returns its new location when known.
    func trash(_ url: URL) throws -> URL?
}
public struct SystemTrasher: Trashing {
    public init() {}
    public func trash(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}

public struct RemovalRequest: Sendable, Identifiable, Hashable {
    public var id: String { path }
    public let path: String
    public let size: UInt64
    public let appName: String
    public let requiresAdmin: Bool
    public init(path: String, size: UInt64, appName: String, requiresAdmin: Bool) {
        self.path = path; self.size = size; self.appName = appName; self.requiresAdmin = requiresAdmin
    }
    public init(_ i: LeftoverItem) { self.init(path: i.path, size: i.size, appName: i.appName, requiresAdmin: i.requiresAdmin) }
}

public enum SkipReason: String, Codable, Sendable {
    case missing, symlink, pathChanged, outsideAllowedLocations, protectedItem, notOwned, needsAdministrator, inUse, dryRun, adminCancelled
}
public struct RemovalOutcome: Identifiable, Sendable {
    public enum Status: Sendable { case removed(trashPath: String?), wouldRemove, skipped(SkipReason), failed(String) }
    public var id: String { request.path }
    public let request: RemovalRequest
    public let status: Status
}
public struct RemovalReport: Sendable {
    public var outcomes: [RemovalOutcome]
    public var removed: [RemovalOutcome] { outcomes.filter { if case .removed = $0.status { return true }; return false } }
    public var wouldRemove: [RemovalOutcome] { outcomes.filter { if case .wouldRemove = $0.status { return true }; return false } }
    public var skipped: [RemovalOutcome] { outcomes.filter { if case .skipped = $0.status { return true }; return false } }
    public var failed: [RemovalOutcome] { outcomes.filter { if case .failed = $0.status { return true }; return false } }
    public var freedBytes: UInt64 { removed.reduce(0) { $0 + $1.request.size } }
}

public struct HistoryEntry: Codable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let originalPath: String
    public let trashPath: String?
    public let size: UInt64
    public let appName: String
    public var restored: Bool
}

public final class CleanupHistoryStore {
    public static let shared = CleanupHistoryStore()
    private let url: URL
    public init(url: URL = AppSupport.file("cleanup-history.json")) { self.url = url }
    public func load() -> [HistoryEntry] { ((try? Data(contentsOf: url)).flatMap { try? JSONDecoder.iso.decode([HistoryEntry].self, from: $0) } ?? []).sorted { $0.date > $1.date } }
    public func append(_ e: [HistoryEntry]) {
        let all = e + load()
        if let d = try? JSONEncoder.iso.encode(Array(all.prefix(2000))) { try? d.write(to: url, options: .atomic) }
    }
    public func markRestored(_ id: UUID) {
        var all = load(); if let i = all.firstIndex(where: { $0.id == id }) { all[i].restored = true }
        if let d = try? JSONEncoder.iso.encode(all) { try? d.write(to: url, options: .atomic) }
    }
    public func clear() { try? FileManager.default.removeItem(at: url) }

    /// Moves an item back from the Trash. Fails (returns message) if the destination exists or the trash copy is gone.
    public func restore(_ e: HistoryEntry) -> String? {
        guard let t = e.trashPath, t.hasPrefix(NSHomeDirectory() + "/.Trash/"), URL(fileURLWithPath:t).resolvingSymlinksInPath().path == t, URL(fileURLWithPath:e.originalPath).resolvingSymlinksInPath().path == e.originalPath, FileManager.default.fileExists(atPath: t) else { return "The item is no longer in the Trash." }
        guard !FileManager.default.fileExists(atPath: e.originalPath) else { return "Something already exists at the original location." }
        do { try FileManager.default.moveItem(atPath: t, toPath: e.originalPath); markRestored(e.id); return nil }
        catch { return error.localizedDescription }
    }
}

public enum PathSafety {
    /// Locations from which Leftovers may remove anything (always under a Library-style root).
    public static func allowedRoots(home: String, cacheDirs: [String]) -> [String] {
        ["\(home)/Library/Application Support", "\(home)/Library/Caches", "\(home)/Library/Preferences", "\(home)/Library/Logs",
         "\(home)/Library/Saved Application State", "\(home)/Library/Containers", "\(home)/Library/Group Containers",
         "\(home)/Library/LaunchAgents", "\(home)/Library/HTTPStorages", "\(home)/Library/WebKit", "\(home)/Library/Cookies",
         "\(home)/Library/Application Scripts", "/Library/Application Support", "/Library/Caches", "/Library/Preferences",
         "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools"] + cacheDirs
    }
    public static func isInside(_ path: String, root: String) -> Bool { path.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
}

/// One batch, one confirmation, at most one administrator prompt. Revalidates every item right before acting.
public struct BatchRemover: Sendable {
    public var trasher: Trashing
    public var home: String
    public var extraAllowedRoots: [String]
    public var allowedApplicationBundles: Bool
    public init(trasher: Trashing = SystemTrasher(), home: String = NSHomeDirectory(), extraAllowedRoots: [String] = [], allowApplicationBundles: Bool = false) {
        self.trasher = trasher; self.home = home; self.extraAllowedRoots = extraAllowedRoots; self.allowedApplicationBundles = allowApplicationBundles
    }

    /// Returns nil if the item may be removed, otherwise the reason it must be skipped.
    func validate(_ r: RemovalRequest) -> SkipReason? {
        var st = stat()
        guard lstat(r.path, &st) == 0 else { return .missing }
        if (st.st_mode & S_IFMT) == S_IFLNK { return .symlink }
        guard let real = LeftoverScanner.realPath(r.path), real == r.path || real == "/private" + r.path || "/private" + real == r.path else { return .pathChanged }
        let roots = PathSafety.allowedRoots(home: home, cacheDirs: extraAllowedRoots)
        let isApp = allowedApplicationBundles && r.path.hasSuffix(".app") && (r.path.hasPrefix("/Applications/") || r.path.hasPrefix("\(home)/Applications/"))
        guard isApp || roots.contains(where: { PathSafety.isInside(real, root: $0) }) else { return .outsideAllowedLocations }
        // never the location roots themselves, and never Apple-owned identifiers
        if roots.contains(real) { return .protectedItem }
        let base = (real as NSString).lastPathComponent.lowercased()
        if base.hasPrefix("com.apple.") || base.hasPrefix("group.com.apple.") || base.hasPrefix("com.macthermalmonitor") { return .protectedItem }
        if st.st_uid != getuid() { return r.requiresAdmin && st.st_uid == 0 ? nil : .notOwned }
        return nil
    }

    public func remove(_ requests: [RemovalRequest], dryRun: Bool, allowAdministrator: Bool,
                       
                       isCancelled: () -> Bool = { Task.isCancelled }) -> RemovalReport {
        var outcomes: [RemovalOutcome] = []
        var adminBatch: [RemovalRequest] = []
        var history: [HistoryEntry] = []
        for r in requests {
            if isCancelled() { break }
            if let why = validate(r) { outcomes.append(.init(request: r, status: .skipped(why))); continue }
            if dryRun { outcomes.append(.init(request: r, status: .wouldRemove)); continue }
            var st = stat(); lstat(r.path, &st)
            if st.st_uid != getuid() {
                if allowAdministrator { adminBatch.append(r) } else { outcomes.append(.init(request: r, status: .skipped(.needsAdministrator))) }
                continue
            }
            do {
                let dest = try trasher.trash(URL(fileURLWithPath: r.path))
                outcomes.append(.init(request: r, status: .removed(trashPath: dest?.path)))
                history.append(HistoryEntry(id: UUID(), date: Date(), originalPath: r.path, trashPath: dest?.path, size: r.size, appName: r.appName, restored: false))
            } catch { outcomes.append(.init(request: r, status: .failed(error.localizedDescription))) }
        }
        for r in adminBatch { outcomes.append(.init(request:r,status:.skipped(.needsAdministrator))) }
        if !history.isEmpty { CleanupHistoryStore.shared.append(history) }
        return RemovalReport(outcomes: outcomes)
    }

    @MainActor public func recycle(_ requests: [RemovalRequest], dryRun: Bool) async -> RemovalReport {
        var outcomes = [RemovalOutcome]()
        var urls = [URL: RemovalRequest]()
        for r in requests {
            let url = URL(fileURLWithPath:r.path)
            if let why = validate(r) { outcomes.append(.init(request:r,status:.skipped(why))); continue }
            if r.requiresAdmin && !(r.path.hasPrefix("/Library/Caches/") || r.path.hasPrefix("/Applications/") && allowedApplicationBundles && r.path.hasSuffix(".app")) {
                outcomes.append(.init(request:r,status:.skipped(.protectedItem))); continue
            }
            if r.path.hasSuffix(".app") {
                guard let id = Bundle(url:url)?.bundleIdentifier, !id.hasPrefix("com.apple."), id != Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier:id).isEmpty else {
                    outcomes.append(.init(request:r,status:.skipped(.inUse))); continue
                }
            }
            if dryRun { outcomes.append(.init(request:r,status:.wouldRemove)) } else { urls[url] = r }
        }
        guard !urls.isEmpty else { return .init(outcomes:outcomes) }
        let (moved,problem): ([URL:URL],String?) = await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(Array(urls.keys)) { map,error in
                continuation.resume(returning:(map,error?.localizedDescription))
            }
        }
        var history = [HistoryEntry]()
        for (url,r) in urls {
            if let dest = moved[url] {
                outcomes.append(.init(request:r,status:.removed(trashPath:dest.path)))
                history.append(.init(id:UUID(),date:Date(),originalPath:r.path,trashPath:dest.path,size:r.size,appName:r.appName,restored:false))
            } else { outcomes.append(.init(request:r,status:.failed(problem ?? "Finder did not confirm this move."))) }
        }
        if !history.isEmpty { CleanupHistoryStore.shared.append(history) }
        return .init(outcomes:outcomes)
    }
}
