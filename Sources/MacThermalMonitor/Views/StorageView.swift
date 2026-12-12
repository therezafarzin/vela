import SwiftUI
import QuickLook
import MTMCore

func categoryName(_ c: StorageCategory) -> String {
    switch c {
    case .applications: return L("Applications"); case .documents: return L("Documents"); case .downloads: return L("Downloads"); case .desktop: return L("Desktop")
    case .photos: return L("Photos"); case .videos: return L("Videos"); case .music: return L("Music"); case .archives: return L("Archives")
    case .developer: return L("Developer files"); case .caches: return L("Caches"); case .logs: return L("Logs"); case .iosBackups: return L("iOS backups")
    case .trash: return L("Trash"); case .system: return L("System"); case .systemData: return L("System Data"); case .other: return L("Other")
    }
}
func categoryColor(_ c: StorageCategory) -> Color {
    switch c {
    case .applications: return .blue; case .documents: return .purple; case .downloads: return .orange; case .desktop: return .indigo; case .photos: return .pink
    case .videos: return .red; case .music: return .mint; case .archives: return .brown; case .developer: return .teal; case .caches: return .green
    case .logs: return .yellow; case .iosBackups: return .cyan; case .trash: return .gray; case .system: return Color(white: 0.5); case .systemData: return Color(white: 0.38); case .other: return Color(white: 0.62)
    }
}
func categoryIcon(_ c: StorageCategory) -> String {
    switch c {
    case .applications: return "app"; case .documents: return "doc"; case .downloads: return "arrow.down.circle"; case .desktop: return "menubar.dock.rectangle"
    case .photos: return "photo"; case .videos: return "film"; case .music: return "music.note"; case .archives: return "archivebox"; case .developer: return "hammer"
    case .caches: return "internaldrive"; case .logs: return "doc.text"; case .iosBackups: return "iphone"; case .trash: return "trash"
    case .system: return "gearshape.2"; case .systemData: return "externaldrive"; case .other: return "ellipsis.circle"
    }
}

struct StorageView: View {
    @EnvironmentObject var model: StorageModel
    @EnvironmentObject var hub: MonitorHub
    enum Tab { case disk, large, memory }
    @State private var tab: Tab = .disk

    var body: some View {
        VStack(spacing: 0) {
            HStack { Picker("", selection: $tab) { Text(L("Disk")).tag(Tab.disk); Text(L("Large files")).tag(Tab.large); Text(L("Memory")).tag(Tab.memory) }.pickerStyle(.segmented).frame(width: 300).labelsHidden(); Spacer() }
                .padding([.horizontal, .top], 16).padding(.bottom, 8)
            Divider()
            switch tab {
            case .disk: if let msg = model.message { Text(msg).font(.callout).foregroundStyle(.orange).padding(6) }; if model.selectedCategory != nil { CategoryDetailView() } else { overview }
            case .large: LargeFilesView()
            case .memory: MemoryTab()
            }
        }
        .onChange(of: model.result?.finished) { _ in hub.refreshDisk() }
        .task { if model.result == nil && model.phase == .idle { model.scan() } }
    }

