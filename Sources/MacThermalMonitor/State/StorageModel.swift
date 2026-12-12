import SwiftUI
import MTMCore

@MainActor
final class StorageModel: ObservableObject {
    enum Phase { case idle, scanning, done }
    @Published var phase: Phase = .idle
    @Published var progress: ScanProgress?
    @Published var result: StorageScanResult?
    @Published var fromCache = false
    @Published var selectedCategory: StorageCategory?
    @Published var trail: [SizeNode] = []          // drill-down path below the category roots
    @Published var message: String?
    private var task: Task<Void, Never>?

    init() { if let c = StorageCache.load(), !(c.roots[.archives] ?? []).contains(where: { $0.path.hasPrefix("mtm:") }) { result = c; fromCache = true; phase = .done } }

    func scan() {
        guard phase != .scanning else { return }
        phase = .scanning; progress = nil; message = nil
        task = Task { [weak self] in
            let r = await StorageScanner().scan { p in Task { @MainActor in self?.progress = p } }
            guard let self else { return }
            if r.cancelled || Task.isCancelled { self.message = L("Scan cancelled. Showing the previous result if any."); self.phase = self.result == nil ? .idle : .done }
            else { self.result = r; self.fromCache = false; await Task.detached(priority:.utility) { StorageCache.save(r) }.value; self.phase = .done }
            self.progress = nil
            if !r.cancelled, !Task.isCancelled, let sel = self.selectedCategory { self.open(sel) }
        }
    }
    func cancel() { task?.cancel() }

    func open(_ c: StorageCategory?) { selectedCategory = c; trail = [] }
    func enter(_ n: SizeNode) { if n.isDirectory, !n.restricted { if n.children.isEmpty { revealFolderContents(n.path) } else { trail.append(n) } } else if n.restricted { message = L("Restricted — needs Full Disk Access") } }
    func jump(to index: Int) { trail = Array(trail.prefix(index)) }

    /// Children currently displayed (category roots, or the children of the last trail node).
    var currentNodes: [SizeNode] {
        if let last = trail.last { return last.children }
        guard let c = selectedCategory else { return [] }
        return result?.roots[c] ?? []
    }
    var currentTotal: UInt64 {
        if let last = trail.last { return last.allocated }
        guard let c = selectedCategory else { return 0 }
        return result?.summary(c)?.allocated ?? 0
    }

    func trash(_ node: SizeNode) -> Bool {
        var st = stat(); guard phase != .scanning, !node.isDirectory, lstat(node.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), URL(fileURLWithPath: node.path).resolvingSymlinksInPath().path == node.path, RemovalPolicy.isEligible(path: node.path) else { message = L("This item is protected and cannot be removed from here."); return false }
        do { _ = try SystemTrasher().trash(URL(fileURLWithPath: node.path)); StorageCache.clear(); result = nil; open(nil); phase = .idle; scan(); message = L("Moved to Trash: %@", node.name); return true }
        catch { message = error.localizedDescription; return false }
    }
}

@MainActor
final class LeftoverModel: ObservableObject {
    enum Mode { case leftovers, uninstall }
    @Published var mode: Mode = .leftovers
    @Published var groups: [LeftoverGroup] = []
    @Published var scanning = false
    @Published var selected: Set<String> = []
    @Published var dryRun = false
    @Published var report: RemovalReport?
    @Published var removing = false
    @Published var apps: [InstalledApp] = []
    @Published var chosenApp: InstalledApp?
    @Published var appItems: [LeftoverItem] = []
    @Published var history: [HistoryEntry] = CleanupHistoryStore.shared.load()
    private var task: Task<Void, Never>?
    private var env: LeftoverEnvironment?

    var allItems: [LeftoverItem] { mode == .leftovers ? groups.flatMap(\.items) : appItems }
    var selectedItems: [LeftoverItem] { allItems.filter { selected.contains($0.id) && $0.isEligible } }
    var selectedSize: UInt64 { selectedItems.reduce(0) { $0 + $1.size } }

