import SwiftUI
import MTMCore

struct PortsView: View {
    @EnvironmentObject var hub: MonitorHub
    @EnvironmentObject var settings: AppSettings
    enum Scope: String, CaseIterable, Identifiable { case listening, active, incoming, outgoing, localhost, external, all
        var id: String { rawValue }
        var title: String { switch self { case .listening: return L("Listening"); case .active: return L("Active"); case .incoming: return L("Incoming")
            case .outgoing: return L("Outgoing"); case .localhost: return L("Localhost"); case .external: return L("External"); case .all: return L("All") } } }
    @State private var scope: Scope = .listening
    @State private var proto = 0
    @State private var stateFilter = "any"
    @State private var search = ""
    @State private var grouped = true
    @State private var selected: ConnectionRow?

    init(scope: Scope = .listening) { _scope = State(initialValue: scope) }

    var rows: [ConnectionRow] {
        let procs = Dictionary(hub.processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        return (hub.connections?.rows ?? []).filter { r in
            let p = procs[r.pid]
            if !settings.showAllProcesses, let p, ProcessGuard.evaluate(pid: p.pid, uid: p.uid, path: p.path, name: p.name) != .eligible, p.uid != getuid() { return false }
            switch scope {
            case .listening: if !r.isListening { return false }
            case .active: if r.isListening || r.state == .timeWait { return false }
            case .incoming: if r.direction != .incoming { return false }
            case .outgoing: if r.direction != .outgoing { return false }
            case .localhost: if r.scope != .localhost { return false }
            case .external: if r.scope != .external { return false }
            case .all: break
            }
            if proto == 1 && r.proto != .tcp { return false }; if proto == 2 && r.proto != .udp { return false }
            if stateFilter != "any" && r.state.rawValue != stateFilter { return false }
            if !search.isEmpty, !(r.processName.localizedCaseInsensitiveContains(search) || String(r.localPort) == search || String(r.remotePort) == search
                || r.remoteAddress.contains(search) || r.localAddress.contains(search)) { return false }
            return true
        }.sorted { ($0.processName.lowercased(), $0.localPort) < ($1.processName.lowercased(), $1.localPort) }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("", selection: $scope) { ForEach(Scope.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
                    HStack {
                        Picker(L("Protocol"), selection: $proto) { Text(L("Any")).tag(0); Text("TCP").tag(1); Text("UDP").tag(2) }.frame(width: 170)
                        Picker(L("State"), selection: $stateFilter) { Text(L("Any")).tag("any"); Text(L("Listen")).tag("Listen"); Text(L("Established")).tag("Established"); Text(L("Time wait")).tag("Time wait") }.frame(width: 190)
                        Toggle(L("Group by app"), isOn: $grouped).toggleStyle(.checkbox)
                        Toggle(L("Show all processes"), isOn: $settings.showAllProcesses).toggleStyle(.checkbox).help(L("Include system and other users' processes"))
                        Spacer()
                    }
                }.padding(12)
                if let c = hub.connections, c.unreadableProcessCount > 0 {
                    Text(L("%@ processes could not be inspected (they belong to the system or other users). Their sockets are unavailable, not absent.", Fmt.int(c.unreadableProcessCount)))
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                if hub.connections == nil { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if rows.isEmpty { EmptyState(icon: "point.3.connected.trianglepath.dotted", title: L("No matching connections"), message: L("Try another filter or enable 'Show all processes'.")) }
                else { list }
            }.frame(minWidth: 560)
            if let s = selected { PortInspector(row: s).frame(minWidth: 300, idealWidth: 340, maxWidth: 420) }
        }
        .searchable(text: $search, prompt: L("Search port, process or address"))
    }

    @ViewBuilder var list: some View {
        let procs = Dictionary(hub.processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        List(selection: Binding(get: { selected?.id }, set: { id in selected = rows.first { $0.id == id } })) {
            if grouped {
                ForEach(Dictionary(grouping: rows, by: \.pid).sorted { ($0.value[0].processName.lowercased()) < ($1.value[0].processName.lowercased()) }, id: \.key) { pid, rs in
                    Section {
                        ForEach(rs) { r in ConnectionLine(row: r).tag(r.id) }
                    } header: {
                        HStack { AppIconView(path: procs[pid]?.appPath); Text(procs[pid]?.displayName ?? rs[0].processName).font(.headline)
                            Text("PID \(Int(pid)) · \(Fmt.int(rs.count))").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            } else { ForEach(rows) { ConnectionLine(row: $0, showProcess: true).tag($0.id) } }
        }
    }
}

struct ConnectionLine: View {
    @EnvironmentObject var hub: MonitorHub
    let row: ConnectionRow; var showProcess = false
    var body: some View {
        HStack(spacing: 10) {
            Text(String(row.localPort)).font(.body.monospacedDigit().bold()).frame(width: 60, alignment: .leading)
            if showProcess { Text(row.processName).lineLimit(1).frame(width: 130, alignment: .leading) }
            Pill(text: row.proto.rawValue, color: row.proto == .tcp ? .blue : .purple)
            Text(L(row.state.rawValue)).font(.caption).foregroundStyle(row.state == .listen ? .green : .secondary).frame(width: 90, alignment: .leading)
            Text(row.localEndpoint).font(.caption.monospaced()).lineLimit(1)
            if row.hasRemote { Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                Text("\(hub.hostnames[row.remoteAddress].flatMap { $0.isEmpty ? nil : $0 } ?? row.remoteAddress):\(String(row.remotePort))").font(.caption.monospaced()).lineLimit(1) }
            Spacer()
            Text(dirName(row.direction)).font(.caption2).foregroundStyle(.secondary)
        }
        .contextMenu {
            Button(L("Copy connection details")) { copyToPasteboard(details(row)) }
        }
    }
}
func dirName(_ d: ConnectionDirection) -> String {
    switch d { case .incoming: return L("Incoming"); case .outgoing: return L("Outgoing"); case .listening: return L("Listening"); case .unknown: return L("Direction unknown") }
}
func details(_ r: ConnectionRow) -> String {
    "\(r.processName) (PID \(r.pid)) \(r.proto.rawValue) \(r.state.rawValue) \(r.localEndpoint) -> \(r.remoteEndpoint)"
}

struct PortInspector: View {
    @EnvironmentObject var hub: MonitorHub
    let row: ConnectionRow
    @State private var confirm: Bool? = nil
    @State private var message: String?

    var proc: ProcessRow? { hub.processes.first { $0.pid == row.pid } }
    var insight: PortInsight { PortKnowledge.insight(for: row, path: proc?.path, uid: proc?.uid ?? getuid()) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack { AppIconView(path: proc?.appPath); Text(proc?.displayName ?? row.processName).font(.title3.bold()) }
                Text("PID \(Int(row.pid)) · \(row.proto.rawValue) \(row.localEndpoint)").font(.callout.monospaced()).foregroundStyle(.secondary)
                if let s = insight.serviceName { Pill(text: s, color: .blue) }
                section(L("Why is this open?"), L(insight.whyKey))
                section(L("Who can reach it?"), reach)
                section(L("Is it essential?"), essential)
                section(L("If you stop it"), consequence)
                if let m = message { Text(m).font(.callout).foregroundStyle(.orange) }
                Divider()
                Group {
                    Button(L("Reveal in Finder")) { if let p = proc?.appPath ?? proc?.path { revealInFinder(p) } }.disabled(proc?.path == nil)
                    Button(L("Copy connection details")) { copyToPasteboard(details(row)) }
                    Button(L("Open Activity Monitor")) { openActivityMonitor() }
                    Button(L("Request quit…")) { confirm = false }.disabled(insight.eligibility != .eligible)
                    Button(L("Force quit…"), role: .destructive) { confirm = true }.disabled(insight.eligibility != .eligible)
                }.buttonStyle(.bordered).frame(maxWidth: .infinity, alignment: .leading)
                Text(L("A port cannot be deleted. It closes when the application or service that owns it stops. Nothing is ever stopped automatically.")).font(.caption).foregroundStyle(.secondary)
            }.padding(16)
        }
        .confirmationDialog(L("Stop %@ (PID %@)?", row.processName, String(Int(row.pid))), isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            Button(confirm == true ? L("Force Quit") : L("Quit"), role: .destructive) {
                let force = confirm == true; confirm = nil
                guard let id = ProcessGuard.capture(pid: row.pid) else { message = L("The process no longer exists."); return }
                switch ProcessController.terminate(id, force: force) {
                case .requested: message = L("Quit requested."); hub.refreshNow()
                case .refused(let w): message = refusalText(w)
                case .failed(let m): message = m
                }
            }
            Button(L("Cancel"), role: .cancel) { confirm = nil }
        } message: { Text(L("Network connections owned by this process will close.")) }
    }

    var reach: String {
        switch row.reachability {
        case .thisMacOnly: return L("Only this Mac (loopback).")
        case .allInterfaces: return L("Every network interface — other devices on your network may be able to connect, subject to the macOS firewall.")
        case .specific(let ip): return L("Only through the interface with address %@.", ip)
        }
    }
    var essential: String {
        switch insight.criticality {
        case .essentialSystem: return L("Yes. It belongs to an essential macOS component and is protected.")
        case .systemComponent: return L("It is part of macOS or a system tool; stopping it may disable a system feature.")
        case .userApplication: return L("No. It belongs to an application you can quit.")
        case .unknown: return L("Unknown. The owning executable could not be inspected.")
        }
    }
    var consequence: String {
        switch insight.criticality {
        case .essentialSystem: return L("Stopping it could make macOS unstable. This app will not do it.")
        case .systemComponent: return L("macOS usually restarts it automatically, but related features may briefly stop working.")
        default: return L("The application's network features stop. Unsaved work may be lost.")
        }
    }
    func section(_ t: String, _ b: String) -> some View { VStack(alignment: .leading, spacing: 2) { Text(t).font(.caption.bold()).foregroundStyle(.secondary); Text(b).font(.callout) } }
}
