import SwiftUI
import MTMCore

struct NetworkView: View {
    @EnvironmentObject var hub: MonitorHub
    @EnvironmentObject var settings: AppSettings
    enum Tab: String, CaseIterable { case overview = "Overview", apps = "Applications", services = "System Services", connections = "Live Connections", downloads = "Active Downloads", history = "Network History", diagnostics = "Diagnostics" }
    @State private var tab: Tab = .overview
    @State private var range: HistoryRange = .fiveMinutes

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker(L("Network"), selection: $tab) {
                    ForEach(Tab.allCases,id: \.self) { Text(L($0.rawValue)).tag($0) }
                }.frame(maxWidth:230)
                Spacer()
                Button { tab = .diagnostics; hub.diagnoseNetwork() } label: {
                    Label(L("Diagnose Network Activity"), systemImage:"waveform.path.ecg")
                }.disabled(hub.diagnosing || hub.paused)
            }.padding(12)
            Divider()
            switch tab {
            case .overview: overview
            case .apps: AppNetworkList()
            case .services: AppNetworkList(servicesOnly:true)
            case .connections: PortsView(scope:.active)
            case .history: UsageHistoryPane()
            case .downloads: DiagnosisPane(downloads:true)
            case .diagnostics: DiagnosisPane()
            }

        }
        .onChange(of:hub.diagnosing) { active in if active && tab != .downloads { tab = .diagnostics } }
        .onAppear { if hub.diagnosing { tab = .diagnostics } }
    }

    var overview: some View {
        ScrollView {
            VStack(spacing: 16) {
                let n = hub.snapshot?.network
                HStack(spacing: 16) {
                    Card(title: L("Download"), icon: "arrow.down.circle") { BigValue(text: n?.downBps.map(Fmt.rate) ?? "—", color: .blue)
                        Text("\(L("Today")) \(Fmt.bytes(hub.todayRx)) · \(L("Since launch")) \(Fmt.bytes(n?.sessionRx ?? 0))").font(.caption).foregroundStyle(.secondary) }
                    Card(title: L("Upload"), icon: "arrow.up.circle") { BigValue(text: n?.upBps.map(Fmt.rate) ?? "—", color: .orange)
                        Text("\(L("Today")) \(Fmt.bytes(hub.todayTx)) · \(L("Since launch")) \(Fmt.bytes(n?.sessionTx ?? 0))").font(.caption).foregroundStyle(.secondary) }
                }
                Card(title: L("Activity"), icon: "chart.xyaxis.line") {
                    RangePicker(range: $range)
                    HistoryChart(series: [ChartSeries(id: "down", color: .blue, points: hub.history.series(.netDown, range: range)),
                                          ChartSeries(id: "up", color: .orange, points: hub.history.series(.netUp, range: range))], format: Fmt.rate, height: 160)
                    HStack(spacing: 16) { Label(L("Download"), systemImage: "circle.fill").foregroundStyle(.blue); Label(L("Upload"), systemImage: "circle.fill").foregroundStyle(.orange) }.font(.caption)
                    if range == .day { Text(L("Daily history is collected while the app is running.")).font(.caption2).foregroundStyle(.secondary) }
                }
                Card(title:L("Top applications"),icon:"arrow.up.arrow.down") {
                    let active = hub.appNetwork.filter { $0.bandwidth > 0 }
                    if case .unavailable(let why) = hub.netTopState { Text(why).foregroundStyle(.secondary) }
                    else if active.isEmpty { Text(L("Waiting for measurable process traffic.")).foregroundStyle(.secondary) }
                    ForEach(Array(active.prefix(5))) { app in
                        HStack { AppIconView(path:app.appPath); Text(app.name); Spacer(); Text("↓ \(app.downBps.map(Fmt.rate) ?? "—")").foregroundStyle(.blue); Text("↑ \(app.upBps.map(Fmt.rate) ?? "—")").foregroundStyle(.orange) }
                    }
                }
                connectionCard
                Text(L("Traffic is measured on physical interfaces only; VPN tunnels are excluded to avoid double counting.")).font(.caption).foregroundStyle(.secondary)
            }.padding(20)
        }
    }

    var connectionCard: some View {
        Card(title: L("Connection"), icon: "wifi") {
            if let i = hub.networkInfo {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                    row(L("Status"), (hub.isOnline && i.isConnected) ? L("Connected") : L("Offline"))
                    row(L("Interface"), i.primaryInterface.map { "\($0) (\(kindName(i.kind)))" } ?? "—")
                    row(L("Local IP"), i.localIPv4 ?? "—")
                    if let v6 = i.localIPv6 { row("IPv6", v6) }
                    row(L("Gateway"), i.gateway ?? "—")
                    row(L("Public IP"), publicIPText)
                    if let w = i.wifi {
                        row(L("Wi-Fi network"), w.ssid ?? L("Hidden (macOS requires Location permission)"))
                        if let r = w.rssi { row(L("Signal"), "\(Fmt.int(r)) dBm") }
                        if let t = w.txRateMbps { row(L("Link speed"), "\(Fmt.number(t, digits: 0)) Mbps") }
                        if let c = w.channel { row(L("Channel"), Fmt.int(c)) }
                    }
                    if let l = i.linkSpeedMbps { row(L("Link speed"), "\(Fmt.number(l, digits: 0)) Mbps") }
                    row(L("VPN"), i.vpn.isEmpty ? L("No VPN interface detected") : i.vpn.map { "\($0.name) \($0.address ?? "")" }.joined(separator: ", "))
                }
                HStack {
                    Button(L("Look up public IP")) { hub.lookupPublicIP() }.disabled(!settings.publicIPLookup)
                    if !settings.publicIPLookup { Text(L("Enable in Settings › Network. This contacts api.ipify.org.")).font(.caption).foregroundStyle(.secondary) }
                }
            } else { ProgressView() }
        }
    }
    var publicIPText: String {
        guard let p = hub.publicIP else { return settings.publicIPLookup ? L("Not looked up yet") : L("Disabled (privacy)") }
        switch p { case .value(let v): return v; case .unavailable(let r): return L("Lookup failed: %@", r) }
    }
    func row(_ k: String, _ v: String) -> some View { GridRow { Text(k).foregroundStyle(.secondary); Text(v).textSelection(.enabled) } }
    func kindName(_ k: InterfaceKind) -> String { switch k { case .wifi: return "Wi-Fi"; case .ethernet: return "Ethernet"; case .vpn: return "VPN"; case .other: return L("Other") } }
}

