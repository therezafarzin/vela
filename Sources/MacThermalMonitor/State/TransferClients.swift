import Foundation
import OSLog
import MTMCore

struct ClientObservation {
    let pid: Int32
    let bundleID: String
    let date: Date
}

enum TransferClients {
    /// Keep only explicit client labels from the verified daemon PID in the observation window.
    /// A daemon can serve several clients, so never allocate its rate to a client.
    static func inspect(services: [ProcessRow], since: Date) -> [ClientObservation] {
        let ids = services.filter { $0.path?.hasSuffix("/nsurlsessiond") == true && ServiceDirectory.role(for:$0) != nil }.map(\.pid)
        guard !ids.isEmpty, let store = try? OSLogStore.local() else { return [] }
        let predicate = NSPredicate(format:"processIdentifier IN %@ AND eventMessage CONTAINS[c] %@",ids,"client")
        let pattern = #"(?i)\bclient(?:BundleIdentifier| bundle identifier| bundle ID| identifier)?\s*[=:]\s*["']?([a-z0-9-]+(?:\.[a-z0-9-]+)+)"#
        guard let regex = try? NSRegularExpression(pattern:pattern),
              let entries = try? store.getEntries(at:store.position(date:since),matching:predicate) else { return [] }
        var observations: [ClientObservation] = []
        var seen = Set<String>()
        for case let entry as OSLogEntryLog in entries.prefix(300) {
            let message = entry.composedMessage
            if let match = regex.firstMatch(in:message,range:NSRange(message.startIndex...,in:message)),
               let r = Range(match.range(at:1),in:message) {
                let id = String(message[r])
                if seen.insert("\(entry.processIdentifier)/\(id)").inserted {
                    observations.append(.init(pid:entry.processIdentifier,bundleID:id,date:entry.date))
                }
            }
        }
        return observations
    }
}
