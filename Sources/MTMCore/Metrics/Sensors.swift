import Foundation
import IOKit

// ─────────────────────────────────────────────────────────────────────────────
// UNOFFICIAL INTERFACES (documented in SECURITY.md / CODEX_HANDOFF.md)
//  1. IOHIDEventSystemClient temperature sensors (Apple Silicon) — private symbols.
//  2. AppleSMC user client (fans, Intel temperatures) — undocumented struct protocol.
// Both degrade to `.unavailable(reason)`; no value is ever invented.
// ─────────────────────────────────────────────────────────────────────────────

@_silgen_name("IOHIDEventSystemClientCreate")
private func _HIDClientCreate(_ allocator: CFAllocator?) -> UnsafeMutableRawPointer?
@_silgen_name("IOHIDEventSystemClientSetMatching")
private func _HIDClientSetMatching(_ client: UnsafeMutableRawPointer, _ matching: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices")
private func _HIDClientCopyServices(_ client: UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty")
private func _HIDServiceCopyProperty(_ service: UnsafeMutableRawPointer, _ key: CFString) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOHIDServiceClientCopyEvent")
private func _HIDServiceCopyEvent(_ service: UnsafeMutableRawPointer, _ type: Int64, _ options: Int32, _ timeout: Int64) -> UnsafeMutableRawPointer?
@_silgen_name("IOHIDEventGetFloatValue")
private func _HIDEventGetFloat(_ event: UnsafeMutableRawPointer, _ field: Int32) -> Double

public struct SensorReading: Identifiable, Sendable, Hashable {
    public enum Source: String, Sendable { case hid = "HID", smc = "SMC", battery = "Battery" }
    public var id: String { "\(source.rawValue):\(name)" }
    public let name: String
    public let celsius: Double
    public let source: Source
}

public struct TemperatureSet: Sendable {
    public var sensors: [SensorReading]
    public var cpu: Reading<Double>
    public var gpu: Reading<Double>
}

public final class HIDTemperatureReader {
    private var client: UnsafeMutableRawPointer?
    private var services: CFArray?
    private var names: [Int: String] = [:]

    public init() {
        guard let c = _HIDClientCreate(kCFAllocatorDefault) else { return }
        client = c
        // PrimaryUsagePage 0xFF00 / PrimaryUsage 5 = Apple vendor temperature sensors
        let match: [String: Any] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]
        _ = _HIDClientSetMatching(c, match as CFDictionary)
        services = _HIDClientCopyServices(c)?.takeRetainedValue()
        if let services {
            for i in 0..<CFArrayGetCount(services) {
                guard let p = CFArrayGetValueAtIndex(services, i) else { continue }
                let svc = UnsafeMutableRawPointer(mutating: p)
                if let prop = _HIDServiceCopyProperty(svc, "Product" as CFString)?.takeRetainedValue(),
                   let s = prop as? String { names[i] = s }
            }
        }
    }

    public var isSupported: Bool { (services.map { CFArrayGetCount($0) } ?? 0) > 0 }

    public func read() -> [SensorReading] {
        guard let services else { return [] }
        var out: [SensorReading] = []
        for i in 0..<CFArrayGetCount(services) {
            guard let p = CFArrayGetValueAtIndex(services, i) else { continue }
            let svc = UnsafeMutableRawPointer(mutating: p)
            // kIOHIDEventTypeTemperature = 15; field = type << 16
            guard let ev = _HIDServiceCopyEvent(svc, 15, 0, 0) else { continue }
            let v = _HIDEventGetFloat(ev, Int32(15 << 16))
            Unmanaged<AnyObject>.fromOpaque(ev).release()
            guard v > 1, v < 150 else { continue }
            out.append(SensorReading(name: names[i] ?? "Sensor \(i)", celsius: v, source: .hid))
        }
        return out
    }
}

// MARK: - SMC

public struct FanReading: Identifiable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let rpm: Double
    public let minRPM: Double?
    public let maxRPM: Double?
}

public final class SMCReader {
    private struct Vers { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0; var release: UInt16 = 0 }
    private struct PLimit { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0; var dataAttributes: UInt8 = 0 }
    private typealias Bytes32 = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                 UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
    private struct Param {
        var key: UInt32 = 0
        var vers = Vers()
        var pLimit = PLimit()
        var keyInfo = KeyInfo()
        var result: UInt8 = 0, status: UInt8 = 0, data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: Bytes32 = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    }

    private var conn: io_connect_t = 0
    public private(set) var isOpen = false