struct AppNetworkList: View {
    @EnvironmentObject var hub: MonitorHub
    var servicesOnly = false
    @State private var hideInactive = false
    @AppStorage("networkDetail") private var detailed = false
    @State private var sort = 0
    @State private var search = ""
    @State private var expanded = Set<String>()

    var rows: [AppNetworkRow] {
        var r = hub.appNetwork.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        if hideInactive { r.removeAll { $0.bandwidth == 0 } }
        if servicesOnly {
            let pids = Set(hub.processes.filter { ServiceDirectory.role(for:$0) != nil || $0.path?.hasPrefix("/System/") == true || $0.path?.hasPrefix("/usr/libexec/") == true }.map(\.pid))
            r.removeAll { pids.isDisjoint(with:$0.pids) }
        }
        switch sort {
        case 4: r.sort { ($0.downBps ?? 0) > ($1.downBps ?? 0) }
        case 5: r.sort { ($0.upBps ?? 0) > ($1.upBps ?? 0) }
        case 1: r.sort { $0.totalIn + $0.totalOut > $1.totalIn + $1.totalOut }
        case 2: r.sort { $0.connections.count > $1.connections.count }
        case 3: r.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        default: r.sort { $0.bandwidth > $1.bandwidth }
        }
        return r
    }

    var body: some View {
        VStack(spacing: 0) {
            if case .unavailable(let why) = hub.netTopState { Label(why, systemImage: "exclamationmark.triangle").padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.12)) }
            HStack {
                TextField(L("Filter applications"), text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Picker(L("Sort"), selection: $sort) { Text(L("Bandwidth")).tag(0); Text(L("Total data")).tag(1); Text(L("Connections")).tag(2); Text(L("Name")).tag(3); Text(L("Download")).tag(4); Text(L("Upload")).tag(5) }.frame(width: 230)
                Spacer()
                Toggle(L("Active"),isOn:$hideInactive)
                Toggle(L("Details"),isOn:$detailed)

            }.padding(12)
            Divider()
            if rows.isEmpty { EmptyState(icon: "network.slash", title: L("No application traffic yet"), message: L("Per-application usage appears a few seconds after opening this tab.")) }
            else {
                List {
                    ForEach(rows) { r in
                        DisclosureGroup(isExpanded: Binding(get: { expanded.contains(r.id) }, set: { if $0 { expanded.insert(r.id) } else { expanded.remove(r.id) } })) {
                            ForEach(hub.processes.filter { r.pids.contains($0.pid) }) { p in
                                Text([p.name, "PID \(String(p.pid))", p.bundleID, ServiceDirectory.role(for:p)].compactMap { $0 }.joined(separator:" · ")).font(.caption)
                            }
                            ForEach(r.connections) { c in
                                HStack { Text(c.proto.rawValue).font(.caption2.bold()).frame(width: 36)
                                    Text("\(c.localEndpoint) → \(hub.hostnames[c.remoteAddress].flatMap { $0.isEmpty ? nil : $0 } ?? c.remoteAddress):\(String(c.remotePort))").font(.caption.monospaced()).textSelection(.enabled)
                                    Spacer(); Text(L(c.state.rawValue)).font(.caption).foregroundStyle(.secondary) }
                            }
                            if r.connections.isEmpty { Text(L("No open connections visible for this application.")).font(.caption).foregroundStyle(.secondary) }
                        } label: {
                            HStack(spacing: 10) {
                                AppIconView(path: r.appPath)
                                VStack(alignment: .leading, spacing: 0) { Text(r.name).lineLimit(1)
                                    Text("PID \(r.pids.map { String(Int($0)) }.joined(separator: ", "))").font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                                Spacer()
                                col("↓", r.downBps.map(Fmt.rate)); col("↑", r.upBps.map(Fmt.rate))
                                if detailed { col(L("In"), Fmt.bytes(r.totalIn)); col(L("Out"), Fmt.bytes(r.totalOut))
                                col(L("Conn."), Fmt.int(r.connections.count)) }
                            }
                        }.contextMenu {
                            if let p = r.appPath { Button(L("Reveal in Finder")) { revealInFinder(p) } }
                            Button(L("Open Activity Monitor")) { openActivityMonitor() }
                        }
                    }
                }
            }
        }
    }
    func col(_ t: String, _ v: String?) -> some View {
        VStack(alignment: .trailing, spacing: 0) { Text(t).font(.caption2).foregroundStyle(.secondary)
            Text(v ?? "—").font(.callout.monospacedDigit()).help(v == nil ? L("Unavailable: no baseline yet") : "") }.frame(width: 84, alignment: .trailing)
    }
}
