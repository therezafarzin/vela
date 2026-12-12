import SwiftUI
import MTMCore

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    @Published var language: AppLanguage { didSet { d.set(language.rawValue, forKey: "v5.language"); Localizer.shared.apply(language) } }
    @Published var refreshInterval: Double { didSet { d.set(refreshInterval, forKey: "v5.interval") } }
    @Published var menuBarEnabled: Bool { didSet { d.set(menuBarEnabled, forKey: "v5.mb.enabled") } }
    @Published var mbActivity: Bool { didSet { d.set(mbActivity,forKey:"mb.activity") } }
    @Published var networkAlerts: Bool { didSet { d.set(networkAlerts,forKey:"alerts.net") } }
    @Published var networkRate: Double { didSet { d.set(networkRate,forKey:"alerts.rate") } }
    @Published var dailyLimit: Double { didSet { d.set(dailyLimit,forKey:"alerts.day") } }
    @Published var mbCPU: Bool { didSet { d.set(mbCPU, forKey: "v5.mb.cpu") } }
    @Published var mbTemp: Bool { didSet { d.set(mbTemp, forKey: "v5.mb.temp") } }
    @Published var mbMemory: Bool { didSet { d.set(mbMemory, forKey: "v5.mb.mem") } }
    @Published var mbDown: Bool { didSet { d.set(mbDown, forKey: "v5.mb.down") } }
    @Published var mbUp: Bool { didSet { d.set(mbUp, forKey: "v5.mb.up") } }
    @Published var mbBattery: Bool { didSet { d.set(mbBattery, forKey: "v5.mb.batt") } }
    @Published var publicIPLookup: Bool { didSet { d.set(publicIPLookup, forKey: "v5.net.publicip") } }
    @Published var resolveHostnames: Bool { didSet { d.set(resolveHostnames, forKey: "v5.net.resolve") } }
    @Published var showAllProcesses: Bool { didSet { d.set(showAllProcesses, forKey: "v5.ports.showall") } }
    @Published var alertsEnabled: Bool { didSet { d.set(alertsEnabled, forKey: "v5.alerts.enabled") } }
    @Published var alertCPU: Double { didSet { d.set(alertCPU, forKey: "v5.alerts.cpu") } }
    @Published var alertTemp: Double { didSet { d.set(alertTemp, forKey: "v5.alerts.temp") } }
    @Published var alertDiskGB: Double { didSet { d.set(alertDiskGB, forKey: "v5.alerts.disk") } }
    @Published var alertMemoryPressure: Bool { didSet { d.set(alertMemoryPressure, forKey: "v5.alerts.mem") } }
    @Published var excludedLeftovers: [String] { didSet { d.set(excludedLeftovers, forKey: "v5.leftovers.excluded") } }

    private init() {
        func b(_ k: String, _ def: Bool) -> Bool { UserDefaults.standard.object(forKey: k) as? Bool ?? def }
        func n(_ k: String, _ def: Double) -> Double { UserDefaults.standard.object(forKey: k) as? Double ?? def }
        mbActivity = b("mb.activity",false); networkAlerts = b("alerts.net",false); networkRate = n("alerts.rate",1); dailyLimit = n("alerts.day",5)
        language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "v5.language") ?? "") ?? .system
        refreshInterval = n("v5.interval", 2)
        menuBarEnabled = b("v5.mb.enabled", true); mbCPU = b("v5.mb.cpu", true); mbTemp = b("v5.mb.temp", false)
        mbMemory = b("v5.mb.mem", false); mbDown = b("v5.mb.down", false); mbUp = b("v5.mb.up", false); mbBattery = b("v5.mb.batt", false)
        publicIPLookup = b("v5.net.publicip", false); resolveHostnames = b("v5.net.resolve", false)
        showAllProcesses = b("v5.ports.showall", false)
        alertsEnabled = b("v5.alerts.enabled", false); alertCPU = n("v5.alerts.cpu", 90); alertTemp = n("v5.alerts.temp", 95)
        alertDiskGB = n("v5.alerts.disk", 10); alertMemoryPressure = b("v5.alerts.mem", true)
        excludedLeftovers = UserDefaults.standard.stringArray(forKey: "v5.leftovers.excluded") ?? []
        Localizer.shared.apply(language)
    }
}

enum SidebarSection: String, CaseIterable, Identifiable {
    case dashboard, processes, network, ports, leftovers, storage, hardware, startup, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dashboard: return L("Dashboard"); case .processes: return L("Processes"); case .network: return L("Network")
        case .ports: return L("Ports"); case .leftovers: return L("Leftovers"); case .storage: return L("Storage")
        case .hardware: return L("Hardware"); case .startup: return L("Startup"); case .settings: return L("Settings")
        }
    }
    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.67percent"; case .processes: return "list.bullet.rectangle"
        case .network: return "network"; case .ports: return "point.3.connected.trianglepath.dotted"
        case .leftovers: return "trash.slash"; case .storage: return "internaldrive"; case .hardware: return "thermometer.medium"
        case .startup: return "power"; case .settings: return "gearshape"
        }
    }
}
