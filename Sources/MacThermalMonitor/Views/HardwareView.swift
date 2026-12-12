import SwiftUI
import MTMCore

struct HardwareView: View {
    @EnvironmentObject var hub: MonitorHub
    @State private var range: HistoryRange = .fiveMinutes

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Text(L("History range")).foregroundStyle(.secondary); RangePicker(range: $range); Spacer() }
                Card(title: L("This Mac"), icon: "laptopcomputer") {
                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 4) {
                        r(L("Model identifier"), hub.hardware.modelIdentifier); r(L("Chip"), hub.hardware.chip)
                        r(L("Cores"), "\(hub.hardware.physicalCores) / \(hub.hardware.logicalCores)" + (hub.hardware.performanceCores.map { " (\($0)P + \(hub.hardware.efficiencyCores ?? 0)E)" } ?? ""))
                        r(L("Memory"), Fmt.bytes(hub.hardware.memoryBytes)); r("macOS", hub.hardware.osVersion)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 420), spacing: 16, alignment: .top)], spacing: 16) {
                    cpuCard; gpuCard; temperatureCard; fanCard; powerCard; batteryCard; diskCard
                }
            }.padding(20)
        }
    }
    func r(_ k: String, _ v: String) -> some View { GridRow { Text(k).foregroundStyle(.secondary); Text(v).textSelection(.enabled) } }

    var cpuCard: some View {
        Card(title: L("CPU"), icon: "cpu") {
            if let c = hub.snapshot?.cpu {
                BigValue(text: Fmt.percent(c.total), color: loadColor(c.total))
                HistoryChart(series: [ChartSeries(id: "cpu", color: .green, points: hub.history.series(.cpu, range: range))], yMax: 100)
                Text(L("Per-core activity")).font(.caption).foregroundStyle(.secondary)
                ForEach(Array(c.perCore.enumerated()), id: \.offset) { i, v in
                    HStack { Text("\(L("Core")) \(Fmt.int(i + 1))").font(.caption).frame(width: 60, alignment: .leading); UsageBar(fraction: v / 100, tint: loadColor(v)); Text(Fmt.percent(v)).font(.caption.monospacedDigit()).frame(width: 46, alignment: .trailing) }
                }
            } else { Text(L("Measuring…")).foregroundStyle(.secondary) }
        }
    }
    var gpuCard: some View {
        Card(title: L("GPU"), icon: "display") {
            switch hub.snapshot?.gpu {
            case .value(let v): BigValue(text: Fmt.percent(v), color: loadColor(v))
                HistoryChart(series: [ChartSeries(id: "gpu", color: .purple, points: hub.history.series(.gpu, range: range))], yMax: 100)
            case .unavailable(let r): UnavailableNote(reason: r)
            case nil: Text(L("Measuring…")).foregroundStyle(.secondary)
            }
        }
    }
    var temperatureCard: some View {
        Card(title: L("Temperatures"), icon: "thermometer.medium") {
            if let t = hub.snapshot?.temperatures {
                HStack(spacing: 24) {
                    tempBlock(L("CPU"), t.cpu); tempBlock(L("GPU"), t.gpu)
                }
                HistoryChart(series: [ChartSeries(id: "cpu", color: .red, points: hub.history.series(.cpuTemp, range: range)), ChartSeries(id: "gpu", color: .orange, points: hub.history.series(.gpuTemp, range: range))], format: { Fmt.number($0, digits: 0) + "°" })
                DisclosureGroup("\(L("All sensors")) (\(Fmt.int(t.sensors.count)))") {
                    if t.sensors.isEmpty { Text(L("No temperature sensors are exposed by this Mac.")).font(.caption).foregroundStyle(.secondary) }
                    ForEach(t.sensors) { s in HStack { Text(s.name).font(.caption); Spacer(); Text(s.source.rawValue).font(.caption2).foregroundStyle(.secondary); Text(Fmt.number(s.celsius, digits: 1) + " °C").font(.caption.monospacedDigit()) } }
                }
                Text(L("Sensor access on Apple Silicon uses an undocumented system interface and may change with macOS updates.")).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
    func tempBlock(_ title: String, _ r: Reading<Double>) -> some View {
        VStack(alignment: .leading) { Text(title).font(.caption).foregroundStyle(.secondary)
            switch r { case .value(let v): Text(Fmt.number(v, digits: 0) + " °C").font(.title2.monospacedDigit()); case .unavailable(let why): Text("—").font(.title2).help(L(why)) } }
    }
    var fanCard: some View {
        Card(title: L("Fans"), icon: "fan") {
            switch hub.snapshot?.fans {
            case .value(let fans): ForEach(fans) { f in HStack { Text("\(L("Fan")) \(Fmt.int(f.index + 1))"); Spacer(); Text("\(Fmt.int(Int(f.rpm))) rpm").monospacedDigit(); if let mx = f.maxRPM { Text("/ \(Fmt.int(Int(mx)))").foregroundStyle(.secondary).font(.caption) } } }
            case .unavailable(let r): UnavailableNote(reason: r)
            case nil: Text(L("Measuring…")).foregroundStyle(.secondary)
            }
            Text(L("This app only reads fan speed. It never changes fan or power settings.")).font(.caption2).foregroundStyle(.secondary)
        }
    }
    var powerCard: some View {
        Card(title: L("Power"), icon: "bolt") {
            if let w = hub.snapshot?.battery?.powerW {
                Text("\(w >= 0 ? "+" : "−")\(Fmt.number(abs(w), digits: 1)) W").font(.title2.monospacedDigit())
                Text(w >= 0 ? L("Battery is receiving power") : L("Battery is supplying power")).font(.caption).foregroundStyle(.secondary)
                HistoryChart(series: [ChartSeries(id: "p", color: .yellow, points: hub.history.series(.power, range: range))], format: { Fmt.number($0, digits: 0) + "W" })
            } else { UnavailableNote(reason: "Battery power is not available on this Mac.") }
            Text(L("Per-component power (CPU/GPU/ANE) needs privileged tools such as powermetrics and is not shown.")).font(.caption2).foregroundStyle(.secondary)
        }
    }
    var batteryCard: some View {
        Card(title: L("Battery"), icon: "battery.100") {
            if let b = hub.snapshot?.battery {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 4) {
                    r(L("Charge"), Fmt.percent(b.percent)); if let c = b.cycleCount { r(L("Cycle count"), Fmt.int(c)) }
                    if let h = b.healthPercent { r(L("Capacity vs design"), Fmt.percent(h) + (b.conditionIsNormal == true ? " · " + L("Normal") : " · " + L("Reduced"))) }
                    if let t = b.temperatureC { r(L("Temperature"), Fmt.number(t, digits: 1) + " °C") }
                    if let v = b.voltageV { r(L("Voltage"), Fmt.number(v, digits: 2) + " V") }
                    if let tr = b.timeRemainingMinutes { r(L("Time remaining"), Fmt.duration(Double(tr) * 60)) }
                }
            } else { UnavailableNote(reason: "No battery detected on this Mac.") }
        }
    }
    var diskCard: some View {
        Card(title: L("Disk activity"), icon: "internaldrive") {
            switch hub.snapshot?.diskIO {
            case .value(let d): HStack(spacing: 24) { VStack(alignment: .leading) { Text(L("Read")).font(.caption).foregroundStyle(.secondary); Text(Fmt.rate(d.readBps)).monospacedDigit() }
                VStack(alignment: .leading) { Text(L("Write")).font(.caption).foregroundStyle(.secondary); Text(Fmt.rate(d.writeBps)).monospacedDigit() } }
                HistoryChart(series: [ChartSeries(id: "r", color: .blue, points: hub.history.series(.diskRead, range: range)), ChartSeries(id: "w", color: .orange, points: hub.history.series(.diskWrite, range: range))], format: Fmt.rate)
            case .unavailable(let r): UnavailableNote(reason: r)
            case nil: Text(L("Measuring…")).foregroundStyle(.secondary)
            }
        }
    }
}
