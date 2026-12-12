import Foundation
import Darwin

/// A value that is either measured or explicitly unavailable (with a human-readable reason).
/// Used everywhere instead of fake zeros: "unavailable" is never the same as "0".
public enum Reading<T> {
    case value(T)
    case unavailable(String)
    public var value: T? { if case .value(let v) = self { return v }; return nil }
    public var reason: String? { if case .unavailable(let r) = self { return r }; return nil }
}
extension Reading: Sendable where T: Sendable {}

public final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    public init(_ v: Value) { value = v }
    @discardableResult
    public func with<R>(_ body: (inout Value) -> R) -> R {
        lock.lock(); defer { lock.unlock() }
        return body(&value)
    }
}

enum Sys {
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }
    static func int(_ name: String) -> Int64? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0 else { return nil }
        if size == 4 {
            var v: Int32 = 0
            guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
            return Int64(v)
        } else if size == 8 {
            var v: Int64 = 0
            guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
            return v
        }
        return nil
    }
    /// Converts a fixed-size C char tuple (e.g. kinfo_proc.p_comm) into a Swift string.
    static func string<T>(fromTuple t: T) -> String {
        withUnsafeBytes(of: t) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
    }
    static let machToNs: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(max(tb.denom, 1))
    }()
}

public enum Fmt {
    /// Set by the app when the language changes (enables Persian digits).
    public static var locale: Locale = .current
    private static var cache: [String: NumberFormatter] = [:]

    public static func number(_ v: Double, digits: Int = 1) -> String {
        let key = "\(locale.identifier)|\(digits)"
        let f: NumberFormatter
        if let c = cache[key] { f = c } else {
            f = NumberFormatter(); f.locale = locale; f.numberStyle = .decimal
            f.minimumFractionDigits = digits; f.maximumFractionDigits = digits
            cache[key] = f
        }
        return f.string(from: NSNumber(value: v)) ?? String(format: "%.\(digits)f", v)
    }
    public static func int(_ v: Int) -> String { number(Double(v), digits: 0) }

    /// Decimal (Finder-style, 1000-based) byte formatting with locale digits.
    public static func bytes(_ v: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var x = Double(v); var i = 0
        while x >= 1000, i < units.count - 1 { x /= 1000; i += 1 }
        let digits = i == 0 ? 0 : (x >= 100 ? 0 : (i >= 3 ? 2 : 1))
        return number(x, digits: digits) + " " + units[i]
    }
    public static func rate(_ bytesPerSecond: Double) -> String { bytes(UInt64(max(0, bytesPerSecond))) + "/s" }
    public static func percent(_ v: Double, digits: Int = 0) -> String { number(v, digits: digits) + "%" }

    public static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(int(d))d \(int(h))h" }
        if h > 0 { return "\(int(h))h \(int(m))m" }
        if m > 0 { return "\(int(m))m" }
        return "\(int(s))s"
    }
}

// MARK: - History

public enum MetricKind: String, CaseIterable, Sendable {
    case cpu, memory, netDown, netUp, cpuTemp, gpuTemp, gpu, diskRead, diskWrite, power, batteryPercent
}
public enum HistoryRange: String, CaseIterable, Identifiable, Sendable {
    case minute, fiveMinutes, hour, day
    public var id: String { rawValue }
    public var seconds: TimeInterval {
        switch self { case .minute: return 60; case .fiveMinutes: return 300; case .hour: return 3600; case .day: return 86400 }
    }
}
public struct HistoryPoint: Identifiable, Sendable {
    public let date: Date
    public let value: Double
    public var id: Date { date }
}

/// Two-tier in-memory ring: full-resolution for the last hour, 30-second means for the last day.
public final class HistoryStore {
    private var fine: [MetricKind: [HistoryPoint]] = [:]
    private var coarse: [MetricKind: [HistoryPoint]] = [:]
    private var bucket: [MetricKind: (start: Date, sum: Double, n: Int)] = [:]
    public init() {}

    public func append(_ kind: MetricKind, _ value: Double, at date: Date = Date()) {
        guard value.isFinite else { return }
        fine[kind, default: []].append(HistoryPoint(date: date, value: value))
        if let first = fine[kind]?.first, date.timeIntervalSince(first.date) > 3700 {
            let cutoff = date.addingTimeInterval(-3600)
            fine[kind]?.removeAll { $0.date < cutoff }
        }
        var b = bucket[kind] ?? (date, 0, 0)
        if date.timeIntervalSince(b.start) >= 30, b.n > 0 {
            coarse[kind, default: []].append(HistoryPoint(date: b.start.addingTimeInterval(15), value: b.sum / Double(b.n)))
            let cutoff = date.addingTimeInterval(-86400)
            coarse[kind]?.removeAll { $0.date < cutoff }
            b = (date, 0, 0)
        }
        b.sum += value; b.n += 1
        bucket[kind] = b
    }

    public func series(_ kind: MetricKind, range: HistoryRange, now: Date = Date()) -> [HistoryPoint] {
        let cutoff = now.addingTimeInterval(-range.seconds)
        var pts: [HistoryPoint]
        if range == .day {
            pts = (coarse[kind] ?? []).filter { $0.date >= cutoff }
            if let b = bucket[kind], b.n > 0 { pts.append(HistoryPoint(date: now, value: b.sum / Double(b.n))) }
        } else {
            pts = (fine[kind] ?? []).filter { $0.date >= cutoff }
        }
        return Self.downsample(pts, to: 300)
    }
    public func clear() { fine = [:]; coarse = [:]; bucket = [:] }

    public static func downsample(_ p: [HistoryPoint], to n: Int) -> [HistoryPoint] {
        guard p.count > n, n > 1 else { return p }
        let step = Double(p.count) / Double(n)
        return (0..<n).map { p[min(p.count - 1, Int(Double($0) * step))] }
    }
}

/// Resolves an executable path to its outermost .app bundle (used to group helper processes).
public final class AppIdentityResolver: @unchecked Sendable {
    public struct Identity: Sendable { public let appPath: String; public let name: String; public let bundleID: String? }
    public static let shared = AppIdentityResolver()
    private let lock = NSLock()
    private var cache: [String: Identity] = [:]

    public func identity(forExecutablePath path: String?) -> Identity? {
        guard let path, let r = path.range(of: ".app/") else { return nil }
        let full = String(path[..<r.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let appPath = "/" + full
        lock.lock(); defer { lock.unlock() }
        if let c = cache[appPath] { return c }
        let bundle = Bundle(path: appPath)
        let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
        let id = Identity(appPath: appPath, name: name, bundleID: bundle?.bundleIdentifier)
        cache[appPath] = id
        return id
    }
}
