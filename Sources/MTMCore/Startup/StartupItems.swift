import Foundation

public struct StartupItem: Identifiable, Sendable, Hashable {
    public enum Scope: String, Sendable { case userAgent = "User agent", globalAgent = "Global agent", globalDaemon = "Global daemon" }
    public var id: String { path }
    public let label: String
    public let path: String
    public let program: String?
    public let scope: Scope
    public let runAtLoad: Bool
    public let keepAlive: Bool
    public let programExists: Bool
}

/// Read-only inventory of launchd jobs. (Login Items / Background Items cannot be enumerated with public APIs —
/// the UI links to System Settings › General › Login Items instead.)
public enum StartupScanner {
    public static func scan(home: String = NSHomeDirectory()) -> [StartupItem] {
        let dirs: [(String, StartupItem.Scope)] = [("\(home)/Library/LaunchAgents", .userAgent), ("/Library/LaunchAgents", .globalAgent), ("/Library/LaunchDaemons", .globalDaemon)]
        var out: [StartupItem] = []
        for (dir, scope) in dirs {
            for f in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() where f.hasSuffix(".plist") {
                let p = dir + "/" + f
                guard let d = NSDictionary(contentsOfFile: p) else { continue }
                let prog = (d["Program"] as? String) ?? (d["ProgramArguments"] as? [String])?.first
                let keep = (d["KeepAlive"] as? Bool) ?? (d["KeepAlive"] is NSDictionary)
                out.append(StartupItem(label: (d["Label"] as? String) ?? f, path: p, program: prog, scope: scope,
                                       runAtLoad: (d["RunAtLoad"] as? Bool) ?? false, keepAlive: keep,
                                       programExists: prog.map { FileManager.default.fileExists(atPath: $0) } ?? true))
            }
        }
        return out
    }
}
