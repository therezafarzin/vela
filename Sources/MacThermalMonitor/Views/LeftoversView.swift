import SwiftUI
import MTMCore

struct LeftoversView: View {
    @EnvironmentObject var model: LeftoverModel
    @EnvironmentObject var settings: AppSettings
    @State private var search = ""
    @State private var sortBySize = true
    @State private var expanded = Set<String>()
    @State private var showConfirm = false
    @State private var showExclusions = false
    @State private var showHistory = false
    @State private var preview: URL?
    @State private var appSearch = ""

    var filteredGroups: [LeftoverGroup] {
        model.groups.filter { search.isEmpty || $0.appName.localizedCaseInsensitiveContains(search) || $0.bundleID.localizedCaseInsensitiveContains(search) || $0.items.contains { $0.path.localizedCaseInsensitiveContains(search) } }
            .sorted { sortBySize ? $0.totalSize > $1.totalSize : $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(12)
            Divider()
            if model.scanning { VStack { ProgressView(L("Scanning…")); Button(L("Cancel")) { model.cancel() } }.frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if model.mode == .leftovers { leftoversList } else { uninstallPane }
        }
        .searchable(text: $search, prompt: L("Filter by app or path"))
        .task { if model.groups.isEmpty && !model.scanning { model.scan(excluded: settings.excludedLeftovers) } }
        .quickLookPreview($preview)
        .sheet(isPresented: $showConfirm) { ConfirmSheet().environmentObject(model) }
        .sheet(item: Binding(get: { model.report.map { ReportBox(report: $0) } }, set: { if $0 == nil { model.report = nil } })) { b in ReportSheet(report: b.report, dry: model.dryRun) { model.report = nil } }
        .sheet(isPresented: $showExclusions) { ExclusionsSheet().environmentObject(settings) }
        .sheet(isPresented: $showHistory) { HistorySheet().environmentObject(model) }
    }

    var toolbar: some View {
        HStack {
            Picker("", selection: $model.mode) { Text(L("Find leftovers")).tag(LeftoverModel.Mode.leftovers); Text(L("Uninstall an app")).tag(LeftoverModel.Mode.uninstall) }
                .pickerStyle(.segmented).labelsHidden().frame(width: 280)
            Button { model.scan(excluded: settings.excludedLeftovers) } label: { Label(L("Rescan"), systemImage: "arrow.clockwise") }
            Menu { Button(L("Select all eligible")) { model.selectAllEligible() }; Button(L("Select none")) { model.selected = [] } } label: { Label(L("Select"), systemImage: "checkmark.square") }.fixedSize()
            Picker(L("Sort"), selection: $sortBySize) { Text(L("Size")).tag(true); Text(L("Name")).tag(false) }.frame(width: 150)
            Spacer()
            Button { showExclusions = true } label: { Image(systemName: "eye.slash") }.help(L("Exclusion list"))
            Button { showHistory = true } label: { Image(systemName: "clock.arrow.circlepath") }.help(L("Cleanup history"))
            Toggle(L("Dry run"), isOn: $model.dryRun).toggleStyle(.switch).help(L("Preview what would be removed without changing anything"))
            Button { showConfirm = true } label: { Text(L("Review & remove… (%@ · %@)", Fmt.int(model.selectedItems.count), Fmt.bytes(model.selectedSize))) }
                .buttonStyle(.borderedProminent).disabled(model.selectedItems.isEmpty || model.removing)
        }
    }

    @ViewBuilder var leftoversList: some View {
        if filteredGroups.isEmpty { EmptyState(icon: "checkmark.seal", title: L("No leftovers found"), message: L("Only files with clear ownership evidence are listed. Uncertain matches appear as review-only.")) }
        else {
            List {
                ForEach(filteredGroups) { g in
                    DisclosureGroup(isExpanded: Binding(get: { expanded.contains(g.id) }, set: { if $0 { expanded.insert(g.id) } else { expanded.remove(g.id) } })) {
                        ForEach(g.items) { item in ItemRow(item: item, selected: model.selected.contains(item.id), toggle: { model.toggle(item) }, preview: { preview = URL(fileURLWithPath: item.path) }, exclude: {
                            settings.excludedLeftovers.append(item.path); model.groups = model.groups.compactMap { gg in let r = gg.items.filter { $0.id != item.id }; return r.isEmpty ? nil : LeftoverGroup(bundleID: gg.bundleID, appName: gg.appName, items: r) } }) }
                    } label: {
                        HStack {
                            Toggle("", isOn: Binding(get: { g.items.filter(\.isEligible).allSatisfy { model.selected.contains($0.id) } && g.items.contains(where: \.isEligible) }, set: { _ in model.toggleGroup(g) })).labelsHidden().disabled(!g.items.contains(where: \.isEligible))
                            VStack(alignment: .leading) { Text(g.appName).font(.headline); Text(g.bundleID).font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Text(g.kinds.map { kindName($0) }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text("\(Fmt.int(g.items.count)) \(L("items")) · \(Fmt.bytes(g.totalSize))").font(.callout.monospacedDigit())
                        }
                    }
                }
            }
        }
    }

    var uninstallPane: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { model.chosenApp?.id }, set: { id in if let a = model.apps.first(where: { $0.id == id }) { model.choose(a) } })) {
                ForEach(model.apps.filter { appSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(appSearch) }) { a in
                    HStack { AppIconView(path: a.path); VStack(alignment: .leading) { Text(a.name); Text(a.version ?? "").font(.caption).foregroundStyle(.secondary) } }.tag(a.id)
                }
            }.frame(width: 260).safeAreaInset(edge: .top) { TextField(L("Search apps"), text: $appSearch).textFieldStyle(.roundedBorder).padding(8) }
            Divider()
            if model.chosenApp == nil { EmptyState(icon: "app.dashed", title: L("Choose an app"), message: L("The app and the files that clearly belong to it will be listed here.")) }
            else {
                List { ForEach(model.appItems) { item in ItemRow(item: item, selected: model.selected.contains(item.id), toggle: { model.toggle(item) }, preview: { preview = URL(fileURLWithPath: item.path) }, exclude: nil) } }
            }
        }
    }
}

