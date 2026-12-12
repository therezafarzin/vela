import Foundation

public enum StorageCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case applications, documents, downloads, desktop, photos, videos, music, archives, developer, caches, logs, iosBackups, trash,
         system, systemData, other
    public var id: String { rawValue }
}

public struct SizeNode: Identifiable, Codable, Sendable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var isDirectory: Bool
    public var allocated: UInt64 = 0        // blocks actually allocated on disk (st_blocks * 512)
    public var logical: UInt64 = 0          // sum of st_size
    public var fileCount: Int = 0
    public var children: [SizeNode] = []    // directories + large files only (see hiddenBytes)
    public var hiddenBytes: UInt64 = 0      // bytes in smaller items not listed individually
    public var hiddenCount: Int = 0
    public var restricted = false
    public var modified: Date?
    public init(path: String, name: String, isDirectory: Bool) { self.path = path; self.name = name; self.isDirectory = isDirectory }
}

public struct CategorySummary: Identifiable, Codable, Sendable {
    public var id: StorageCategory { category }
    public let category: StorageCategory
    public var allocated: UInt64
    public var logical: UInt64
    public var fileCount: Int
}

public struct LargeFile: Identifiable, Codable, Sendable {
    public var id: String { path }
    public let path: String
    public let allocated: UInt64
    public let category: StorageCategory
    public let modified: Date?
}

