import SwiftUI
import MTMCore

struct ProcessesView: View {
    @EnvironmentObject var hub: MonitorHub
    @State private var search = ""
    @State private var mineOnly = false
    @State private var selection = Set<Int32>()
    @State private var sortOrder = [KeyPathComparator(\ProcessRow.cpuSort, order: .reverse)]
    @State private var pending: (ProcessRow, Bool)?
    @State private var alert: String?

    var rows: [ProcessRow] {
        hub.processes.filter { p in
            (!mineOnly || p.uid == getuid()) &&
            (search.isEmpty || p.name.localizedCaseInsensitiveContains(search) || p.displayName.localizedCaseInsensitiveContains(search) || String(p.pid) == search || (p.path ?? "").localizedCaseInsensitiveContains(search))
        }.sorted(using: sortOrder)
    }

    var body: some View {
        Group {
            if hub.processes.isEmpty { ProgressView(L("Measuring…")).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                Table(rows, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn(L("Name"), value: \.name) { p in
                        HStack { AppIconView(path: p.appPath); Text(p.displayName).lineLimit(1)
                            if ProcessGuard.evaluate(pid: p.pid, uid: p.uid, path: p.path, name: p.name) != .eligible { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary).help(L("Protected: cannot be quit from here")) } }
                    }
                    TableColumn("PID", value: \.pid) { Text(String(Int($0.pid))).monospacedDigit() }.width(70)
                    TableColumn("CPU %", value: \.cpuSort) { p in
                        if let c = p.cpu { Text(Fmt.number(c, digits: 1)).monospacedDigit().foregroundStyle(loadColor(c)) }
                        else { Text("—").foregroundStyle(.secondary).help(L("Unavailable for this process")) }
                    }.width(70)
                    TableColumn(L("Memory"), value: \.memorySort) { p in
                        Text(p.memoryBytes.map(Fmt.bytes) ?? "—").monospacedDigit().help(p.source == .ps ? L("Resident size from ps (approximate)") : L("Physical footprint")) }.width(100)
                    TableColumn(L("User"), value: \.userName) { Text($0.userName).lineLimit(1) }.width(110)
                    TableColumn(L("Running")) { Text(Fmt.duration($0.runningSeconds)).monospacedDigit() }.width(80)
                }
                .contextMenu(forSelectionType: Int32.self) { ids in
                    if let p = hub.processes.first(where: { ids.contains($0.pid) }) {
                        Button(L("Reveal in Finder")) { if let path = p.appPath ?? p.path { revealInFinder(path) } }.disabled(p.path == nil)
                        Button(L("Copy PID")) { copyToPasteboard(String(p.pid)) }
                        Button(L("Copy path")) { copyToPasteboard(p.path ?? "") }.disabled(p.path == nil)
                        Divider()
                        Button(L("Quit…")) { pending = (p, false) }
                        Button(L("Force Quit…")) { pending = (p, true) }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: L("Search name, PID or command"))
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $mineOnly) { Image(systemName: "person") }.help(L("Show only my processes"))
                Button { if let id = selection.first, let p = hub.processes.first(where: { $0.pid == id }) { pending = (p, false) } } label: { Image(systemName: "xmark.circle") }
                    .disabled(selection.isEmpty).help(L("Quit selected process"))
                Button { openActivityMonitor() } label: { Image(systemName: "waveform.path.ecg") }.help(L("Open Activity Monitor"))
            }
        }
        .confirmationDialog(pending.map { L(pending?.1 == true ? "Force quit %@?" : "Quit %@?", $0.0.displayName) } ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible) {
            Button(pending?.1 == true ? L("Force Quit") : L("Quit"), role: .destructive) {
                if let (p, force) = pending { act(p, force: force) }
                pending = nil
            }
            Button(L("Cancel"), role: .cancel) { pending = nil }
        } message: {
            Text(pending?.1 == true ? L("Unsaved work in this process will be lost.") : L("The process will be asked to quit. It may ask to save your work."))
        }
        .alert(alert ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) { Button("OK") {} }
    }

    func act(_ p: ProcessRow, force: Bool) {
        guard let id = ProcessGuard.capture(pid: p.pid) else { alert = L("The process no longer exists."); return }
        switch ProcessController.terminate(id, force: force) {
        case .requested: hub.refreshNow()
        case .refused(let why): alert = refusalText(why)
        case .failed(let m): alert = m
        }
    }
}

func refusalText(_ e: ProcessEligibility) -> String {
    switch e {
    case .eligible: return ""
    case .selfProcess: return L("This is Vela itself. Quit it from the app menu.")
    case .essentialSystem(let n): return L("%@ is an essential macOS component and is protected.", n)
    case .notOwnedByUser: return L("This process belongs to another user or the system, so it cannot be stopped from here.")
    case .gone: return L("The process no longer exists.")
    case .identityChanged: return L("The process changed since you selected it. Nothing was done.")
    }
}
