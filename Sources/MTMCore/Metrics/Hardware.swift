import Foundation
import IOKit

// MARK: - IORegistry helpers

func forEachService(matching name: String, _ body: (io_registry_entry_t) -> Void) {
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &it) == KERN_SUCCESS else { return }
    defer { IOObjectRelease(it) }
    var svc = IOIteratorNext(it)
    while svc != 0 {
        body(svc)
        IOObjectRelease(svc)
        svc = IOIteratorNext(it)
    }
}
func registryProperties(_ svc: io_registry_entry_t) -> [String: Any]? {
    var props: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let d = props?.takeRetainedValue() as? [String: Any] else { return nil }
    return d
}

// MARK: - Battery (AppleSmartBattery, IORegistry)

public struct BatteryInfo: Sendable {
    public var percent: Double
    public var isCharging: Bool
    public var onExternalPower: Bool
    public var fullyCharged: Bool
    public var cycleCount: Int?
    public var temperatureC: Double?
    public var voltageV: Double?
    public var amperageA: Double?
    /// Signed: positive while charging, negative while discharging. Computed from voltage x amperage.
    public var powerW: Double?
    public var healthPercent: Double?
    public var designCapacitymAh: Int?
    public var maxCapacitymAh: Int?
    public var timeRemainingMinutes: Int?
    /// "Normal" when measured capacity >= 80% of design capacity (derived, not Apple's own label).
    public var conditionIsNormal: Bool? { healthPercent.map { $0 >= 80 } }
}

public enum BatteryReader {
    public static func read() -> BatteryInfo? {
        var result: BatteryInfo?
        forEachService(matching: "AppleSmartBattery") { svc in
            guard result == nil, let d = registryProperties(svc) else { return }
            func num(_ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
            func signed(_ k: String) -> Double? { (d[k] as? NSNumber).map { Double(Int64(truncatingIfNeeded: $0.uint64Value)) } }
            let cur = num("CurrentCapacity") ?? 0
            let max = num("MaxCapacity") ?? 100
            let raw = num("AppleRawMaxCapacity")
            let design = num("DesignCapacity")
            let volt = num("Voltage").map { $0 / 1000 }
            let amp = signed("Amperage").map { $0 / 1000 }
            var tr: Int? = (d["TimeRemaining"] as? NSNumber)?.intValue
            if let t = tr, t <= 0 || t >= 65535 { tr = nil }
            var health: Double?
            if let design, design > 0 { health = ((raw ?? num("NominalChargeCapacity") ?? max) / design) * 100 }
            if let h = health, h > 120 || h <= 0 { health = nil }
            result = BatteryInfo(
                percent: max > 0 ? cur / max * 100 : cur,
                isCharging: (d["IsCharging"] as? Bool) ?? false,
                onExternalPower: (d["ExternalConnected"] as? Bool) ?? false,
                fullyCharged: (d["FullyCharged"] as? Bool) ?? false,
                cycleCount: (d["CycleCount"] as? NSNumber)?.intValue,
                temperatureC: num("Temperature").map { $0 / 100 },
                voltageV: volt, amperageA: amp,
                powerW: (volt != nil && amp != nil) ? volt! * amp! : nil,
                healthPercent: health,
                designCapacitymAh: design.map(Int.init), maxCapacitymAh: raw.map(Int.init),
                timeRemainingMinutes: tr)
        }
        return result
    }
}

// MARK: - GPU utilization & disk I/O (IORegistry performance statistics)

public enum GPUReader {
    public static func utilization() -> Reading<Double> {
        var best: Double?
        forEachService(matching: "IOAccelerator") { svc in
            guard let d = registryProperties(svc), let perf = d["PerformanceStatistics"] as? [String: Any] else { return }
            if let u = (perf["Device Utilization %"] as? NSNumber)?.doubleValue ?? (perf["GPU Activity(%)"] as? NSNumber)?.doubleValue {
                best = Swift.max(best ?? 0, u)
            }
        }
        if let best { return .value(best) }
        return .unavailable("This Mac does not expose GPU utilization statistics.")
    }
}

public struct DiskCounters: Sendable { public var readBytes: UInt64; public var writeBytes: UInt64 }
public struct DiskRate: Sendable { public var readBps: Double; public var writeBps: Double }

public enum DiskIOReader {
    public static func counters() -> DiskCounters? {
        var r: UInt64 = 0, w: UInt64 = 0, found = false
        forEachService(matching: "IOBlockStorageDriver") { svc in
            guard let d = registryProperties(svc), let s = d["Statistics"] as? [String: Any] else { return }
            r += (s["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            w += (s["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            found = true
        }
        return found ? DiskCounters(readBytes: r, writeBytes: w) : nil
    }
}
