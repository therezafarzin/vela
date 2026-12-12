import Foundation
import AppKit

public struct LeftoverEnvironment: Sendable {
    public var home: String
    public var userCacheDir: String?
    public var userTempDir: String?
    public var installed: InstalledAppIndex
    public var known: [String: KnownApp]
    public var receiptIDs: Set<String>
    public var runningIDs: Set<String>
    public var isRegisteredWithLaunchServices: @Sendable (String) -> Bool
    public var includeSystemLocations: Bool

    public static func live() -> LeftoverEnvironment {
        func conf(_ name: Int32) -> String? {
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
            return confstr(name, &buf, buf.count) > 0 ? ((String(cString: buf) as NSString).resolvingSymlinksInPath) : nil
        }
        let index = InstalledAppIndex.scan()
        let known = KnownAppsStore.shared.load()      // loaded *before* updating so removals since the last run are visible
        KnownAppsStore.shared.update(with: index.apps)
        let receipts = Set(((try? FileManager.default.contentsOfDirectory(atPath: "/private/var/db/receipts")) ?? [])
            .filter { $0.hasSuffix(".plist") }.map { String($0.dropLast(6)).lowercased() })
        return LeftoverEnvironment(
            home: NSHomeDirectory(), userCacheDir: conf(_CS_DARWIN_USER_CACHE_DIR), userTempDir: conf(_CS_DARWIN_USER_TEMP_DIR),
            installed: index, known: known, receiptIDs: receipts,
            runningIDs: Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }),
            isRegisteredWithLaunchServices: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
            includeSystemLocations: true)
    }
}

struct LeftoverLocation { let path: String; let kind: LeftoverKind; let admin: Bool }

public struct LeftoverScanner: Sendable {
    public let env: LeftoverEnvironment
    public init(env: LeftoverEnvironment) { self.env = env }

    func locations() -> [LeftoverLocation] {
        let h = env.home
        var l: [LeftoverLocation] = [
            .init(path: "\(h)/Library/Application Support", kind: .applicationSupport, admin: false),
            .init(path: "\(h)/Library/Caches", kind: .caches, admin: false),
            .init(path: "\(h)/Library/Preferences", kind: .preferences, admin: false),
            .init(path: "\(h)/Library/Logs", kind: .logs, admin: false),
            .init(path: "\(h)/Library/Saved Application State", kind: .savedState, admin: false),
            .init(path: "\(h)/Library/Containers", kind: .containers, admin: false),
            .init(path: "\(h)/Library/Group Containers", kind: .groupContainers, admin: false),
            .init(path: "\(h)/Library/LaunchAgents", kind: .launchAgents, admin: false),
            .init(path: "\(h)/Library/HTTPStorages", kind: .httpStorages, admin: false),
            .init(path: "\(h)/Library/WebKit", kind: .webKit, admin: false),
            .init(path: "\(h)/Library/Cookies", kind: .cookies, admin: false),
            .init(path: "\(h)/Library/Application Scripts", kind: .applicationScripts, admin: false)
        ]
        if let c = env.userCacheDir { l.append(.init(path: c, kind: .temporaryCaches, admin: false)) }
        if let t = env.userTempDir { l.append(.init(path: t, kind: .temporaryCaches, admin: false)) }
        if env.includeSystemLocations {
            l += [.init(path: "/Library/Application Support", kind: .applicationSupport, admin: true),
                  .init(path: "/Library/Caches", kind: .caches, admin: true),
                  .init(path: "/Library/Preferences", kind: .preferences, admin: true),
                  .init(path: "/Library/LaunchAgents", kind: .launchAgents, admin: true),
                  .init(path: "/Library/LaunchDaemons", kind: .launchAgents, admin: true),
                  .init(path: "/Library/PrivilegedHelperTools", kind: .privilegedHelper, admin: true)]
        }
        return l
    }

    enum Verdict { case ignore, leftover(LeftoverConfidence, LeftoverReason) }

    func verdict(forID id: String) -> Verdict {
        if BundleIDParser.isProtected(id) { return .ignore }
        let lid = id.lowercased()
        if env.installed.allIDs.contains(where: { BundleIDParser.related($0, lid) }) { return .ignore }
        if env.runningIDs.contains(where: { BundleIDParser.related($0, lid) }) { return .ignore }
        if env.isRegisteredWithLaunchServices(id) { return .ignore }
        if let v = BundleIDParser.vendor(lid), env.installed.vendors.contains(v) { return .leftover(.low, .vendorShared(v)) }
        if let k = env.known.first(where: { BundleIDParser.related($0.key, lid) }) { return .leftover(.high, .previouslyInstalled(k.value.name, k.value.lastSeen)) }
        if let r = env.receiptIDs.first(where: { BundleIDParser.related($0, lid) }) { return .leftover(.medium, .packageReceipt(r)) }
        return .leftover(.medium, .noInstalledApp(id))
    }

    static func displayName(forID id: String, known: [String: KnownApp]) -> String {
        if let k = known.first(where: { BundleIDParser.related($0.key, id) }) { return k.value.name }
        let last = id.split(separator: ".").last.map(String.init) ?? id
        return last.prefix(1).uppercased() + last.dropFirst()
    }

