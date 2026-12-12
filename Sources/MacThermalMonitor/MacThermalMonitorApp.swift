import SwiftUI
import AppKit
import MTMCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !AppSettings.shared.menuBarEnabled }
}

@main
struct MacThermalMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var settings = AppSettings.shared
    @StateObject private var hub: MonitorHub
    @StateObject private var storage = StorageModel()
    @StateObject private var leftovers = LeftoverModel()

    init() { _hub = StateObject(wrappedValue: MonitorHub(settings: AppSettings.shared)) }

    var body: some Scene {
        Window("Vela", id: "main") {
            RootView().environmentObject(hub).environmentObject(settings).environmentObject(storage).environmentObject(leftovers)
        }
        .commands {
            CommandGroup(after: .sidebar) {
                ForEach(Array(SidebarSection.allCases.enumerated()), id: \.element) { i, s in
                    Button(s.title) { hub.selection = s }.keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                }
                Divider()
                Button(L("Refresh now")) { hub.refreshNow() }.keyboardShortcut("r", modifiers: .command)
                Button(hub.paused ? L("Resume monitoring") : L("Pause monitoring")) { hub.togglePause() }.keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }
        MenuBarExtra(isInserted: Binding(get: { settings.menuBarEnabled }, set: { value in if settings.menuBarEnabled != value { settings.menuBarEnabled = value } })) {
            MenuBarPopover().environmentObject(hub).environment(\.layoutDirection, settings.language.layoutDirection)
        } label: { Text(hub.menuBarText).monospacedDigit() }
        .menuBarExtraStyle(.window)
    }
}