    public init() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return }
        defer { IOObjectRelease(svc) }
        isOpen = IOServiceOpen(svc, mach_task_self_, 0, &conn) == kIOReturnSuccess
    }
    deinit { if isOpen { IOServiceClose(conn) } }

    private static func fourCC(_ s: String) -> UInt32 { s.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) } }

    private func call(_ input: inout Param) -> Param? {
        var output = Param()
        var outSize = MemoryLayout<Param>.stride
        let kr = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<Param>.stride, &output, &outSize)
        return (kr == kIOReturnSuccess && output.result == 0) ? output : nil
    }

    /// Returns raw bytes and the 4-char type for a key.
    private func raw(_ key: String) -> (bytes: [UInt8], type: String)? {
        guard isOpen else { return nil }
        var inp = Param(); inp.key = Self.fourCC(key); inp.data8 = 9
        guard let info = call(&inp) else { return nil }
        var rd = Param(); rd.key = inp.key; rd.keyInfo.dataSize = info.keyInfo.dataSize; rd.data8 = 5
        guard let out = call(&rd) else { return nil }
        let bytes = withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(info.keyInfo.dataSize))) }
        var t = info.keyInfo.dataType.bigEndian
        let type = withUnsafeBytes(of: &t) { String(decoding: $0, as: UTF8.self) }
        return (bytes, type)
    }

    public func value(_ key: String) -> Double? {
        guard let (b, type) = raw(key), !b.isEmpty else { return nil }
        switch type {
        case "flt " where b.count >= 4:
            return Double(Float(bitPattern: UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24))
        case "sp78" where b.count >= 2: return Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1]))) / 256
        case "fpe2" where b.count >= 2: return Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4
        case "ui8 ": return Double(b[0])
        case "ui16" where b.count >= 2: return Double(UInt16(b[0]) << 8 | UInt16(b[1]))
        case "ui32" where b.count >= 4: return Double(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
        default: return nil
        }
    }

    public func fans() -> Reading<[FanReading]> {
        guard isOpen else { return .unavailable("The SMC could not be opened on this Mac.") }
        guard let n = value("FNum") else { return .unavailable("Fan information is not exposed by the SMC on this Mac.") }
        if n < 1 { return .unavailable("This Mac has no fan (passive cooling).") }
        var out: [FanReading] = []
        for i in 0..<Int(n) {
            if let rpm = value("F\(i)Ac") {
                out.append(FanReading(index: i, rpm: rpm, minRPM: value("F\(i)Mn"), maxRPM: value("F\(i)Mx")))
            }
        }
        return out.isEmpty ? .unavailable("The fan speed could not be read.") : .value(out)
    }

    /// Classic Intel temperature keys. On Apple Silicon these keys generally do not exist.
    public func intelTemperatures() -> [SensorReading] {
        let keys: [(String, String)] = [("TC0P", "CPU proximity"), ("TC0D", "CPU die"), ("TC0E", "CPU"), ("TC0F", "CPU"),
                                        ("TCXC", "CPU PECI"), ("TG0P", "GPU proximity"), ("TG0D", "GPU die"), ("TB0T", "Battery"), ("TA0P", "Ambient")]
        return keys.compactMap { k, n in value(k).flatMap { $0 > 1 && $0 < 150 ? SensorReading(name: n, celsius: $0, source: .smc) : nil } }
    }
}

/// Aggregates all temperature sources and derives CPU/GPU values *only* from real sensors.
public final class TemperatureProvider {
    private let hid = HIDTemperatureReader()
    private let smc: SMCReader
    public init(smc: SMCReader) { self.smc = smc }

    public func read(batteryTempC: Double?) -> TemperatureSet {
        var sensors = hid.read()
        if sensors.isEmpty { sensors = smc.intelTemperatures() }
        if let b = batteryTempC { sensors.append(SensorReading(name: "Battery", celsius: b, source: .battery)) }
        func pick(_ match: (String) -> Bool) -> Double? {
            sensors.filter { match($0.name.lowercased()) && $0.source != .battery }.map(\.celsius).max()
        }
        let cpu = pick { $0.contains("tdie") || $0.contains("cpu") || $0.contains("pacc") || $0.contains("eacc") }
        let gpu = pick { $0.contains("gpu") }
        return TemperatureSet(
            sensors: sensors.sorted { $0.name < $1.name },
            cpu: cpu.map { .value($0) } ?? .unavailable(hid.isSupported
                ? "No CPU sensor was found among the temperature sensors this Mac exposes."
                : "This Mac does not expose CPU temperature through the supported interfaces."),
            gpu: gpu.map { .value($0) } ?? .unavailable("No dedicated GPU temperature sensor is exposed (Apple Silicon reports the SoC die temperature as CPU)."))
    }
}
