import Foundation
import AppKit

public enum LeftoverKind: String, Codable, Sendable, CaseIterable {
    case applicationSupport, caches, preferences, logs, savedState, containers, groupContainers, launchAgents,
         httpStorages, webKit, cookies, applicationScripts, temporaryCaches, privilegedHelper, applicationBundle
}
public enum LeftoverConfidence: Int, Codable, Comparable, Sendable {
    case low = 0, medium = 1, high = 2
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}
/// Why an item was detected. The UI turns this into a localized sentence.
public enum LeftoverReason: Codable, Hashable, Sendable {
    case noInstalledApp(String)
    case previouslyInstalled(String, Date)
    case packageReceipt(String)
    case orphanLaunchItem(String)
    case vendorShared(String)
    case nameOnly(String)
    case exactMatch(String)
}

public struct LeftoverItem: Identifiable, Codable, Hashable, Sendable {
    public init(path: String, kind: LeftoverKind, bundleID: String, appName: String, size: UInt64, modified: Date?, confidence: LeftoverConfidence, reason: LeftoverReason, requiresAdmin: Bool, restricted: Bool) { self.path = path; self.kind = kind; self.bundleID = bundleID; self.appName = appName; self.size = size; self.modified = modified; self.confidence = confidence; self.reason = reason; self.requiresAdmin = requiresAdmin; self.restricted = restricted }
    public var id: String { path }
    public let path: String
    public let kind: LeftoverKind
    public let bundleID: String
    public var appName: String
    public var size: UInt64
    public let modified: Date?
    public let confidence: LeftoverConfidence
    public let reason: LeftoverReason
    public let requiresAdmin: Bool
    public let restricted: Bool
    /// Low-confidence items are review-only: shown, never selectable or removable from the UI.
    public var isEligible: Bool { confidence == .high && !restricted && (!requiresAdmin || path.hasPrefix("/Library/Caches/") || kind == .applicationBundle) }
    public var isAutoSelectable: Bool { isEligible && !requiresAdmin }
}

public struct LeftoverGroup: Identifiable, Sendable {
    public init(bundleID: String, appName: String, items: [LeftoverItem]) { self.bundleID = bundleID; self.appName = appName; self.items = items }
    public var id: String { bundleID }
    public let bundleID: String
    public let appName: String
    public let items: [LeftoverItem]
    public var totalSize: UInt64 { items.reduce(0) { $0 + $1.size } }
    public var kinds: [LeftoverKind] { Array(Set(items.map(\.kind))).sorted { $0.rawValue < $1.rawValue } }
    public var confidence: LeftoverConfidence { items.map(\.confidence).max() ?? .low }
    public var newestModification: Date? { items.compactMap(\.modified).max() }
}

public struct InstalledApp: Identifiable, Codable, Hashable, Sendable {
    public var id: String { bundleID }
    public let bundleID: String
    public let name: String
    public let path: String
    public let version: String?
}

public struct KnownApp: Codable, Sendable { public var name: String; public var firstSeen: Date; public var lastSeen: Date; public var path: String }

public struct InstalledAppIndex: Sendable {
    public var apps: [InstalledApp]
    public var allIDs: Set<String>            // includes nested helpers / XPC / extensions
    public var vendors: Set<String>
    public init(apps: [InstalledApp], nestedIDs: Set<String> = []) {
        self.apps = apps
        allIDs = Set(apps.map { $0.bundleID.lowercased() }).union(nestedIDs.map { $0.lowercased() })
        vendors = Set(allIDs.compactMap { BundleIDParser.vendor($0) })
    }

