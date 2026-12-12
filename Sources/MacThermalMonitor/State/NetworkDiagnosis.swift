import SwiftUI
import MTMCore

struct NetworkReport {
    var date = Date()
    var notes: [String] = []
    var files: [PartialDownload] = []
    var redacted: String { ([date.formatted()] + notes).joined(separator: "\n") }
}

extension MonitorHub {
    func diagnoseNetwork() {
        guard !diagnosing else { return }
        diagnosing = true
        selection = .network
        diagnosisTask = Task {
            defer { diagnosing = false }
            let began = Date()
            for _ in 0..<8 where !processNet.contains(where: { $0.downBps != nil }) {
                if case .unavailable = netTopState { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { return }
            }
            let initial = processNet
            let ids = initial.sorted { ($0.downBps ?? 0) > ($1.downBps ?? 0) }.prefix(20).map(\.pid)
            let first = await Task.detached(priority: .utility) { PartialDownload.inspect(ids) }.value
            try? await Task.sleep(nanoseconds: UInt64(min(12,max(3,settings.refreshInterval * 2.5)) * 1e9))
            guard !Task.isCancelled else { return }
            let active = appNetwork.filter { $0.bandwidth > 0 }
            let files = await Task.detached(priority: .utility) { PartialDownload.inspect(ids) }.value
            let earlier = Dictionary(uniqueKeysWithValues: first.map { ($0.id,$0) })
            var result = NetworkReport()
            for row in active.prefix(5) {
                result.notes.append("\(row.name)  ↓ \(row.downBps.map(Fmt.rate) ?? "—")   ↑ \(row.upBps.map(Fmt.rate) ?? "—") · nettop")
                if let p = processes.first(where: { row.pids.contains($0.pid) && ServiceDirectory.role(for: $0) != nil }), let role = ServiceDirectory.role(for:p) {
                    result.notes.append("\(p.name) · \(role). Requesting client unknown.")
                }
            }
            for f in files where f.growth(since: earlier[f.id]) != nil {
                guard let owner = active.first(where: { $0.pids.contains(f.pid) }) else { continue }
                result.files.append(f)
                result.notes.append("\(owner.name) · Likely download. A partial file grew during observed network activity. File and container paths redacted.")
            }
            let services = processes
            let clients = await Task.detached(priority:.utility) { TransferClients.inspect(services:services,since:began) }.value
            for client in clients {
                result.notes.append("Confirmed client in nsurlsessiond log · \(client.bundleID) · \(client.date.formatted()). Transfer size unavailable.")
                if client.bundleID.lowercased() == "com.apple.podcasts" { result.notes.append("Review automatic downloads in Podcasts Settings.") }
            }
            if result.files.isEmpty { result.notes.append(L("No growing partial download file could be verified.")) }
            if active.isEmpty {
                if case .unavailable(let why) = netTopState { result.notes.append(why) }
                else { result.notes.append(L("No active process with two usable traffic samples was observed.")) }
            }
            if let physical = snapshot?.network {
                result.notes.append("\(L("Physical interfaces"))  ↓ \(physical.downBps.map(Fmt.rate) ?? "—")   ↑ \(physical.upBps.map(Fmt.rate) ?? "—")")
                if physical.interfaces.contains(where: { $0.kind == .vpn }) { result.notes.append(L("Tunnel counters are excluded from the physical total.")) }
            }
            networkReport = result
        }
    }
}
