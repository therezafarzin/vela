import Foundation
import Darwin

// MARK: - Hardware identity

public struct HardwareInfo: Sendable {
    public let computerName: String
    public let modelIdentifier: String
    public let chip: String
    public let performanceCores: Int?
    public let efficiencyCores: Int?
    public let logicalCores: Int
    public let physicalCores: Int
    public let memoryBytes: UInt64
    public let osVersion: String
    public let isAppleSilicon: Bool

    public static func current() -> HardwareInfo {
        let arm = (Sys.int("hw.optional.arm64") ?? 0) == 1
        return HardwareInfo(
            computerName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            modelIdentifier: Sys.string("hw.model") ?? "Mac",
            chip: Sys.string("machdep.cpu.brand_string") ?? (arm ? "Apple Silicon" : "Intel"),
            performanceCores: Sys.int("hw.perflevel0.physicalcpu").map(Int.init),
            efficiencyCores: Sys.int("hw.perflevel1.physicalcpu").map(Int.init),
            logicalCores: Int(Sys.int("hw.logicalcpu") ?? Int64(ProcessInfo.processInfo.activeProcessorCount)),
            physicalCores: Int(Sys.int("hw.physicalcpu") ?? 0),
            memoryBytes: UInt64(Sys.int("hw.memsize") ?? Int64(ProcessInfo.processInfo.physicalMemory)),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            isAppleSilicon: arm)
    }
    /// e.g. "Apple M4 · 10 cores (4P+6E) · 16 GB · macOS 15.2"
    public var summary: String {
        var cores = "\(physicalCores) cores"
        if let p = performanceCores, let e = efficiencyCores { cores += " (\(p)P+\(e)E)" }
        return "\(chip) · \(cores) · \(Fmt.bytes(memoryBytes).replacingOccurrences(of: ".00", with: "")) · \(osVersion)"
    }
}

// MARK: - CPU

public struct CPUSample: Sendable {
    public var user: Double, system: Double, idle: Double
    public var perCore: [Double]
    public var load1: Double, load5: Double, load15: Double
    public var total: Double { max(0, min(100, user + system)) }
}

public final class CPUMonitor {
    private var previous: [[UInt32]] = []
    public init() {}
    public func reset() { previous = [] }

    /// Returns nil for the first call (needs a baseline).
    public func sample() -> CPUSample? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        var current: [[UInt32]] = []
        for i in 0..<Int(count) {
            current.append((0..<states).map { UInt32(bitPattern: info[i * states + $0]) })
        }
        defer { previous = current }
        guard previous.count == current.count, !current.isEmpty else { return nil }

        var perCore: [Double] = []
        var tu = 0.0, ts = 0.0, ti = 0.0
        for i in 0..<current.count {
            let c = current[i], p = previous[i]
            let u = Double((c[Int(CPU_STATE_USER)] &- p[Int(CPU_STATE_USER)]) &+ (c[Int(CPU_STATE_NICE)] &- p[Int(CPU_STATE_NICE)]))
            let s = Double(c[Int(CPU_STATE_SYSTEM)] &- p[Int(CPU_STATE_SYSTEM)])
            let idle = Double(c[Int(CPU_STATE_IDLE)] &- p[Int(CPU_STATE_IDLE)])
            let t = u + s + idle
            perCore.append(t > 0 ? (u + s) / t * 100 : 0)
            tu += u; ts += s; ti += idle
        }
        let total = tu + ts + ti
        guard total > 0 else { return nil }
        var l = [Double](repeating: 0, count: 3)
        getloadavg(&l, 3)
        return CPUSample(user: tu / total * 100, system: ts / total * 100, idle: ti / total * 100,
                         perCore: perCore, load1: l[0], load5: l[1], load15: l[2])
    }
}

// MARK: - Memory

public enum MemoryPressure: String, Sendable { case normal, warning, critical, unknown }

public struct MemorySample: Sendable {
    public var total: UInt64
    public var used: UInt64          // app + wired + compressed (Activity Monitor "Memory Used")
    public var app: UInt64
    public var wired: UInt64
    public var compressed: UInt64
    public var cached: UInt64        // file-backed + purgeable
    public var free: UInt64
    public var swapUsed: UInt64
    public var swapTotal: UInt64
    public var pressure: MemoryPressure
    public var usedFraction: Double { total == 0 ? 0 : Double(used) / Double(total) }
}

public final class MemoryMonitor {
    public init() {}
    public func sample() -> MemorySample? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let page = UInt64(getpagesize())
        let total = UInt64(Sys.int("hw.memsize") ?? 0)
        let app = (UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)) * page
        let wired = UInt64(stats.wire_count) * page
        let compressed = UInt64(stats.compressor_page_count) * page
        let cached = (UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)) * page
        let free = UInt64(stats.free_count) * page
        var sw = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let swapOK = sysctlbyname("vm.swapusage", &sw, &size, nil, 0) == 0
        let level = Sys.int("kern.memorystatus_vm_pressure_level") ?? 0
        let pressure: MemoryPressure = level == 1 ? .normal : (level == 2 ? .warning : (level == 4 ? .critical : .unknown))
        return MemorySample(total: total, used: app + wired + compressed, app: app, wired: wired,
                            compressed: compressed, cached: cached, free: free,
                            swapUsed: swapOK ? sw.xsu_used : 0, swapTotal: swapOK ? sw.xsu_total : 0, pressure: pressure)
    }
}

// MARK: - Thermal pressure (documented API)

public enum ThermalPressure: Int, Sendable {
    case nominal, fair, serious, critical
    public static var current: ThermalPressure {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
    }
}