    public static func scan(extraRoots: [String] = []) -> InstalledAppIndex {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let roots = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                     "\(home)/Applications"] + extraRoots
        var apps: [InstalledApp] = [], nested = Set<String>()
        func readBundle(_ path: String) -> InstalledApp? {
            guard let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"), let id = info["CFBundleIdentifier"] as? String else { return nil }
            let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            return InstalledApp(bundleID: id, name: name, path: path, version: info["CFBundleShortVersionString"] as? String)
        }
        func scanDir(_ dir: String, depth: Int) {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for i in items {
                let p = dir + "/" + i
                if i.hasSuffix(".app") {
                    if let a = readBundle(p) { apps.append(a) }
                    for sub in ["Contents/Library/LoginItems", "Contents/XPCServices", "Contents/PlugIns", "Contents/Frameworks", "Contents/Library/LaunchServices"] {
                        for n in (try? fm.contentsOfDirectory(atPath: p + "/" + sub)) ?? [] {
                            let np = p + "/" + sub + "/" + n
                            if let d = NSDictionary(contentsOfFile: np + "/Contents/Info.plist") ?? NSDictionary(contentsOfFile: np + "/Info.plist"),
                               let id = d["CFBundleIdentifier"] as? String { nested.insert(id) }
                        }
                    }
                } else if depth < 2, (try? fm.contentsOfDirectory(atPath: p)) != nil, !i.hasPrefix(".") { scanDir(p, depth: depth + 1) }
            }
        }
        roots.forEach { scanDir($0, depth: 0) }
        for r in NSWorkspace.shared.runningApplications { if let id = r.bundleIdentifier { nested.insert(id) } }
        return InstalledAppIndex(apps: apps, nestedIDs: nested)
    }
}

public enum BundleIDParser {
    public static func isValid(_ s: String) -> Bool {
        s.range(of: "^[A-Za-z0-9][A-Za-z0-9-]*(\\.[A-Za-z0-9_-]+){2,}$", options: .regularExpression) != nil
    }
    /// Extracts a reverse-DNS identifier from a Library entry name (…plist, …savedState, group.…, TEAMID.…).
    public static func extract(fromEntryName name: String) -> String? {
        var n = name
        for suffix in [".plist", ".savedState", ".binarycookies", ".lockfile", ".sfl2", ".sfl3"] where n.hasSuffix(suffix) {
            n.removeLast(suffix.count); break
        }
        if n.hasPrefix("group.") { n.removeFirst(6) }
        else if let r = n.range(of: "^[A-Z0-9]{10}\\.", options: .regularExpression) { n.removeSubrange(r) }
        return isValid(n) ? n : nil
    }
    public static func vendor(_ id: String) -> String? {
        let p = id.lowercased().split(separator: ".")
        return p.count >= 2 ? p[0] + "." + p[1] : nil
    }
    /// Same identifier, or one is a dot-boundary prefix of the other (helpers, extensions, shared containers).
    public static func related(_ a: String, _ b: String) -> Bool {
        let x = a.lowercased(), y = b.lowercased()
        return x == y || x.hasPrefix(y + ".") || y.hasPrefix(x + ".")
    }
    public static func isProtected(_ id: String) -> Bool {
        let l = id.lowercased()
        return l.hasPrefix("com.apple.") || l.hasPrefix("apple.") || l == "com.apple" || l.hasPrefix("com.macthermalmonitor")
    }
}

public final class KnownAppsStore {
    public static let shared = KnownAppsStore()
    private let url: URL
    public init(url: URL = AppSupport.file("known-apps.json")) { self.url = url }
    public func load() -> [String: KnownApp] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder.iso.decode([String: KnownApp].self, from: $0) } ?? [:]
    }
    /// Records the currently installed apps so later removals leave an installation record ("seen installed on …").
    @discardableResult
    public func update(with apps: [InstalledApp]) -> [String: KnownApp] {
        var all = load()
        let now = Date()
        for a in apps where !BundleIDParser.isProtected(a.bundleID) {
            var k = all[a.bundleID] ?? KnownApp(name: a.name, firstSeen: now, lastSeen: now, path: a.path)
            k.lastSeen = now; k.name = a.name; k.path = a.path
            all[a.bundleID] = k
        }
        if let d = try? JSONEncoder.iso.encode(all) { try? d.write(to: url, options: .atomic) }
        return all
    }
}

public enum AppSupport {
    public static var directory: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacThermalMonitor", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    public static func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
}
extension JSONEncoder { static var iso: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted]; return e } }
extension JSONDecoder { static var iso: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d } }
