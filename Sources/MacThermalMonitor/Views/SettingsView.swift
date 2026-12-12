import SwiftUI
import MTMCore

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var hub: MonitorHub
    @EnvironmentObject var storage: StorageModel
    @State private var notice: String?

    var body: some View {
        Form {
            Section(L("General")) {
                Picker(L("Language"), selection: $settings.language) { Text(L("System")).tag(AppLanguage.system); Text("English").tag(AppLanguage.en); Text("فارسی").tag(AppLanguage.fa) }
                Picker(L("Refresh interval"), selection: $settings.refreshInterval) { ForEach([1.0, 2.0, 5.0, 10.0], id: \.self) { Text("\(Fmt.int(Int($0))) s").tag($0) } }
                Text(L("When the window is hidden the app samples less often to save energy.")).font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Menu bar")) {
                Toggle(L("Show menu bar monitor"), isOn: $settings.menuBarEnabled)
                Group {
                    Toggle(L("Network activity indicator"),isOn:$settings.mbActivity)
                    Toggle(L("CPU usage"), isOn: $settings.mbCPU); Toggle(L("Temperature"), isOn: $settings.mbTemp); Toggle(L("Memory usage"), isOn: $settings.mbMemory)
                    Toggle(L("Download speed"), isOn: $settings.mbDown); Toggle(L("Upload speed"), isOn: $settings.mbUp); Toggle(L("Battery"), isOn: $settings.mbBattery)
                }.disabled(!settings.menuBarEnabled)
            }
            Section(L("Network & privacy")) {
                Toggle(L("Allow public IP lookup"), isOn: $settings.publicIPLookup)
                Text(L("When enabled and requested, the app contacts api.ipify.org to learn your public IP address. Nothing else leaves your Mac.")).font(.caption).foregroundStyle(.secondary)
                Toggle(L("Resolve remote hostnames"), isOn: $settings.resolveHostnames)
                Text(L("Reverse DNS lookups send the remote IP addresses to your DNS resolver. Off by default.")).font(.caption).foregroundStyle(.secondary)
                Toggle(L("Show system processes in Ports"), isOn: $settings.showAllProcesses)
            }
            Section(L("Alerts")) {
                Toggle(L("Enable notifications"), isOn: $settings.alertsEnabled).onChange(of: settings.alertsEnabled) { on in hub.reconcile(); if on { AlertEngine().requestAuthorization() } }
                Group {
                    Toggle(L("Network alerts"), isOn:$settings.networkAlerts).onChange(of:settings.networkAlerts) { _ in hub.reconcile() }
                    Stepper("\(L("Sustained traffic")) · \(settings.networkRate, specifier:"%.1f") MB/s",value:$settings.networkRate,in:0.5...100,step:0.5)
                    Stepper("\(L("Daily usage limit")) · \(Int(settings.dailyLimit)) GB",value:$settings.dailyLimit,in:1...200)
                    Stepper("\(L("CPU above")) \(Fmt.int(Int(settings.alertCPU)))%", value: $settings.alertCPU, in: 50...100, step: 5)
                    Stepper("\(L("Temperature above")) \(Fmt.int(Int(settings.alertTemp))) °C", value: $settings.alertTemp, in: 60...110, step: 5)
                    Stepper("\(L("Free disk below")) \(Fmt.int(Int(settings.alertDiskGB))) GB", value: $settings.alertDiskGB, in: 1...100, step: 5)
                    Toggle(L("Memory pressure"), isOn: $settings.alertMemoryPressure)
                }.disabled(!settings.alertsEnabled)
            }
            Section(L("Permissions")) {
                permission(L("Full Disk Access"), L("Optional. Lets Storage measure protected folders. Other features do not need it."), StorageScanner.hasFullDiskAccess()) { fullDiskAccessSettings() }
                permission(L("Notifications"), L("Needed only for alerts."), nil) { openSystemSettings("com.apple.Notifications-Settings.extension") }
                permission(L("Location (Wi-Fi name)"), L("Optional. macOS hides the Wi-Fi network name unless Location access is allowed."), nil) { openSystemSettings("com.apple.preference.security?Privacy_LocationServices") }
                Text(L("Administrator authorization is requested by macOS, once per batch, only when removing root-owned leftovers. This app never sees your password.")).font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Data")) {
                Button(L("Clear monitoring history")) { hub.clearHistory(); notice = L("History cleared.") }
                Button(L("Clear storage scan cache")) { StorageCache.clear(); notice = L("Cache cleared.") }
                if let n = notice { Text(n).font(.caption).foregroundStyle(.secondary) }
            }
            Section(L("About")) {
                Text("Vela 5.1.2").font(.headline)
                Text(L("All data stays on this Mac. No telemetry.")).font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
    func permission(_ title: String, _ desc: String, _ granted: Bool?, _ action: @escaping () -> Void) -> some View {
        HStack { VStack(alignment: .leading) { Text(title); Text(desc).font(.caption).foregroundStyle(.secondary) }; Spacer()
            if let g = granted { Pill(text: g ? L("Granted") : L("Not granted"), color: g ? .green : .orange) }
            Button(L("Open Settings")) { action() } }
    }
}
