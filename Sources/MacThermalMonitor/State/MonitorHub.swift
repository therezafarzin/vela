import SwiftUI
import AppKit
import Network
import UserNotifications
import MTMCore

@MainActor
final class MonitorHub: ObservableObject {
    let settings: AppSettings
    @Published var diagnosing = false
    @Published var networkReport: NetworkReport?
    var diagnosisTask: Task<Void, Never>?
    let journal = UsageJournal(url: AppSupport.file("network-history.sqlite"))
    private var lastPhysicalStamp: TimeInterval?
    private var lastProcessStamp: TimeInterval?
    private var recordedDay = Calendar.current.startOfDay(for: Date())
    private func receiveTraffic(_ samples: [ProcessNetUsage]) {
        guard netDemand else { return }
        processNet = samples
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastProcessStamp = now }
        guard let lastProcessStamp else { return }
        let dt = now - lastProcessStamp
        guard dt > 0, dt < max(20, settings.refreshInterval * 3) else { return }
        let apps = appNetwork
        alerts.network(apps, settings: settings, daily: Double(todayRx) + Double(todayTx), interval: dt)
        let rows = apps.compactMap { app -> UsageBucket? in
            guard let down = app.downBps, let up = app.upBps, down + up > 0 else { return nil }
            return UsageBucket(name: app.id, down: down, up: up, interval: dt)
        }
        let retention = UserDefaults.standard.integer(forKey: "networkRetention")
        Task { await journal.append(rows, at: Date(), retention: retention > 0 ? retention : 30) }
    }
    let history = HistoryStore()
    let hardware = HardwareInfo.current()

    @Published var selection: SidebarSection = .dashboard { didSet { reconcile() } }
    @Published var snapshot: MetricsSnapshot?
    @Published var processes: [ProcessRow] = []
    @Published var connections: ConnectionSnapshot?
    @Published var processNet: [ProcessNetUsage] = []
    @Published var netTopState: ProcessNetworkState = .stopped
    @Published var networkInfo: NetworkInfo?
    @Published var publicIP: Reading<String>?
    @Published var hostnames: [String: String] = [:]
    @Published var isOnline = true
    @Published var paused = false
    @Published var tick = 0
    @Published var todayRx: UInt64 = 0
    @Published var todayTx: UInt64 = 0
    @Published var findings: [DiagnosisFinding] = []
    @Published private(set) var volume = VolumeInfo.read()
    var diskFree: (bytes: UInt64, fraction: Double)? {
        guard let v = volume else { return nil }
        return (v.freeStrict, 1 - v.usedFraction)
    }
    func refreshDisk() {
        lastDisk = Date()
        volume = VolumeInfo.read()
    }

    private let collector = MetricsCollector()
    private let procCollector = ProcessCollector()
    private let netTop = ProcessNetworkMonitor()
    private let resolver = HostnameResolver()
    private let pathMonitor = NWPathMonitor()
    private var loop: Task<Void, Never>?
    var menuVisible = false { didSet { reconcile() } }
    private var netDemand: Bool { !paused && (menuVisible || diagnosing || (wantsFullUI && selection == .network) || (settings.alertsEnabled && settings.networkAlerts)) }
    private var windowVisible = true
    private var lastInfo = Date.distantPast
    private var lastDisk = Date.distantPast
    private var lastRx: UInt64 = 0, lastTx: UInt64 = 0
    private var observers: [NSObjectProtocol] = []
    private let alerts = AlertEngine()

    init(settings: AppSettings) {
        self.settings = settings
        loadToday()
        netTop.onSample = { [weak self] s in Task { @MainActor in self?.receiveTraffic(s) } }
        netTop.onState = { [weak self] st in Task { @MainActor in self?.netTopState = st } }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                self.isOnline = path.status == .satisfied
                await self.collector.resetBaselines()
                self.lastInfo = .distantPast
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "mtm.path"))
        let nc = NotificationCenter.default, ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.suspendForSleep() } })
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.resumeAfterWake() } })
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.refreshVisibility() } })
        }
        observers.append(nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveToday() }
        })
        start()
    }

    // MARK: lifecycle

    func start() {
        guard loop == nil else { return }       // never run duplicate monitoring tasks
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.cycle()
                try? await Task.sleep(nanoseconds: UInt64(self.currentInterval * 1_000_000_000))
            }
        }
    }
    func stop() { loop?.cancel(); loop = nil; netTop.stop() }
    func togglePause() { paused.toggle(); reconcile() }
    func refreshNow() { Task { await cycle(force: true) } }

    private func suspendForSleep() { stop() }
    private func resumeAfterWake() {
        Task { await collector.resetBaselines(); await procCollector.reset(); start(); reconcile() }
    }
    private func refreshVisibility() {
        windowVisible = NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && $0.occlusionState.contains(.visible) && !$0.isMiniaturized }
        reconcile()
    }

    private var currentInterval: Double {
        if paused { return 2 }
        if windowVisible { return max(1, settings.refreshInterval) }
        if settings.menuBarEnabled { return max(5, settings.refreshInterval) }
        return 15
    }
    private var wantsFullUI: Bool { windowVisible && !paused }
    private var wantsProcesses: Bool { netDemand || wantsFullUI && [.dashboard, .processes, .hardware, .storage, .network, .ports].contains(selection) }
    private var wantsConnections: Bool { wantsFullUI && [.network, .ports].contains(selection) }

    func reconcile() {
        if netDemand { netTop.start(interval: Int(max(1, settings.refreshInterval))) }
        else { netTop.stop(); lastProcessStamp = nil; if !wantsFullUI || selection != .network { processNet = [] } }
    }

    // MARK: sampling

    private func cycle(force: Bool = false) async {
        if paused && !force { return }
        guard windowVisible || settings.menuBarEnabled || settings.alertsEnabled || force else { return }
        let snap = await collector.collect()
        snapshot = snap
        record(snap)
        if force || Date().timeIntervalSince(lastDisk) >= 5 { refreshDisk() }
        alerts.evaluate(snap, settings: settings, diskFreeGB: diskFree.map { Double($0.bytes) / 1e9 })
        if wantsProcesses || force && selection == .processes { processes = await procCollector.processes() }
        if wantsConnections {
            var names: [Int32: String] = [:]
            if processes.isEmpty { processes = await procCollector.processes() }
            for p in processes { names[p.pid] = p.displayName }
            let c = await procCollector.connections(names: names)
            connections = c
            if settings.resolveHostnames { resolveRemoteHosts(c) }
        }
        if (selection == .network || selection == .dashboard) && Date().timeIntervalSince(lastInfo) > 10 {
            lastInfo = Date(); networkInfo = await procCollector.networkInfo()
        }
        if wantsFullUI {
            findings = Diagnosis.evaluate(snapshot: snap, processes: processes, diskFreeFraction: diskFree?.fraction, diskFreeBytes: diskFree?.bytes)
        }
        tick &+= 1
    }

    private func record(_ s: MetricsSnapshot) {
        let d = s.date
        if let c = s.cpu { history.append(.cpu, c.total, at: d) }
        if let m = s.memory { history.append(.memory, m.usedFraction * 100, at: d) }
        if let v = s.network.downBps { history.append(.netDown, v, at: d) }
        if let v = s.network.upBps { history.append(.netUp, v, at: d) }
        if let v = s.temperatures.cpu.value { history.append(.cpuTemp, v, at: d) }
        if let v = s.temperatures.gpu.value { history.append(.gpuTemp, v, at: d) }
        if let v = s.gpu.value { history.append(.gpu, v, at: d) }
        if let v = s.diskIO.value { history.append(.diskRead, v.readBps, at: d); history.append(.diskWrite, v.writeBps, at: d) }
        if let p = s.battery?.powerW { history.append(.power, p, at: d) }
        if let b = s.battery { history.append(.batteryPercent, b.percent, at: d) }
        // persisted daily totals (physical interfaces only)
        let day = Calendar.current.startOfDay(for: d)
        if day != recordedDay { recordedDay = day; todayRx = 0; todayTx = 0 }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastPhysicalStamp, let down = s.network.downBps, let up = s.network.upBps {
            let dt = now - lastPhysicalStamp
            if dt > 0, dt < max(20,currentInterval * 3) {
                let bin = UsageBucket(name: "@physical", down: down, up: up, interval: dt)
                let retention = UserDefaults.standard.integer(forKey: "networkRetention")
                Task { await journal.append([bin], at: d, retention: retention > 0 ? retention : 30) }
            }
        }
        lastPhysicalStamp = now
        let rx = s.network.sessionRx, tx = s.network.sessionTx
        if rx >= lastRx { todayRx += rx - lastRx }; if tx >= lastTx { todayTx += tx - lastTx }
        lastRx = rx; lastTx = tx
        if tick % 15 == 0 { saveToday() }
    }

    // MARK: daily totals persistence

    private struct Totals: Codable { var day: String; var rx: UInt64; var tx: UInt64 }
    private var dayKey: String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f.string(from: Date()) }
    private func loadToday() {
        if let d = try? Data(contentsOf: AppSupport.file("net-today.json")), let t = try? JSONDecoder().decode(Totals.self, from: d), t.day == dayKey {
            todayRx = t.rx; todayTx = t.tx
        }
    }
    func saveToday() {
        if let d = try? JSONEncoder().encode(Totals(day: dayKey, rx: todayRx, tx: todayTx)) { try? d.write(to: AppSupport.file("net-today.json"), options: .atomic) }
    }

    // MARK: network helpers

    func lookupPublicIP() {
        guard settings.publicIPLookup else { return }
        Task {
            do { publicIP = .value(try await PublicIPService.lookup()) }
            catch { publicIP = .unavailable(error.localizedDescription) }
        }
    }
    private func resolveRemoteHosts(_ c: ConnectionSnapshot) {
        let ips = Set(c.rows.filter { $0.scope == .external }.map(\.remoteAddress)).subtracting(hostnames.keys).prefix(20)
        for ip in ips { Task { if let h = await resolver.resolve(ip) { hostnames[ip] = h } else { hostnames[ip] = "" } } }
    }
    var appNetwork: [AppNetworkRow] {
        AppNetworkAggregator.aggregate(usages: processNet, processes: processes, connections: connections?.rows ?? [])
    }

    // MARK: derived

    var menuBarText: String {
        var parts: [String] = []
        if settings.mbActivity { parts.append((snapshot?.network.downBps ?? 0) + (snapshot?.network.upBps ?? 0) > 0 ? "↕" : "·") }
        if settings.mbCPU, let c = snapshot?.cpu { parts.append("CPU \(Fmt.percent(c.total))") }
        if settings.mbTemp, let t = snapshot?.temperatures.cpu.value { parts.append("\(Fmt.number(t, digits: 0))°") }
        if settings.mbMemory, let m = snapshot?.memory { parts.append("MEM \(Fmt.percent(m.usedFraction * 100))") }
        if settings.mbDown, let v = snapshot?.network.downBps { parts.append("↓\(Fmt.rate(v))") }
        if settings.mbUp, let v = snapshot?.network.upBps { parts.append("↑\(Fmt.rate(v))") }
        if settings.mbBattery, let b = snapshot?.battery { parts.append("\(b.isCharging ? "⚡" : "")\(Fmt.percent(b.percent))") }
        return parts.isEmpty ? "MTM" : parts.joined(separator: " ")
    }
    func clearHistory() { history.clear(); tick &+= 1 }
}