public struct VolumeInfo: Codable, Sendable {
    public var name: String
    public var format: String
    public var total: UInt64
    public var freeStrict: UInt64          // what `df` reports
    public var freeImportant: UInt64       // free + purgeable (what System Settings calls "Available")
    public var used: UInt64 { total > freeStrict ? total - freeStrict : 0 }
    public var usedFraction: Double { total == 0 ? 0 : Double(used) / Double(total) }
    public var purgeable: UInt64 { freeImportant > freeStrict ? freeImportant - freeStrict : 0 }
    public static func read(path: String = "/") -> VolumeInfo? {
        let u = URL(fileURLWithPath: path)
        guard let v = try? u.resourceValues(forKeys: [.volumeNameKey, .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey,
                                                      .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = v.volumeTotalCapacity, total > 0, let free = v.volumeAvailableCapacity, free >= 0, free <= total else { return nil }
        return VolumeInfo(name: v.volumeName ?? "Macintosh HD", format: v.volumeLocalizedFormatDescription ?? "",
                          total: UInt64(total), freeStrict: UInt64(free),
                          freeImportant: UInt64(min(Int64(total), max(Int64(free), v.volumeAvailableCapacityForImportantUsage ?? Int64(free)))))
    }
}

public struct StorageScanResult: Codable, Sendable {
    public var volume: VolumeInfo
    public var summaries: [CategorySummary]
    public var roots: [StorageCategory: [SizeNode]]
    public var restrictedPaths: [String]
    public var largeFiles: [LargeFile]
    /// used − Σ(measured categories). Never negative; if measurement exceeds `used`, `overcount` explains it
    /// (APFS clones/sparse files can make allocated sizes add up to more than the volume's used space).
    public var unattributed: UInt64
    public var overcount: UInt64
    public var localSnapshots: [String]
    public var finished: Date
    public var duration: TimeInterval
    public var cancelled: Bool
    public var hasFullDiskAccess: Bool
    public func summary(_ c: StorageCategory) -> CategorySummary? { summaries.first { $0.category == c } }
}

public struct ScanProgress: Sendable {
    public var scannedBytes: UInt64
    public var fileCount: Int
    public var expectedBytes: UInt64       // volume used space: the only measurable denominator
    public var currentPath: String
    public var categoryBytes: [StorageCategory: UInt64]
    public var fraction: Double { expectedBytes == 0 ? 0 : min(0.99, Double(scannedBytes) / Double(expectedBytes)) }
}

// MARK: - Rules

public struct ScanRoot: Sendable { public let path: String; public let category: StorageCategory }

public struct StorageRules: Sendable {
    public var home: String
    public var roots: [ScanRoot]
    /// A directory whose path equals a key switches to that category (its subtree is excluded from the parent's size).
    public var exactRules: [String: StorageCategory]
    public var skipPrefixes: [String]
    public var directoryNameRules: [String: StorageCategory]
    public var archiveExtensions: Set<String>
    public var archiveOverridable: Set<StorageCategory>

    public static func standard(home: String = NSHomeDirectory()) -> StorageRules {
        var exact: [String: StorageCategory] = [
            "\(home)/Documents": .documents, "\(home)/Desktop": .desktop, "\(home)/Downloads": .downloads,
            "\(home)/Pictures": .photos, "\(home)/Movies": .videos, "\(home)/Music": .music,
            "\(home)/.Trash": .trash, "\(home)/Applications": .applications,
            "\(home)/Library/Caches": .caches, "\(home)/Library/Logs": .logs, "\(home)/Library/Developer": .developer,
            "\(home)/Library/Application Support/MobileSync/Backup": .iosBackups,
            "\(home)/Developer": .developer, "\(home)/.npm": .developer, "\(home)/.cargo": .developer, "\(home)/.rustup": .developer,
            "\(home)/.gradle": .developer, "\(home)/.m2": .developer, "\(home)/.docker": .developer, "\(home)/.pyenv": .developer,
            "\(home)/.nvm": .developer, "\(home)/go": .developer, "\(home)/.cache": .caches, "\(home)/.swiftpm": .developer,
            "/opt/homebrew": .developer, "/usr/local": .developer
        ]
        exact["/private/var/folders"] = .caches
        let roots: [ScanRoot] = [
            ScanRoot(path: home, category: .other), ScanRoot(path: "/Applications", category: .applications),
            ScanRoot(path: "/System", category: .system), ScanRoot(path: "/Library", category: .system),
            ScanRoot(path: "/usr", category: .system), ScanRoot(path: "/bin", category: .system), ScanRoot(path: "/sbin", category: .system),
            ScanRoot(path: "/opt", category: .systemData), ScanRoot(path: "/private", category: .systemData),
            ScanRoot(path: "/Users/Shared", category: .other), ScanRoot(path: "/cores", category: .systemData)
        ]
        return StorageRules(
            home: home, roots: roots, exactRules: exact,
            skipPrefixes: ["/System/Volumes", "/Volumes", "/dev", "/net", "/home"],
            directoryNameRules: ["node_modules": .developer, "DerivedData": .developer, ".build": .developer, "Pods": .developer],
            archiveExtensions: ["zip", "dmg", "pkg", "iso", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "xip", "sparseimage", "sparsebundle"],
            archiveOverridable: [.documents, .downloads, .desktop, .other])
    }
}

public enum RemovalPolicy {
    /// Only plain user files in well-known user locations may be trashed from the Storage screen.
    public static func isEligible(path: String, home: String = NSHomeDirectory()) -> Bool {
        guard path.hasPrefix(home + "/"), !path.contains("/../") else { return false }
        let rel = String(path.dropFirst(home.count + 1)).split(separator: "/").map(String.init)
        guard let first = rel.first else { return false }
        if path.lowercased().contains(".app/") || path.lowercased().contains(".photoslibrary/") || path.lowercased().hasSuffix(".photoslibrary") { return false }
        switch first {
        case "Downloads", "Desktop", "Documents", "Movies", "Music", "Pictures", "Developer": return rel.count >= 2
        case "Library":
            guard rel.count >= 3 else { return false }
            if rel[1] == "Caches" || rel[1] == "Logs" { return true }
            if rel[1] == "Developer", rel.count >= 4, ["DerivedData", "Archives", "iOS DeviceSupport", "CoreSimulator"].contains(rel[2]) || rel[2] == "Xcode" { return rel.count >= 4 }
            if rel[1] == "Application Support", rel[2] == "MobileSync", rel.count >= 5, rel[3] == "Backup" { return true }
            return false
        default: return false
        }
    }
}
