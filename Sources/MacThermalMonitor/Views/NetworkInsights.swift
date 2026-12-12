import SwiftUI
import MTMCore
import UniformTypeIdentifiers

struct DiagnosisPane: View {
    @EnvironmentObject var hub: MonitorHub
    var downloads = false
    @State private var exportError = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Button { hub.diagnoseNetwork() } label: { Label(L("Diagnose Network Activity"),systemImage:"waveform.path.ecg") }
                    .buttonStyle(.borderedProminent).disabled(hub.diagnosing || hub.paused)
                if hub.diagnosing { ProgressView(L("Observing traffic and open files…")) }
                if let report = hub.networkReport {
                    Text(report.date.formatted()).foregroundStyle(.secondary)
                    if downloads {
                        if report.files.isEmpty { Text(L("No growing partial download file could be verified.")) }
                        ForEach(report.files) { file in
                            Card(title: URL(fileURLWithPath:file.path).lastPathComponent, icon:"arrow.down.doc") {
                                Text("PID \(String(file.pid)) · \(Fmt.bytes(UInt64(max(0,file.bytes))))")
                                Text(file.path).textSelection(.enabled)
                                if let container = file.container { Text("Container · \(container)") }
                                Text(L("Expected size, progress, remote host and ETA unavailable.")).foregroundStyle(.secondary)
                                Button(L("Reveal in Finder")) { revealInFinder(file.path) }
                            }
                        }
                    } else {
                        ForEach(Array(report.notes.enumerated()),id:\.offset) { _,line in Text(line).textSelection(.enabled) }
                        HStack {
                            Button(L("Copy report")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(report.redacted,forType:.string) }
                            Button(L("Export report")) {
                                let panel = NSSavePanel(); panel.nameFieldStringValue = "Vela-network.txt"; panel.allowedContentTypes = [.plainText]
                                if panel.runModal() == .OK, let url = panel.url {
                                    do { try report.redacted.write(to:url,atomically:true,encoding:.utf8) } catch { exportError = error.localizedDescription }
                                }
                            }
                        }
                        if !exportError.isEmpty { Text(exportError) }
                    }
                } else if !hub.diagnosing { Text(L("Run a short local inspection to collect evidence.")).foregroundStyle(.secondary) }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(20)
        }
    }
}

struct UsageHistoryPane: View {
    @EnvironmentObject var hub: MonitorHub
    @State private var days = 1
    @State private var rows: [UsageBucket] = []
    @State private var clear = false
    @AppStorage("networkRetention") private var retention = 30
    var body: some View {
        VStack(alignment:.leading) {
            Picker(L("Network History"),selection:$days) {
                Text(L("Today")).tag(0); Text("24 h").tag(1); Text("7 d").tag(7); Text("30 d").tag(30)
            }.pickerStyle(.segmented)
            Text(L("Minute bins cover observed intervals. Application counters can overlap VPN transport.")).font(.caption)
            List(rows,id:\.name) { row in
                VStack(alignment:.leading) {
                    Text(row.name == "@physical" ? L("Physical interfaces") : (row.name.hasPrefix("/") ? URL(fileURLWithPath:row.name).deletingPathExtension().lastPathComponent : String(row.name.dropFirst(5)))).bold()
                    Text("↓ \(Fmt.bytes(UInt64(row.received)))   ↑ \(Fmt.bytes(UInt64(row.sent)))    ·    \(L("Observed")) \(Fmt.duration(row.seconds))")
                    Text("\(L("Peak")) ↓ \(Fmt.rate(row.peakDown))   ↑ \(Fmt.rate(row.peakUp))     \(L("Average")) ↓ \(Fmt.rate(row.received/max(1,row.seconds)))   ↑ \(Fmt.rate(row.sent/max(1,row.seconds)))").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Stepper("\(L("Retention")) · \(retention) d",value:$retention,in:1...30)
                Spacer(); Button(L("Clear history")) { clear = true }
            }
        }.padding().task(id:days) {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(nanoseconds:5_000_000_000)
            }
        }.alert(L("Clear history"),isPresented:$clear) {
            Button(L("Clear history"),role:.destructive) { Task { await hub.journal.clear(); await reload() } }
            Button(L("Cancel"),role:.cancel) {}
        }
    }
    func reload() async { rows = await hub.journal.summary(since: days == 0 ? Calendar.current.startOfDay(for:Date()) : Date().addingTimeInterval(-86400 * Double(days))) }
}
