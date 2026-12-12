import SwiftUI
import MTMCore

struct DashboardView: View {
    @EnvironmentObject var hub: MonitorHub

    var severity: DiagnosisFinding.Severity { Diagnosis.overallSeverity(hub.findings) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hub.hardware.computerName).font(.title.weight(.semibold))
                        Text(hub.hardware.summary).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Pill(text: severity == .info ? L("HEALTHY") : (severity == .warning ? L("ATTENTION") : L("CRITICAL")),
                         color: severity == .info ? .green : (severity == .warning ? .orange : .red))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 16, alignment: .top)], spacing: 16) {
                    cpuCard; memoryCard; thermalCard; batteryCard; diskCard; networkCard; topProcesses
                }
                diagnosis
            }.padding(20)
        }
    }

    var cpuCard: some View {
        Card(title: L("CPU"), icon: "cpu") {
            if let c = hub.snapshot?.cpu {
                HStack(alignment: .lastTextBaseline) {
                    BigValue(text: Fmt.percent(c.total), color: loadColor(c.total)); Spacer()
                    Text("\(L("user")) \(Fmt.percent(c.user))  \(L("sys")) \(Fmt.percent(c.system))  \(L("idle")) \(Fmt.percent(c.idle))").font(.caption).foregroundStyle(.secondary)
                }
                HistoryChart(series: [ChartSeries(id: "cpu", color: .green, points: hub.history.series(.cpu, range: .fiveMinutes))], yMax: 100)
                HStack { Text(L("Load")).font(.caption).foregroundStyle(.secondary); Spacer()
                    Text("\(Fmt.number(c.load1, digits: 2)) / \(Fmt.number(c.load5, digits: 2)) / \(Fmt.number(c.load15, digits: 2))").font(.caption.monospacedDigit()) }
            } else { Text(L("Measuring…")).foregroundStyle(.secondary) }
        }
    }
    var memoryCard: some View {
        Card(title: L("Memory"), icon: "memorychip") {
            if let m = hub.snapshot?.memory {
                HStack(alignment: .lastTextBaseline) {
                    BigValue(text: Fmt.percent(m.usedFraction * 100), color: m.pressure == .normal ? .green : (m.pressure == .warning ? .orange : .red)); Spacer()
                    Text("\(Fmt.bytes(m.used)) / \(Fmt.bytes(m.total)) · \(L(m.pressure.rawValue))").font(.caption).foregroundStyle(.secondary)
                }
                HistoryChart(series: [ChartSeries(id: "mem", color: .green, points: hub.history.series(.memory, range: .fiveMinutes))], yMax: 100)
                HStack { Text(L("Swap")).font(.caption).foregroundStyle(.secondary); Spacer(); Text(Fmt.bytes(m.swapUsed)).font(.caption.monospacedDigit()) }
            }
        }
    }
    var thermalCard: some View {
        Card(title: L("Thermal"), icon: "thermometer.medium") {
            let tp = hub.snapshot?.thermalPressure ?? .nominal
            HStack { Circle().fill(tp == .nominal ? .green : (tp == .fair ? .yellow : .red)).frame(width: 10, height: 10)
                Text("\(L("Pressure")): \(thermalName(tp))").font(.title3.weight(.semibold)) }
            Text(tp == .nominal ? L("No throttling. Everything is running at full speed.") : L("macOS is reducing performance to control heat.")).font(.callout).foregroundStyle(.secondary)
            if let t = hub.snapshot?.temperatures {
                switch t.cpu { case .value(let v): Text("\(L("CPU")) \(Fmt.number(v, digits: 0)) °C").font(.callout.monospacedDigit())
                case .unavailable(let r): UnavailableNote(reason: r) }
            }
        }
    }
    var batteryCard: some View {
        Card(title: L("Battery"), icon: "battery.100") {
            if let b = hub.snapshot?.battery {
                HStack(alignment: .lastTextBaseline) {
                    BigValue(text: Fmt.percent(b.percent)); Spacer()
                    Text(b.isCharging ? L("charging") : (b.onExternalPower ? L("on AC") : L("on battery"))).font(.caption).foregroundStyle(.secondary)
                }
                UsageBar(fraction: b.percent / 100, tint: b.percent < 20 ? .red : .green)
                if let c = b.cycleCount { Text("\(Fmt.int(c)) \(L("cycles"))").font(.caption).foregroundStyle(.secondary) }
            } else { UnavailableNote(reason: "No battery detected on this Mac.") }
        }
    }
    var diskCard: some View {
        Card(title: L("Disk"), icon: "internaldrive") {
            if let d = hub.volume {
                BigValue(text: Fmt.percent((d.usedFraction) * 100), color: loadColor((d.usedFraction) * 100))
                UsageBar(fraction: d.usedFraction, tint: loadColor((d.usedFraction) * 100))
                Text("\(Fmt.bytes(d.freeStrict)) \(L("free"))").font(.caption).foregroundStyle(.secondary)
            } else { Text("—") }
            Button(L("Analyze storage…")) { hub.selection = .storage }.buttonStyle(.link)
        }
    }
    var networkCard: some View {
        Card(title: L("Network"), icon: "network") {
            HStack(spacing: 24) {
                VStack(alignment: .leading) { Text(L("Download")).font(.caption).foregroundStyle(.secondary); Text(hub.snapshot?.network.downBps.map(Fmt.rate) ?? "—").font(.title3.monospacedDigit()) }
                VStack(alignment: .leading) { Text(L("Upload")).font(.caption).foregroundStyle(.secondary); Text(hub.snapshot?.network.upBps.map(Fmt.rate) ?? "—").font(.title3.monospacedDigit()) }
            }
            Button(L("Open Network")) { hub.selection = .network }.buttonStyle(.link)
        }
    }
    var topProcesses: some View {
        Card(title: L("Top processes"), icon: "list.bullet") {
            let top = hub.processes.filter { $0.cpu != nil }.sorted { $0.cpuSort > $1.cpuSort }.prefix(6)
            if top.isEmpty { Text(L("Measuring…")).foregroundStyle(.secondary) }
            ForEach(Array(top)) { p in
                HStack { AppIconView(path: p.appPath); Text(p.displayName).lineLimit(1); Spacer()
                    Text(Fmt.bytes(p.memorySort)).font(.caption).foregroundStyle(.secondary)
                    Text(Fmt.number(p.cpuSort, digits: 1) + "%").font(.callout.monospacedDigit()).foregroundStyle(loadColor(p.cpuSort)).frame(width: 60, alignment: .trailing) }
            }
            Button(L("Open Processes")) { hub.selection = .processes }.buttonStyle(.link)
        }
    }
    var diagnosis: some View {
        Card(title: L("Diagnosis"), icon: "stethoscope") {
            ForEach(hub.findings) { f in
                Label(findingText(f), systemImage: f.severity == .info ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(f.severity == .info ? .green : (f.severity == .warning ? .orange : .red))
            }
        }
    }
    func findingText(_ f: DiagnosisFinding) -> String {
        switch f.code {
        case .allGood: return L("Everything looks healthy.")
        case .highCPUProcess: return L("%@ is using %@%% CPU.", f.args[0], f.args[1])
        case .memoryPressure: return L("Memory pressure is elevated. Close memory-heavy apps.")
        case .swapHeavy: return L("%@ of swap is in use, which can slow the Mac down.", f.args[0])
        case .lowDisk: return L("Only %@ of disk space is free.", f.args[0])
        case .thermal: return L("macOS is limiting performance because of heat.")
        case .batteryHealth: return L("Battery capacity is %@%% of its original design.", f.args[0])
        case .noFanHot: return ""
        }
    }
}
func thermalName(_ t: ThermalPressure) -> String {
    switch t { case .nominal: return L("Nominal"); case .fair: return L("Fair"); case .serious: return L("Serious"); case .critical: return L("Critical") }
}