    var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                
                volumeCard
                if let r = model.result {
                    if !r.hasFullDiskAccess { fdaBanner }
                    Card(title: L("Usage map"), icon: "square.grid.2x2") { Treemap(items: treemapItems(r)) { if let c = $0 { model.open(c) } else { showUnattributed = true } }.frame(height: 280) }
                    Card(title: L("Categories"), icon: "list.bullet") {
                        ForEach(rowsFor(r), id: \.0) { c, bytes in
                            Button { model.open(c) } label: {
                                HStack { Circle().fill(categoryColor(c)).frame(width: 10, height: 10); Image(systemName: categoryIcon(c)).frame(width: 22).foregroundStyle(.secondary)
                                    Text(categoryName(c)); Spacer()
                                    Text(Fmt.percent(Double(bytes) / Double(max(1, r.volume.used)) * 100)).foregroundStyle(.secondary).font(.callout.monospacedDigit())
                                    Text(Fmt.bytes(bytes)).font(.callout.monospacedDigit()).frame(width: 90, alignment: .trailing); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider()
                        }
                        Button { model.open(nil); model.selectedCategory = nil; showUnattributed = true } label: {
                            HStack { Circle().fill(Color(white: 0.25)).frame(width: 10, height: 10); Image(systemName: "questionmark.folder").frame(width: 22).foregroundStyle(.secondary)
                                Text(L("Unattributed / restricted")); Spacer(); Text(Fmt.bytes(r.unattributed)).font(.callout.monospacedDigit()); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    notes(r)
                } else if model.phase != .scanning { EmptyState(icon: "internaldrive", title: L("Storage has not been analyzed yet")) }
            }.padding(20)
        }
        .sheet(isPresented: $showUnattributed) { if let r = model.result { UnattributedSheet(result: r) } }
    }
    @State private var showUnattributed = false

    func rowsFor(_ r: StorageScanResult) -> [(StorageCategory, UInt64)] { r.summaries.filter { $0.allocated > 0 }.map { ($0.category, $0.allocated) } }
    func treemapItems(_ r: StorageScanResult) -> [TreemapItem] {
        var items = rowsFor(r).map { TreemapItem(id: $0.0.rawValue, label: categoryName($0.0), value: Double($0.1), color: categoryColor($0.0), category: $0.0) }
        if r.unattributed > 0 { items.append(TreemapItem(id: "unattributed", label: L("Unattributed"), value: Double(r.unattributed), color: Color(white: 0.25), category: nil)) }
        return items
    }

    var volumeCard: some View {
        Card(title: L("Startup disk"), icon: "internaldrive") {
            if let v = hub.volume {
                HStack { Text("\(Fmt.bytes(v.used)) \(L("used of")) \(Fmt.bytes(v.total))").font(.title3.weight(.semibold)); Spacer()
                    Text("\(Fmt.bytes(v.freeStrict)) \(L("free"))").foregroundStyle(.secondary)
                    if model.phase == .scanning { Button(L("Cancel")) { model.cancel() } } else { Button { model.scan() } label: { Label(L("Re-analyze"), systemImage: "arrow.clockwise") } } }
                UsageBar(fraction: v.usedFraction, tint: loadColor(v.usedFraction * 100))
                if v.purgeable > 0 { Text(L("%@ is purgeable: macOS can reclaim it when space is needed, so System Settings may report more available space.", Fmt.bytes(v.purgeable))).font(.caption).foregroundStyle(.secondary) }
            } else {
                HStack { Text("—"); Spacer()
                    if model.phase == .scanning { Button(L("Cancel")) { model.cancel() } }
                    else { Button(L("Re-analyze")) { hub.refreshDisk(); model.scan() } }
                }
            }
            Group {
                if model.phase == .scanning, let p = model.progress {
                    ProgressView(value: p.fraction) { Text(L("Scanning… %@ files · %@", Fmt.int(p.fileCount), Fmt.bytes(p.scannedBytes))).font(.caption) }
                    Text(p.currentPath).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                } else if model.phase == .scanning { ProgressView() }
                if let d = model.result?.finished { Text(L("Folder sizes and categories are from %@. Re-analyze to refresh them.", d.formatted(date: .abbreviated, time: .shortened))).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
    var fdaBanner: some View {
        HStack { Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text(L("Full Disk Access is not granted, so some protected folders could not be measured. They are counted as restricted, never guessed.")).font(.callout)
            Spacer(); Button(L("Open Full Disk Access settings")) { fullDiskAccessSettings() } }
            .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }
    func notes(_ r: StorageScanResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Sizes are allocated bytes on disk. Hard links are counted once and symbolic links are never followed. APFS clones and snapshots can make totals differ from System Settings, which is not exactly reproducible.")).font(.caption).foregroundStyle(.secondary)
            if r.overcount > 0 { Text(L("Measured categories exceed used space by %@ (APFS clones/sparse files share blocks).", Fmt.bytes(r.overcount))).font(.caption).foregroundStyle(.orange) }
            if !r.localSnapshots.isEmpty { Text(L("%@ local snapshots exist; their size cannot be measured without privileges.", Fmt.int(r.localSnapshots.count))).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct UnattributedSheet: View {
    let result: StorageScanResult
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Unattributed / restricted")).font(.title3.bold())
            Text(L("%@ of used space could not be assigned to a folder. This is the difference between the volume's used space and everything this app could read.", Fmt.bytes(result.unattributed)))
            Text(L("Typical contributors: local Time Machine snapshots, APFS metadata, system volumes and protected folders, VM/swap files, and other users' data.")).font(.callout).foregroundStyle(.secondary)
            if !result.localSnapshots.isEmpty { Text(L("Local snapshots")).font(.headline); ForEach(result.localSnapshots, id: \.self) { Text($0).font(.caption.monospaced()) } }
            Text("\(L("Restricted locations")) (\(Fmt.int(result.restrictedPaths.count)))").font(.headline)
            List(result.restrictedPaths, id: \.self) { p in Text(p).font(.caption.monospaced()).textSelection(.enabled) }.frame(minHeight: 160)
            HStack { if !result.hasFullDiskAccess { Button(L("Open Full Disk Access settings")) { fullDiskAccessSettings() } }; Spacer(); Button(L("Done")) { dismiss() } }
        }.padding(20).frame(width: 640, height: 520)
    }
}

struct TreemapItem: Identifiable { let id: String; let label: String; let value: Double; let color: Color; let category: StorageCategory? }

struct Treemap: View {
    let items: [TreemapItem]; let onSelect: (StorageCategory?) -> Void
    var body: some View {
        GeometryReader { g in
            let rects = layout(items.sorted { $0.value > $1.value }, in: CGRect(origin: .zero, size: g.size))
            ZStack(alignment: .topLeading) {
                ForEach(rects, id: \.0.id) { item, r in
                    RoundedRectangle(cornerRadius: 6).fill(item.color.opacity(0.85))
                        .overlay(alignment: .topLeading) { if r.width > 70 && r.height > 36 { VStack(alignment: .leading) { Text(item.label).font(.caption.bold()); Text(Fmt.bytes(UInt64(item.value))).font(.caption2) }.foregroundStyle(.white).padding(6) } }
                        .frame(width: max(0, r.width - 2), height: max(0, r.height - 2)).offset(x: r.minX + 1, y: r.minY + 1)
                        .onTapGesture { onSelect(item.category) }
                        .help("\(item.label): \(Fmt.bytes(UInt64(item.value)))")
                }
            }
        }
    }
    /// Squarified-style slice layout: lay items along the shorter side, row by row.
    func layout(_ items: [TreemapItem], in rect: CGRect) -> [(TreemapItem, CGRect)] {
        var out: [(TreemapItem, CGRect)] = []
        var remaining = items; var area = rect
        let total = items.reduce(0) { $0 + $1.value }
        guard total > 0 else { return [] }
        var left = total
        while !remaining.isEmpty, area.width > 1, area.height > 1 {
            let horizontal = area.width >= area.height
            let side = horizontal ? area.height : area.width
            var row: [TreemapItem] = [], rowSum = 0.0, best = Double.infinity
            for it in remaining {
                let s = rowSum + it.value
                let rowLen = s / left * (horizontal ? area.width : area.height)
                let worst = (row + [it]).map { max(rowLen / (side * ($0.value / s)), (side * ($0.value / s)) / rowLen) }.max() ?? .infinity
                if worst > best && !row.isEmpty { break }
                best = worst; row.append(it); rowSum = s
            }
            let rowLen = rowSum / left * (horizontal ? area.width : area.height)
            var pos = horizontal ? area.minY : area.minX
            for it in row {
                let len = side * (it.value / rowSum)
                out.append((it, horizontal ? CGRect(x: area.minX, y: pos, width: rowLen, height: len) : CGRect(x: pos, y: area.minY, width: len, height: rowLen)))
                pos += len
            }
            area = horizontal ? CGRect(x: area.minX + rowLen, y: area.minY, width: area.width - rowLen, height: area.height)
                              : CGRect(x: area.minX, y: area.minY + rowLen, width: area.width, height: area.height - rowLen)
            remaining.removeFirst(row.count); left -= rowSum
        }
        return out
    }
}

struct CategoryDetailView: View {
    @EnvironmentObject var model: StorageModel
    @State private var search = ""
    @State private var sort = 0
    @State private var inspected: InspectedFile?
    @State private var quickLook: URL?
    @State private var toTrash: SizeNode?

    var nodes: [SizeNode] {
        var n = model.currentNodes.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        if sort == 0 { n.sort { $0.allocated > $1.allocated } }
        if sort == 1 { n.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }
        else if sort == 2 { n.sort { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) } }
        return n
    }

    var body: some View {
        guard let cat = model.selectedCategory else { return AnyView(EmptyView()) }
        return AnyView(VStack(spacing: 0) {
            HStack {
                Button { model.open(nil) } label: { Label(L("Storage"), systemImage: "chevron.left") }.buttonStyle(.link)
                breadcrumb(cat)
                Spacer()
                TextField(L("Search"), text: $search).textFieldStyle(.roundedBorder).frame(width: 180)
                Picker(L("Sort"), selection: $sort) { Text(L("Size")).tag(0); Text(L("Name")).tag(1); Text(L("Modified")).tag(2) }.frame(width: 170)
            }.padding(12)
            explanation(cat)
            Divider()
            if nodes.isEmpty { EmptyState(icon: "folder", title: L("Nothing to show"), message: L("Either this location is empty, restricted, or contains only small items that are not listed individually.")) }
            else {
                List {
                    ForEach(nodes) { n in
                        HStack {
                            Image(systemName: n.isDirectory ? "folder.fill" : "doc").foregroundStyle(n.isDirectory ? categoryColor(cat) : .secondary)
                            VStack(alignment: .leading, spacing: 1) { Text(n.name).lineLimit(1); if n.restricted { Text(L("Restricted — needs Full Disk Access")).font(.caption2).foregroundStyle(.orange) } }
                            Spacer()
                            Text(Fmt.percent(Double(n.allocated) / Double(max(1, model.currentTotal)) * 100)).font(.caption).foregroundStyle(.secondary).frame(width: 50, alignment: .trailing)
                            Text(Fmt.bytes(n.allocated)).font(.callout.monospacedDigit()).frame(width: 90, alignment: .trailing).help("\(L("Logical size")): \(Fmt.bytes(n.logical))")
                            if n.isDirectory && (!n.children.isEmpty || n.hiddenCount > 0) { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                        }
                        .contentShape(Rectangle()).onTapGesture { if n.isDirectory { search = ""; model.enter(n) } else { inspected = InspectedFile(path:n.path,scanned:n.allocated) } }
                        .contextMenu {
                            if n.isDirectory { Button(L("Open")) { search = ""; model.enter(n) } }
                            if !n.path.hasPrefix("mtm:") {
                                Button(L("Reveal in Finder")) { revealInFinder(n.path) }; Button(L("Copy path")) { copyToPasteboard(n.path) }
                                if !n.isDirectory { Button(L("Quick Look")) { quickLook = URL(fileURLWithPath: n.path) } }
                                if !n.isDirectory && RemovalPolicy.isEligible(path: n.path) { Divider(); Button(L("Move to Trash…"), role: .destructive) { toTrash = n } }
                            }
                        }
                    }
                    if let last = model.trail.last, last.hiddenCount > 0 {
                        Button { revealFolderContents(last.path) } label: { Text(L("+ %@ smaller items (%@) not listed individually", Fmt.int(last.hiddenCount), Fmt.bytes(last.hiddenBytes))) + Text(" · " + L("Reveal in Finder")) }.buttonStyle(.link)
                    }
                }
            }
        }
        .sheet(item:$inspected) { FileInspector(file:$0) }
        .quickLookPreview($quickLook)
        .confirmationDialog(toTrash.map { L("Move %@ to the Trash?", $0.name) } ?? "", isPresented: Binding(get: { toTrash != nil }, set: { if !$0 { toTrash = nil } }), titleVisibility: .visible) {
            Button(L("Move to Trash"), role: .destructive) { if let n = toTrash { _ = model.trash(n) }; toTrash = nil }
            Button(L("Cancel"), role: .cancel) { toTrash = nil }
        } message: { Text(toTrash.map { "\($0.path)\n\(Fmt.bytes($0.allocated))" } ?? "") })
    }

    func breadcrumb(_ cat: StorageCategory) -> some View {
        HStack(spacing: 4) {
            Button(categoryName(cat)) { search = ""; model.jump(to: 0) }.buttonStyle(.link)
            ForEach(Array(model.trail.enumerated()), id: \.offset) { i, n in
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                Button(n.name) { search = ""; model.jump(to: i + 1) }.buttonStyle(.link)
            }
        }
    }

    @ViewBuilder func explanation(_ c: StorageCategory) -> some View {
        let text: String? = {
            switch c {
            case .system: return L("System: macOS itself and system-level libraries that this app can read (/System, /Library, /usr, /bin, /sbin). Part of the sealed system volume may be invisible to apps.")
            case .systemData: return L("System Data: temporary files, VM/swap files, logs and databases under /private and /opt that are not user documents.")
            case .other: return L("Other: files in your home folder and shared folders that do not belong to a more specific category. Sizes exclude items already counted in other categories.")
            default: return nil }
        }()
        if let text { Text(text).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 8).frame(maxWidth: .infinity, alignment: .leading) }
    }
}

struct LargeFilesView: View {
    @EnvironmentObject var model: StorageModel
    @State private var search = ""
    @State private var preview: URL?
    @State private var toTrash: LargeFile?
    @State private var inspected: InspectedFile?
    @State private var sort = 0
    var files: [LargeFile] {
        var items = (model.result?.largeFiles ?? []).filter { search.isEmpty || $0.path.localizedCaseInsensitiveContains(search) }
        if sort == 1 { items.sort { ($0.path as NSString).lastPathComponent.localizedStandardCompare(($1.path as NSString).lastPathComponent) == .orderedAscending } }
        if sort == 2 { items.sort { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) } }
        return items
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField(L("Search"), text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Spacer()
                Picker(L("Sort"), selection: $sort) { Text(L("Size")).tag(0); Text(L("Name")).tag(1); Text(L("Modified")).tag(2) }.frame(width: 175)
                if model.phase == .scanning { ProgressView().controlSize(.small); Button(L("Cancel")) { model.cancel() } }
                else { Button(L("Re-analyze")) { model.scan() } }
            }.padding(12)
            HStack {
                Text(L("Largest 200 files of at least 100 MB from the last scan"))
                Spacer()
                if let date = model.result?.finished { Text(date,style:.time) }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,12).padding(.bottom,8)
            if let message = model.message { Text(message).foregroundStyle(.orange).padding(6) }
            Divider()
            let rows = files
            if model.result == nil && model.phase == .scanning { Spacer(); ProgressView(L("Scanning files…")); Spacer() }
            else if model.result == nil { EmptyState(icon:"internaldrive",title:L("Storage has not been analyzed yet")) }
            else if rows.isEmpty { EmptyState(icon: "doc.zipper", title: search.isEmpty ? L("No large files found") : L("No matches")) }
            else { List(rows) { f in fileRow(f) } }
        }
        .sheet(item:$inspected) { FileInspector(file:$0) }
        .quickLookPreview($preview)
        .confirmationDialog(L("Move to the Trash?"), isPresented: Binding(get: { toTrash != nil }, set: { if !$0 { toTrash = nil } }), titleVisibility: .visible) {
            Button(L("Move to Trash"), role: .destructive) { if let f = toTrash { var n = SizeNode(path: f.path, name: (f.path as NSString).lastPathComponent, isDirectory: false); n.allocated = f.allocated; _ = model.trash(n) }; toTrash = nil }
            Button(L("Cancel"), role: .cancel) { toTrash = nil }
        } message: { Text(toTrash?.path ?? "") }
    }
    private func fileRow(_ f: LargeFile) -> some View {
        Button { inspected = InspectedFile(path:f.path,scanned:f.allocated) } label: {
            HStack(spacing:10) {
                Circle().fill(categoryColor(f.category)).frame(width:8,height:8).help(categoryName(f.category))
                VStack(alignment:.leading,spacing:3) {
                    Text((f.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text(f.path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Text(f.modified?.formatted(date:.abbreviated,time:.omitted) ?? "").font(.caption).foregroundStyle(.secondary)
                Text(Fmt.bytes(f.allocated)).font(.callout.monospacedDigit()).frame(width:90,alignment:.trailing)
                Image(systemName:"info.circle").foregroundStyle(Color.accentColor)
            }.padding(.vertical,4).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(.plain).help(L("File details"))
        .contextMenu {
            Button(L("File details")) { inspected = InspectedFile(path:f.path,scanned:f.allocated) }
            Button(L("Quick Look")) { preview = URL(fileURLWithPath:f.path) }
            Button(L("Reveal in Finder")) { revealInFinder(f.path) }
            Button(L("Copy path")) { copyToPasteboard(f.path) }
            if RemovalPolicy.isEligible(path:f.path) { Divider(); Button(L("Move to Trash…"),role:.destructive) { toTrash = f } }
        }
    }

}

struct MemoryTab: View {
    @EnvironmentObject var hub: MonitorHub
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let m = hub.snapshot?.memory {
                    Card(title: L("Memory composition"), icon: "memorychip") {
                        let parts: [(String, UInt64, Color)] = [(L("App memory"), m.app, .blue), (L("Wired"), m.wired, .orange), (L("Compressed"), m.compressed, .purple), (L("Cached files"), m.cached, .teal), (L("Free"), m.free, .gray)]
                        GeometryReader { g in HStack(spacing: 1) { ForEach(parts, id: \.0) { p in Rectangle().fill(p.2).frame(width: g.size.width * CGFloat(Double(p.1) / Double(max(1, m.total)))) } }.clipShape(Capsule()) }.frame(height: 14)
                        ForEach(parts, id: \.0) { p in HStack { Circle().fill(p.2).frame(width: 8, height: 8); Text(p.0); Spacer(); Text(Fmt.bytes(p.1)).monospacedDigit() } }
                        Divider()
                        HStack { Text(L("Swap used")); Spacer(); Text("\(Fmt.bytes(m.swapUsed)) / \(Fmt.bytes(m.swapTotal))").monospacedDigit() }
                        HStack { Text(L("Pressure")); Spacer(); Text(L(m.pressure.rawValue)) }
                    }
                }
                Card(title: L("Top memory consumers"), icon: "list.number") {
                    ForEach(Array(hub.processes.filter { $0.memoryBytes != nil }.sorted { $0.memorySort > $1.memorySort }.prefix(10))) { p in
                        HStack { AppIconView(path: p.appPath); Text(p.displayName).lineLimit(1); Spacer(); Text(Fmt.bytes(p.memorySort)).monospacedDigit() } }
                }
            }.padding(20)
        }
    }
}