    func scan(excluded: [String]) {
        task?.cancel(); scanning = true; selected = []
        task = Task { [weak self] in
            let (items, env) = await Task.detached(priority: .utility) { () -> ([LeftoverItem], LeftoverEnvironment) in
                let env = LeftoverEnvironment.live()
                return (LeftoverScanner(env: env).scan(excluded: Set(excluded)), env)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.env = env; self.apps = env.installed.apps.filter { !BundleIDParser.isProtected($0.bundleID) }.sorted { $0.name.lowercased() < $1.name.lowercased() }
            self.groups = LeftoverScanner.group(items); self.scanning = false
        }
    }
    func cancel() { task?.cancel(); scanning = false }

    func choose(_ app: InstalledApp) {
        task?.cancel(); chosenApp = app; selected = []; appItems = []; scanning = true
        guard let env else { scanning = false; return }
        task = Task { [weak self] in
            var items = await Task.detached(priority: .utility) { LeftoverScanner(env: env).associatedItems(for: app) }.value
            let bytes = await Task.detached(priority: .utility) { DiskSize.allocated(path: app.path).bytes }.value
            guard !Task.isCancelled, self?.chosenApp?.path == app.path else { return }
            var st = stat(); lstat(app.path, &st)
            items.insert(LeftoverItem(path: app.path, kind: .applicationBundle, bundleID: app.bundleID, appName: app.name,
                                      size: bytes, modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
                                      confidence: .high, reason: .exactMatch(app.bundleID), requiresAdmin: st.st_uid != getuid(), restricted: false), at: 0)
            self?.appItems = items; self?.selected = []; self?.scanning = false
        }
    }

    func selectAllEligible() { selected = Set(allItems.filter(\.isAutoSelectable).map(\.id)) }
    func toggle(_ item: LeftoverItem) { if selected.contains(item.id) { selected.remove(item.id) } else if item.isEligible { selected.insert(item.id) } }
    func toggleGroup(_ g: LeftoverGroup) {
        let ids = g.items.filter(\.isEligible).map(\.id)
        if ids.allSatisfy(selected.contains) { selected.subtract(ids) } else { selected.formUnion(ids) }
    }

    /// Single batch; the runner may show at most one administrator prompt for the whole batch.
    func removeSelected() {
        let reqs = selectedItems.map(RemovalRequest.init)
        guard !removing, !reqs.isEmpty else { return }
        removing = true
        let dry = dryRun
        if !dry, mode == .uninstall, let app = chosenApp, !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty { removing = false; NSAlert(error: NSError(domain: "Vela", code: 1, userInfo: [NSLocalizedDescriptionKey: Localizer.shared.language.resolved == .fa ? "ابتدا برنامه را ببندید." : "Quit this application before removing its files."])).runModal(); return }
        let home = NSHomeDirectory()
        let cacheDirs = [env?.userCacheDir, env?.userTempDir].compactMap { $0 }
        let uninstall = mode == .uninstall
        Task { [weak self] in
            let rep = await BatchRemover(home: home, extraAllowedRoots: cacheDirs, allowApplicationBundles: uninstall).recycle(reqs, dryRun: dry)
            guard let self else { return }
            self.report = rep; self.removing = false; self.history = CleanupHistoryStore.shared.load()
            if !dry {
                let gone = Set(rep.removed.map(\.id))
                self.groups = self.groups.compactMap { g in
                    let rest = g.items.filter { !gone.contains($0.id) }
                    return rest.isEmpty ? nil : LeftoverGroup(bundleID: g.bundleID, appName: g.appName, items: rest)
                }
                self.appItems.removeAll { gone.contains($0.id) }
                self.selected.subtract(gone)
            }
        }
    }
    func undo(_ e: HistoryEntry) -> String? { let r = CleanupHistoryStore.shared.restore(e); history = CleanupHistoryStore.shared.load(); return r }
}