    /// Scans for orphaned files. Synchronous & cancellable (call from a background task).
    public func scan(excluded: Set<String> = [], isCancelled: () -> Bool = { Task.isCancelled }) -> [LeftoverItem] {
        let fm = FileManager.default
        var items: [LeftoverItem] = []
        let knownNames = Dictionary(env.known.map { ($0.value.name.lowercased(), $0.key) }, uniquingKeysWith: { a, _ in a })

        for loc in locations() {
            guard let entries = try? fm.contentsOfDirectory(atPath: loc.path) else { continue }
            for e in entries {
                if isCancelled() { return items }
                guard !Self.isSymlink(loc.path + "/" + e), let real = Self.realPath(loc.path + "/" + e), !excluded.contains(real) else { continue }
                var v: Verdict = .ignore
                var id = BundleIDParser.extract(fromEntryName: e)
                if loc.kind == .launchAgents {
                    // Launch items: orphan only if the program they start no longer exists.
                    guard let info = NSDictionary(contentsOfFile: real), let label = info["Label"] as? String else { continue }
                    let prog = (info["Program"] as? String) ?? (info["ProgramArguments"] as? [String])?.first
                    guard let prog, prog.hasPrefix("/"), !fm.fileExists(atPath: prog), !BundleIDParser.isProtected(label) else { continue }
                    id = BundleIDParser.isValid(label) ? label : (id ?? label)
                    v = .leftover(.high, .orphanLaunchItem(prog))
                } else if let id {
                    v = verdict(forID: id)
                } else if [.applicationSupport, .caches].contains(loc.kind), let kid = knownNames[e.lowercased()],
                          !env.installed.allIDs.contains(where: { BundleIDParser.related($0, kid) }) {
                    id = kid; v = .leftover(.low, .nameOnly(e))
                }
                guard let id, case .leftover(let conf, let reason) = v else { continue }
                var st = stat(); lstat(real, &st)
                let size = DiskSize.allocated(path: real, isCancelled: isCancelled)
                let owned = st.st_uid == getuid()
                items.append(LeftoverItem(
                    path: real, kind: loc.kind, bundleID: id, appName: Self.displayName(forID: id, known: env.known), size: size.bytes,
                    modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)), confidence: conf, reason: reason,
                    requiresAdmin: loc.admin || !owned, restricted: size.restricted && size.bytes == 0))
            }
        }
        return items
    }

    public static func group(_ items: [LeftoverItem]) -> [LeftoverGroup] {
        // Group under the shortest related identifier (e.g. "…sprechen.helper.GPU" under "…sprechen").
        let ids = Set(items.map(\.bundleID)).sorted { $0.count < $1.count }
        var rep: [String: String] = [:]
        for id in ids { rep[id] = ids.first { BundleIDParser.related($0, id) && $0.count <= id.count } ?? id }
        return Dictionary(grouping: items) { rep[$0.bundleID] ?? $0.bundleID }
            .map { key, v in LeftoverGroup(bundleID: key, appName: v.first { $0.bundleID == key }?.appName ?? v[0].appName, items: v.sorted { $0.size > $1.size }) }
            .sorted { $0.totalSize > $1.totalSize }
    }

    /// Uninstall mode: files that belong to *this* installed app (exact identifier evidence).
    public func associatedItems(for app: InstalledApp, isCancelled: () -> Bool = { Task.isCancelled }) -> [LeftoverItem] {
        let fm = FileManager.default
        var out: [LeftoverItem] = []
        let nameLower = app.name.lowercased()
        for loc in locations() {
            guard let entries = try? fm.contentsOfDirectory(atPath: loc.path) else { continue }
            for e in entries {
                if isCancelled() { return out }
                var reason: LeftoverReason?
                var conf = LeftoverConfidence.high
                if let id = BundleIDParser.extract(fromEntryName: e), BundleIDParser.related(id, app.bundleID) { reason = .exactMatch(app.bundleID) }
                else if [.applicationSupport, .caches, .logs].contains(loc.kind), e.lowercased() == nameLower { reason = .nameOnly(e); conf = .medium }
                guard let reason, !Self.isSymlink(loc.path + "/" + e), let real = Self.realPath(loc.path + "/" + e) else { continue }
                var st = stat(); lstat(real, &st)
                let size = DiskSize.allocated(path: real, isCancelled: isCancelled)
                out.append(LeftoverItem(path: real, kind: loc.kind, bundleID: app.bundleID, appName: app.name, size: size.bytes,
                                        modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)), confidence: conf,
                                        reason: reason, requiresAdmin: loc.admin || st.st_uid != getuid(), restricted: false))
            }
        }
        return out
    }

    /// Symlinks are never candidates: resolving them could point the removal at an unrelated target.
    public static func isSymlink(_ p: String) -> Bool {
        var st = stat()
        return lstat(p, &st) != 0 || (st.st_mode & S_IFMT) == S_IFLNK
    }

    public static func realPath(_ p: String) -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        return realpath(p, &buf) != nil ? String(cString: buf) : nil
    }
}
