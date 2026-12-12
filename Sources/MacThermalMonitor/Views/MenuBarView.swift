import SwiftUI
import MTMCore

struct MenuBarPopover: View {
    @EnvironmentObject var hub: MonitorHub
    @Environment(\.openWindow) var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(hub.hardware.computerName).font(.headline)
            if let s = hub.snapshot {
                line(L("CPU"), s.cpu.map { Fmt.percent($0.total) } ?? "—")
                line(L("Temperature"), s.temperatures.cpu.value.map { Fmt.number($0, digits: 0) + " °C" } ?? "—")
                line(L("Memory"), s.memory.map { "\(Fmt.percent($0.usedFraction * 100)) · \(L($0.pressure.rawValue))" } ?? "—")
                line(L("Download"), s.network.downBps.map(Fmt.rate) ?? "—"); line(L("Upload"), s.network.upBps.map(Fmt.rate) ?? "—")
                if let b = s.battery { line(L("Battery"), Fmt.percent(b.percent) + (b.isCharging ? " ⚡" : "")) }
                line(L("Thermal pressure"), thermalName(s.thermalPressure))
            } else { ProgressView() }
            Divider()
            line(L("Today"),Fmt.bytes(hub.todayRx + hub.todayTx))
            if let info = hub.networkInfo { line("VPN",info.vpn.map(\.name).joined(separator:", ").isEmpty ? "—" : info.vpn.map(\.name).joined(separator:", ")) }
            ForEach(Array(hub.appNetwork.filter { $0.bandwidth > 0 }.prefix(5))) { app in line(app.name,Fmt.rate(app.bandwidth)) }
            if let report = hub.networkReport { line(L("Active Downloads"),"\(report.files.count) · \(report.date.formatted(date:.omitted,time:.shortened))") }
            Button(L("Diagnose Network Activity")) { openWindow(id:"main"); NSApp.activate(ignoringOtherApps:true); hub.diagnoseNetwork() }
            Button(L("Open Vela")) { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
            Button(L("Open Activity Monitor")) { openActivityMonitor() }
            Button(L("Quit")) { NSApp.terminate(nil) }.keyboardShortcut("q")
        }.padding(14).frame(width: 300).onAppear { hub.menuVisible = true }.onDisappear { hub.menuVisible = false }
    }
    func line(_ k: String, _ v: String) -> some View { HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).monospacedDigit() } }
}
