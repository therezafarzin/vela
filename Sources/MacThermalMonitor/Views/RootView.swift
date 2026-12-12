import SwiftUI
import MTMCore

struct RootView: View {
    @EnvironmentObject var hub: MonitorHub
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var storage: StorageModel
    @EnvironmentObject var leftovers: LeftoverModel

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "cpu").font(.title2).foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Vela").font(.headline)
                        Text(hub.snapshot?.cpu.map { "CPU \(Fmt.percent($0.total))" } ?? "CPU —").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.padding(12)
                List(selection: $hub.selection) {
                    ForEach(SidebarSection.allCases.filter { $0 != .settings }) { s in Label(s.title, systemImage: s.icon).tag(s) }
                    Divider()
                    Label(SidebarSection.settings.title, systemImage: SidebarSection.settings.icon).tag(SidebarSection.settings)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        } detail: {
            detail.navigationTitle(hub.selection.title)
                .toolbar {
                    ToolbarItemGroup {
                        Button { hub.togglePause() } label: { Image(systemName: hub.paused ? "play.fill" : "pause.fill") }
                            .help(hub.paused ? L("Resume monitoring") : L("Pause monitoring"))
                        Button { hub.refreshNow() } label: { Image(systemName: "arrow.clockwise") }.help(L("Refresh now"))
                    }
                }
        }
        .frame(minWidth: 960, minHeight: 620)
        .environment(\.layoutDirection, settings.language.layoutDirection)
        .environment(\.locale, settings.language.locale)
        .id(settings.language)
    }

    @ViewBuilder var detail: some View {
        switch hub.selection {
        case .dashboard: DashboardView()
        case .processes: ProcessesView()
        case .network: NetworkView()
        case .ports: PortsView()
        case .leftovers: LeftoversView()
        case .storage: StorageView()
        case .hardware: HardwareView()
        case .startup: StartupView()
        case .settings: SettingsView()
        }
    }
}
