import Foundation

public struct MetricsSnapshot: Sendable {
    public var date: Date
    public var cpu: CPUSample?
    public var memory: MemorySample?
    public var battery: BatteryInfo?
    public var thermalPressure: ThermalPressure
    public var temperatures: TemperatureSet
    public var fans: Reading<[FanReading]>
    public var gpu: Reading<Double>
    public var diskIO: Reading<DiskRate>
    public var network: NetworkSnapshot
}

/// Owns all stateful samplers (they are not thread-safe) behind one actor.
public actor MetricsCollector {
    private let cpu = CPUMonitor()
    private let mem = MemoryMonitor()
    private let net = NetworkMonitor()
    private let smc = SMCReader()
    private lazy var temps = TemperatureProvider(smc: smc)
    private var lastDisk: (DiskCounters, UInt64)?
    public init() {}

    public func resetBaselines() { cpu.reset(); net.reset(); lastDisk = nil }

    public func collect() -> MetricsSnapshot {
        let battery = BatteryReader.read()
        var disk: Reading<DiskRate> = .unavailable("Disk throughput counters are not exposed by this Mac.")
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if let c = DiskIOReader.counters() {
            if let (p, t) = lastDisk, now > t, c.readBytes >= p.readBytes, c.writeBytes >= p.writeBytes {
                let dt = Double(now - t) / 1e9
                disk = .value(DiskRate(readBps: Double(c.readBytes - p.readBytes) / dt, writeBps: Double(c.writeBytes - p.writeBytes) / dt))
            } else { disk = .unavailable("Measuring…") }
            lastDisk = (c, now)
        }
        return MetricsSnapshot(date: Date(), cpu: cpu.sample(), memory: mem.sample(), battery: battery,
                               thermalPressure: .current, temperatures: temps.read(batteryTempC: battery?.temperatureC),
                               fans: smc.fans(), gpu: GPUReader.utilization(), diskIO: disk, network: net.sample())
    }
}

public actor ProcessCollector {
    private let sampler = ProcessSampler()
    private let conns = ConnectionMonitor()
    public init() {}
    public func reset() { sampler.reset() }
    public func processes() -> [ProcessRow] { sampler.sample() }
    public func connections(names: [Int32: String]) -> ConnectionSnapshot { conns.snapshot(names: names) }
    public func networkInfo() -> NetworkInfo { NetworkInfoProvider.read() }
}

// MARK: - Diagnosis (rule-based, from real measurements only)

public struct DiagnosisFinding: Identifiable, Sendable {
    public enum Severity: Int, Sendable { case info, warning, critical }
    public enum Code: String, Sendable { case allGood, highCPUProcess, memoryPressure, swapHeavy, lowDisk, thermal, batteryHealth, noFanHot }
    public var id: String { code.rawValue + args.joined() }
    public let severity: Severity
    public let code: Code
    public let args: [String]
}

public enum Diagnosis {
    public static func evaluate(snapshot s: MetricsSnapshot?, processes: [ProcessRow], diskFreeFraction: Double?, diskFreeBytes: UInt64?) -> [DiagnosisFinding] {
        var f: [DiagnosisFinding] = []
        if let top = processes.filter({ $0.cpu != nil && $0.pid != getpid() }).max(by: { $0.cpuSort < $1.cpuSort }), top.cpuSort > 80 {
            f.append(.init(severity: .warning, code: .highCPUProcess, args: [top.displayName, Fmt.number(top.cpuSort, digits: 0)]))
        }
        if let m = s?.memory {
            if m.pressure == .critical { f.append(.init(severity: .critical, code: .memoryPressure, args: [])) }
            else if m.pressure == .warning { f.append(.init(severity: .warning, code: .memoryPressure, args: [])) }
            if m.swapUsed > 4_000_000_000 { f.append(.init(severity: .warning, code: .swapHeavy, args: [Fmt.bytes(m.swapUsed)])) }
        }
        if let free = diskFreeBytes, let frac = diskFreeFraction, frac < 0.10 || free < 15_000_000_000 {
            f.append(.init(severity: frac < 0.05 ? .critical : .warning, code: .lowDisk, args: [Fmt.bytes(free)]))
        }
        if let t = s?.thermalPressure, t.rawValue >= 2 { f.append(.init(severity: t == .critical ? .critical : .warning, code: .thermal, args: [])) }
        if let h = s?.battery?.healthPercent, h < 80 { f.append(.init(severity: .warning, code: .batteryHealth, args: [Fmt.number(h, digits: 0)])) }
        if f.isEmpty { f.append(.init(severity: .info, code: .allGood, args: [])) }
        return f.sorted { $0.severity.rawValue > $1.severity.rawValue }
    }
    public static func overallSeverity(_ f: [DiagnosisFinding]) -> DiagnosisFinding.Severity { f.map(\.severity).max { $0.rawValue < $1.rawValue } ?? .info }
}