struct ReportBox: Identifiable { let id = UUID(); let report: RemovalReport }

func kindName(_ k: LeftoverKind) -> String {
    switch k {
    case .applicationSupport: return L("Application Support"); case .caches: return L("Caches"); case .preferences: return L("Preferences")
    case .logs: return L("Logs"); case .savedState: return L("Saved State"); case .containers: return L("Containers")
    case .groupContainers: return L("Group Containers"); case .launchAgents: return L("Launch items"); case .httpStorages: return L("HTTP Storage")
    case .webKit: return "WebKit"; case .cookies: return L("Cookies"); case .applicationScripts: return L("App Scripts")
    case .temporaryCaches: return L("Temporary caches"); case .privilegedHelper: return L("Privileged helper"); case .applicationBundle: return L("Application")
    }
}
func reasonText(_ r: LeftoverReason) -> String {
    switch r {
    case .noInstalledApp(let id): return L("Bundle ID %@ does not match any installed app.", id)
    case .previouslyInstalled(let n, let d): return L("%@ was seen installed on %@ and is no longer installed.", n, d.formatted(date: .abbreviated, time: .omitted))
    case .packageReceipt(let r): return L("An installer receipt (%@) exists but no matching app is installed.", r)
    case .orphanLaunchItem(let p): return L("Launch item whose program no longer exists: %@", p)
    case .vendorShared(let v): return L("Another installed app from the same vendor (%@) may share this item. Review only.", v)
    case .nameOnly(let n): return L("Folder name %@ matches a previously installed app. Review only.", n)
    case .exactMatch(let id): return L("Belongs to %@ (exact bundle identifier).", id)
    }
}
func confidenceName(_ c: LeftoverConfidence) -> (String, Color) {
    switch c { case .high: return (L("High"), .green); case .medium: return (L("Medium"), .orange); case .low: return (L("Low"), .gray) }
}

struct ItemRow: View {
    @State private var inspected: InspectedFile?
    let item: LeftoverItem; let selected: Bool; let toggle: () -> Void; let preview: () -> Void; let exclude: (() -> Void)?
    var body: some View {
        HStack(alignment: .top) {
            Toggle("", isOn: Binding(get: { selected }, set: { _ in toggle() })).labelsHidden().disabled(!item.isEligible)
            VStack(alignment: .leading, spacing: 2) {
                HStack { Text((item.path as NSString).lastPathComponent).font(.body.weight(.medium)); Pill(text: kindName(item.kind), color: .secondary)
                    if item.requiresAdmin { Pill(text: L("Admin"), color: .purple).help(L("Needs administrator")) } }
                Text(item.path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Text(reasonText(item.reason)).font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle()).onTapGesture { inspected = InspectedFile(path:item.path,scanned:item.size) }
            Spacer()
            Text(item.modified?.formatted(date: .abbreviated, time: .omitted) ?? "").font(.caption).foregroundStyle(.secondary)
            Text(Fmt.bytes(item.size)).font(.callout.monospacedDigit()).frame(width: 80, alignment: .trailing)
            Pill(text: confidenceName(item.confidence).0, color: confidenceName(item.confidence).1)
        }
        .sheet(item:$inspected) { FileInspector(file:$0) }
        .contextMenu {
            Button(L("Quick Look")) { preview() }; Button(L("Reveal in Finder")) { revealInFinder(item.path) }
            Button(L("Copy path")) { copyToPasteboard(item.path) }
            if let exclude { Divider(); Button(L("Never show this item")) { exclude() } }
        }
    }
}

struct ConfirmSheet: View {
    @EnvironmentObject var model: LeftoverModel
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.dryRun ? L("Dry run — nothing will be removed") : L("Move %@ items to the Trash?", Fmt.int(model.selectedItems.count))).font(.title3.bold())
            Text("\(L("Total")): \(Fmt.bytes(model.selectedSize))").font(.callout)
            List(model.selectedItems) { i in HStack { Text(i.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle); Spacer(); Text(Fmt.bytes(i.size)).font(.caption.monospacedDigit()) } }.frame(minHeight: 220)
            if model.selectedItems.contains(where: \.requiresAdmin) { Label(L("One batch will be sent to Finder. macOS may request authorization."), systemImage: "lock.shield").font(.callout) }
            Text(L("Items are moved to the Trash, not deleted. You can restore them from Cleanup history.")).font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.dryRun ? L("Run preview") : L("Move to Trash")) { dismiss(); model.removeSelected() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 640, height: 480)
    }
}

