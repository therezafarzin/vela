import SwiftUI
import MTMCore

struct StartupView: View {
    @State private var items: [StartupItem] = []
    @State private var inspected: InspectedFile?
    @State private var search = ""
    var filtered: [StartupItem] { items.filter { search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) || ($0.program ?? "").localizedCaseInsensitiveContains(search) } }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("Background jobs that macOS launchd starts for you or for all users. Read-only.")).font(.caption).foregroundStyle(.secondary)
                Spacer(); Button(L("Open Login Items settings")) { openSystemSettings("com.apple.LoginItems-Settings.extension") }
                Button { items = StartupScanner.scan() } label: { Image(systemName: "arrow.clockwise") }
            }.padding(12)
            Divider()
            if filtered.isEmpty { EmptyState(icon: "power", title: L("No launch items found")) }
            else { List(filtered) { i in
                HStack {
                    VStack(alignment: .leading) { Text(i.label).font(.body.weight(.medium)); Text(i.program ?? "—").font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    Spacer()
                    if !i.programExists { Pill(text: L("Program missing"), color: .red) }
                    if i.runAtLoad { Pill(text: L("Runs at login"), color: .blue) }; if i.keepAlive { Pill(text: L("Kept alive"), color: .purple) }
                    Pill(text: L(i.scope.rawValue), color: .gray)
                }.contentShape(Rectangle()).onTapGesture { inspected = InspectedFile(path:i.path) }.contextMenu { Button(L("Reveal in Finder")) { revealInFinder(i.path) }; Button(L("Copy path")) { copyToPasteboard(i.path) } } } }
        }
        .sheet(item:$inspected) { FileInspector(file:$0) }
        .searchable(text: $search, prompt: L("Search"))
        .task { items = StartupScanner.scan() }
    }
}