// MARK: - Alerts

@MainActor
final class AlertEngine {
    private var last: [String: Date] = [:]
    func requestAuthorization() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    func evaluate(_ s: MetricsSnapshot, settings: AppSettings, diskFreeGB: Double?) {
        guard settings.alertsEnabled, Bundle.main.bundleIdentifier != nil else { return }
        if let c = s.cpu, c.total >= settings.alertCPU { fire("cpu", L("High CPU usage"), L("CPU is at %@.", Fmt.percent(c.total))) }
        if let t = s.temperatures.cpu.value, t >= settings.alertTemp { fire("temp", L("High temperature"), L("CPU temperature is %@ °C.", Fmt.number(t, digits: 0))) }
        if settings.alertMemoryPressure, let m = s.memory, m.pressure == .critical || m.pressure == .warning { fire("mem", L("Memory pressure"), L("The system is under memory pressure.")) }
        if let g = diskFreeGB, g < settings.alertDiskGB { fire("disk", L("Low disk space"), L("Only %@ GB are free.", Fmt.number(g, digits: 1))) }
        if s.thermalPressure.rawValue >= 2 { fire("thermal", L("Thermal pressure"), L("macOS is limiting performance because of heat.")) }
    }
    private var sustained: [String: Double] = [:]
    func network(_ apps: [AppNetworkRow], settings: AppSettings, daily: Double, interval: Double) {
        guard settings.alertsEnabled, settings.networkAlerts, Bundle.main.bundleIdentifier != nil else { sustained = [:]; return }
        var next: [String: Double] = [:]
        for app in apps {
            for (direction,rate) in [("↓",app.downBps),("↑",app.upBps)] where (rate ?? 0) >= settings.networkRate * 1_000_000 {
                let key = direction + app.id
                let seconds = (sustained[key] ?? 0) + interval
                next[key] = seconds
                if seconds >= 30 { fire(key,app.name,"\(direction) \(rate.map(Fmt.rate) ?? "—") · 30 s+") }
            }
        }
        sustained = next
        if daily > settings.dailyLimit * 1e9 { fire("daily","Vela · " + L("Today"),Fmt.bytes(UInt64(daily))) }
    }
    private func fire(_ key: String, _ title: String, _ body: String) {
        if let l = last[key], Date().timeIntervalSince(l) < 600 { return }
        last[key] = Date()
        let c = UNMutableNotificationContent(); c.title = title; c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "mtm.\(key)", content: c, trigger: nil))
    }
}