struct ReportSheet: View {
    let report: RemovalReport; let dry: Bool; let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(dry ? L("Dry run result") : L("Cleanup finished")).font(.title3.bold())
            Text(dry ? L("%@ items would be moved to the Trash.", Fmt.int(report.wouldRemove.count)) : L("%@ moved to Trash · %@ skipped · %@ failed · %@ freed", Fmt.int(report.removed.count), Fmt.int(report.skipped.count), Fmt.int(report.failed.count), Fmt.bytes(report.freedBytes)))
            List {
                ForEach(report.outcomes) { o in
                    HStack { Image(systemName: icon(o.status)).foregroundStyle(color(o.status)); Text(o.request.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle); Spacer(); Text(text(o.status)).font(.caption).foregroundStyle(.secondary) }
                }
            }
            HStack { Spacer(); Button(L("Done")) { close() }.keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 680, height: 460)
    }
    func icon(_ s: RemovalOutcome.Status) -> String { switch s { case .removed, .wouldRemove: return "checkmark.circle.fill"; case .skipped: return "minus.circle.fill"; case .failed: return "xmark.octagon.fill" } }
    func color(_ s: RemovalOutcome.Status) -> Color { switch s { case .removed, .wouldRemove: return .green; case .skipped: return .orange; case .failed: return .red } }
    func text(_ s: RemovalOutcome.Status) -> String {
        switch s { case .removed: return L("Moved to Trash"); case .wouldRemove: return L("Would be moved"); case .failed(let m): return m
        case .skipped(let r): return skipText(r) }
    }
    func skipText(_ r: SkipReason) -> String {
        switch r { case .missing: return L("Already gone"); case .symlink: return L("Symbolic link refused"); case .pathChanged: return L("Path changed")
        case .outsideAllowedLocations: return L("Outside allowed locations"); case .protectedItem: return L("Protected"); case .notOwned: return L("Not owned by you")
        case .needsAdministrator: return L("Needs administrator"); case .inUse: return L("In use"); case .dryRun: return L("Dry run"); case .adminCancelled: return L("Authorization cancelled") }
    }
}

struct ExclusionsSheet: View {
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading) {
            Text(L("Exclusion list")).font(.title3.bold())
            Text(L("Excluded paths are never reported as leftovers.")).font(.caption).foregroundStyle(.secondary)
            if settings.excludedLeftovers.isEmpty { EmptyState(icon: "eye.slash", title: L("No exclusions")) }
            else { List { ForEach(settings.excludedLeftovers, id: \.self) { p in HStack { Text(p).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle); Spacer()
                Button(L("Remove")) { settings.excludedLeftovers.removeAll { $0 == p } } } } } }
            HStack { Spacer(); Button(L("Done")) { dismiss() } }
        }.padding(20).frame(width: 560, height: 360)
    }
}

struct HistorySheet: View {
    @EnvironmentObject var model: LeftoverModel
    @Environment(\.dismiss) var dismiss
    @State private var message: String?
    var body: some View {
        VStack(alignment: .leading) {
            Text(L("Cleanup history")).font(.title3.bold())
            if model.history.isEmpty { EmptyState(icon: "clock", title: L("Nothing has been cleaned yet")) }
            else { List { ForEach(model.history) { e in
                HStack { VStack(alignment: .leading) { Text(e.appName).font(.body); Text(e.originalPath).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                    Spacer(); Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary); Text(Fmt.bytes(e.size)).font(.caption.monospacedDigit())
                    Button(e.restored ? L("Restored") : L("Restore")) { message = model.undo(e) }.disabled(e.restored) } } } }
            if let m = message { Text(m).foregroundStyle(.orange).font(.callout) }
            HStack { Button(L("Clear history")) { CleanupHistoryStore.shared.clear(); model.history = [] }; Spacer(); Button(L("Done")) { dismiss() } }
        }.padding(20).frame(width: 700, height: 440)
    }
}
