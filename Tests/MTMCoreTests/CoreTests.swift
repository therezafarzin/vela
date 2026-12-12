import XCTest
@testable import MTMCore

final class FormatTests: XCTestCase {
    func testBytes() {
        Fmt.locale = Locale(identifier: "en_US")
        XCTAssertEqual(Fmt.bytes(0), "0 B")
        XCTAssertEqual(Fmt.bytes(1_500), "1.5 KB")
        XCTAssertEqual(Fmt.bytes(2_500_000_000), "2.50 GB")
    }
    func testDuration() { XCTAssertEqual(Fmt.duration(90_000), "1d 1h") }
    func testPersianDigits() {
        Fmt.locale = Locale(identifier: "fa_IR")
        XCTAssertNotEqual(Fmt.int(5), "5")
        Fmt.locale = Locale(identifier: "en_US")
    }
}

final class HistoryTests: XCTestCase {
    func testRangesAndDownsample() {
        let h = HistoryStore(); let now = Date()
        for i in 0..<400 { h.append(.cpu, Double(i), at: now.addingTimeInterval(Double(i) - 400)) }
        XCTAssertLessThanOrEqual(h.series(.cpu, range: .minute, now: now).count, 61)
        XCTAssertLessThanOrEqual(h.series(.cpu, range: .hour, now: now).count, 300)
        XCTAssertTrue(h.series(.netDown, range: .hour, now: now).isEmpty)   // no data is empty, not zero
    }
}

final class NettopParserTests: XCTestCase {
    func testParsesSamples() {
        var p = NettopParser()
        XCTAssertNil(p.feed("time,,bytes_in,bytes_out,"))
        XCTAssertNil(p.feed("12:00:00.1,Safari.123,1000,200,"))
        XCTAssertNil(p.feed("12:00:00.1,com.apple.Foo.45,7,8,"))
        let rows = p.feed("time,,bytes_in,bytes_out,")
        XCTAssertEqual(rows, [NettopRow(name: "Safari", pid: 123, bytesIn: 1000, bytesOut: 200),
                              NettopRow(name: "com.apple.Foo", pid: 45, bytesIn: 7, bytesOut: 8)])
    }
    func testIgnoresGarbage() { var p = NettopParser(); _ = p.feed("time,,bytes_in,bytes_out,"); XCTAssertNil(p.feed("nonsense")); XCTAssertNil(p.flush()) }
}

final class ConnectionTests: XCTestCase {
    func row(_ st: ConnectionState, _ lp: UInt16, _ rp: UInt16, proto: TransportProtocol = .tcp, remote: String = "93.184.216.34") -> ConnectionRow {
        ConnectionRow(pid: 1, fd: Int32(lp), processName: "x", proto: proto, isIPv6: false, state: st, localAddress: "192.168.1.2", localPort: lp, remoteAddress: rp == 0 ? "*" : remote, remotePort: rp)
    }
    func testDirection() {
        let rows = ConnectionClassifier.classify([row(.listen, 8080, 0), row(.established, 8080, 55000), row(.established, 51000, 443), row(.established, 3000, 4000)])
        XCTAssertEqual(rows.map(\.direction), [.listening, .incoming, .outgoing, .unknown])
    }
    func testScope() {
        XCTAssertEqual(row(.established, 51000, 443, remote: "127.0.0.1").scope, .localhost)
        XCTAssertEqual(row(.established, 51000, 443).scope, .external)
        XCTAssertEqual(row(.listen, 80, 0).scope, .none)
    }
    func testReachability() {
        let r = ConnectionRow(pid: 1, fd: 1, processName: "x", proto: .tcp, isIPv6: false, state: .listen, localAddress: "127.0.0.1", localPort: 1, remoteAddress: "*", remotePort: 0)
        XCTAssertEqual(r.reachability, .thisMacOnly)
    }
    func testLiveSnapshotDoesNotCrash() { _ = ConnectionMonitor().snapshot() }
}

final class ProcessGuardTests: XCTestCase {
    func testProtection() {
        XCTAssertEqual(ProcessGuard.evaluate(pid: 1, uid: 0, path: nil, name: "launchd"), .essentialSystem("launchd / kernel"))
        XCTAssertEqual(ProcessGuard.evaluate(pid: 400, uid: 501, path: nil, name: "WindowServer", currentUID: 501, selfPID: 9), .essentialSystem("WindowServer"))
        XCTAssertEqual(ProcessGuard.evaluate(pid: 400, uid: 0, path: "/Applications/X.app/Contents/MacOS/x", name: "x", currentUID: 501, selfPID: 9), .notOwnedByUser)
        XCTAssertEqual(ProcessGuard.evaluate(pid: 400, uid: 501, path: "/Applications/X.app/Contents/MacOS/x", name: "x", currentUID: 501, selfPID: 9), .eligible)
        XCTAssertEqual(ProcessGuard.evaluate(pid: 9, uid: 501, path: nil, name: "me", currentUID: 501, selfPID: 9), .selfProcess)
        XCTAssertEqual(ProcessGuard.evaluate(pid: 77, uid: 501, path: "/System/Library/x", name: "x", currentUID: 501, selfPID: 9), .essentialSystem("/System/Library/x"))
    }
    func testTerminateRefusesStaleIdentity() {
        let me = ProcessGuard.capture(pid: getpid())!
        let stale = ProcessIdentity(pid: me.pid, startSeconds: me.startSeconds - 100, path: me.path, name: me.name, uid: me.uid)
        XCTAssertEqual(ProcessController.terminate(stale, force: false), .refused(.identityChanged))
        XCTAssertEqual(ProcessController.terminate(me, force: false), .refused(.selfProcess))   // never kills the test runner
    }
}

final class MetricsSmokeTests: XCTestCase {
    func testCPUAndMemory() {
        let c = CPUMonitor(); XCTAssertNil(c.sample()); Thread.sleep(forTimeInterval: 0.3)
        let s = c.sample(); XCTAssertNotNil(s); XCTAssertTrue((0...100).contains(s!.total))
        let m = MemoryMonitor().sample()!; XCTAssertGreaterThan(m.total, 0); XCTAssertLessThanOrEqual(m.used, m.total)
    }
    func testNetworkNoDoubleCountingFilter() {
        XCTAssertTrue(NetworkMonitor.isPhysical("en0")); XCTAssertTrue(NetworkMonitor.isPhysical("en12"))
        for n in ["utun3", "lo0", "bridge0", "awdl0", "llw0", "ap1", "ipsec0", "gif0"] { XCTAssertFalse(NetworkMonitor.isPhysical(n), n) }
        XCTAssertTrue(NetworkMonitor.isVPN("utun3"))
        let m = NetworkMonitor(); XCTAssertNil(m.sample().downBps)   // first sample has no baseline
    }
    func testProcessSampler() {
        let s = ProcessSampler(); _ = s.sample(allowPsFallback: false); Thread.sleep(forTimeInterval: 0.2)
        let rows = s.sample(allowPsFallback: false)
        XCTAssertTrue(rows.contains { $0.pid == getpid() })
    }
    func testDiagnosisHealthy() {
        let f = Diagnosis.evaluate(snapshot: nil, processes: [], diskFreeFraction: 0.5, diskFreeBytes: 100_000_000_000)
        XCTAssertEqual(f.first?.code, .allGood)
        let low = Diagnosis.evaluate(snapshot: nil, processes: [], diskFreeFraction: 0.03, diskFreeBytes: 5_000_000_000)
        XCTAssertEqual(low.first?.code, .lowDisk)
    }
}

final class StorageScannerTests: XCTestCase {
    var tmp: String!
    override func setUp() {
        tmp = (NSTemporaryDirectory() as NSString).appendingPathComponent("mtm-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: tmp) }
    func write(_ rel: String, bytes: Int) {
        let p = tmp + "/" + rel
        try? FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: p, contents: Data(repeating: 7, count: bytes))
    }
    func rules() -> StorageRules {
        var r = StorageRules.standard(home: tmp)
        r.roots = [ScanRoot(path: tmp, category: .other)]
        r.exactRules = ["\(tmp!)/Documents": .documents, "\(tmp!)/Library/Caches": .caches]
        return r
    }
    func testSmallArchivesKeepPaths() async {
        write("Documents/a.zip", bytes: 8192)
        write("Documents/b.zip", bytes: 16384)
        let result = await StorageScanner(rules: rules()).scan { _ in }
        XCTAssertEqual(Set((result.roots[.archives] ?? []).map(\.name)), ["a.zip","b.zip"])
    }
    func testProtectApplicationContents() {
        XCTAssertFalse(RemovalPolicy.isEligible(path: "/Users/me/Downloads/Game.APP/Contents/Resources/a.pak", home:"/Users/me"))
        XCTAssertFalse(RemovalPolicy.isEligible(path: "/private/var/vm/sleepimage", home:"/Users/me"))
    }
    func testCapacityExcludesPurgeableSpace() {
        let v = VolumeInfo(name:"Test",format:"APFS",total:100,freeStrict:23,freeImportant:29)
        XCTAssertEqual(v.usedFraction,0.77,accuracy:0.0001)
        XCTAssertEqual(v.purgeable,6)
    }
    func testCategoriesHardLinksSymlinksArchives() async throws {
        write("Documents/a.bin", bytes: 3_000_000); write("Library/Caches/c.bin", bytes: 2_000_000); write("misc/m.bin", bytes: 1_500_000)
        write("Documents/big.zip", bytes: 2_500_000)
        try FileManager.default.linkItem(atPath: tmp + "/Documents/a.bin", toPath: tmp + "/Documents/a-hardlink.bin")
        try FileManager.default.createSymbolicLink(atPath: tmp + "/loop", withDestinationPath: tmp)       // would recurse forever if followed
        let vol = VolumeInfo(name: "t", format: "", total: 100_000_000, freeStrict: 50_000_000, freeImportant: 50_000_000)
        let res = await StorageScanner(rules: rules()).scan(volume: vol) { _ in }
        func size(_ c: StorageCategory) -> UInt64 { res.summary(c)?.allocated ?? 0 }
        XCTAssertGreaterThanOrEqual(size(.documents), 3_000_000); XCTAssertLessThan(size(.documents), 3_100_000)   // hardlink counted once; zip moved to archives
        XCTAssertGreaterThanOrEqual(size(.archives), 2_500_000)
        XCTAssertGreaterThanOrEqual(size(.caches), 2_000_000)
        XCTAssertGreaterThanOrEqual(size(.other), 1_500_000)
        XCTAssertFalse(res.cancelled)
        XCTAssertFalse((res.roots[.documents] ?? []).isEmpty)       // drill-down data exists
    }
    func testCancellation() async {
        for i in 0..<200 { write("d\(i)/f.bin", bytes: 1000) }
        let task = Task { await StorageScanner(rules: self.rules()).scan(volume: nil) { _ in } }
        task.cancel()
        _ = await task.value      // must return promptly
    }
    func testPermissionDeniedIsReportedNotGuessed() async throws {
        write("locked/x.bin", bytes: 10); chmod(tmp + "/locked", 0o000)
        defer { chmod(tmp + "/locked", 0o755) }
        let res = await StorageScanner(rules: rules()).scan(volume: nil) { _ in }
        XCTAssertTrue(res.restrictedPaths.contains { $0.hasSuffix("/locked") })
    }
    func testRemovalPolicy() {
        let h = "/Users/u"
        XCTAssertTrue(RemovalPolicy.isEligible(path: h + "/Downloads/a.dmg", home: h))
        XCTAssertTrue(RemovalPolicy.isEligible(path: h + "/Library/Caches/com.x/y", home: h))
        XCTAssertFalse(RemovalPolicy.isEligible(path: h + "/Downloads", home: h))
        XCTAssertFalse(RemovalPolicy.isEligible(path: h, home: h))
        XCTAssertFalse(RemovalPolicy.isEligible(path: h + "/Library/Preferences/x.plist", home: h))
        XCTAssertFalse(RemovalPolicy.isEligible(path: "/System/Library/x", home: h))
        XCTAssertFalse(RemovalPolicy.isEligible(path: h + "/Pictures/Photos Library.photoslibrary", home: h))
    }
}

final class LeftoverTests: XCTestCase {
    func testBundleIDExtraction() {
        XCTAssertEqual(BundleIDParser.extract(fromEntryName: "com.foo.bar.plist"), "com.foo.bar")
        XCTAssertEqual(BundleIDParser.extract(fromEntryName: "com.foo.bar.savedState"), "com.foo.bar")
        XCTAssertEqual(BundleIDParser.extract(fromEntryName: "group.com.shayesapps.countdown"), "com.shayesapps.countdown")
        XCTAssertEqual(BundleIDParser.extract(fromEntryName: "ABCDE12345.com.foo.bar"), "com.foo.bar")
        XCTAssertNil(BundleIDParser.extract(fromEntryName: "TestDafStudio"))     // name-only is never an ID match
        XCTAssertNil(BundleIDParser.extract(fromEntryName: "Google"))
    }
    func testRelated() {
        XCTAssertTrue(BundleIDParser.related("com.foo.app", "com.foo.app.helper"))
        XCTAssertFalse(BundleIDParser.related("com.foo.app", "com.foo.appstore"))
    }

    func makeEnv(home: String, installed: [String], known: [String: KnownApp] = [:]) -> LeftoverEnvironment {
        let apps = installed.map { InstalledApp(bundleID: $0, name: $0, path: "/Applications/\($0).app", version: nil) }
        return LeftoverEnvironment(home: home, userCacheDir: nil, userTempDir: nil, installed: InstalledAppIndex(apps: apps), known: known,
                                   receiptIDs: [], runningIDs: [], isRegisteredWithLaunchServices: { _ in false }, includeSystemLocations: false)
    }
    var home: String!
    override func setUp() {
        home = (NSTemporaryDirectory() as NSString).appendingPathComponent("mtm-home-\(UUID().uuidString)")
        for d in ["Caches", "Preferences", "Application Support", "Containers"] { try? FileManager.default.createDirectory(atPath: "\(home!)/Library/\(d)", withIntermediateDirectories: true) }
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }
    func touch(_ rel: String) { let p = "\(home!)/Library/\(rel)"; try? FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true); FileManager.default.createFile(atPath: p, contents: Data(count: 4096)) }

    func testDetectionRulesAndProtection() {
        touch("Caches/org.gone.tool/c.bin"); touch("Preferences/org.gone.tool.plist")
        touch("Caches/com.installed.app/c.bin"); touch("Caches/com.installed.app.helper/c.bin")     // helper of an installed app: protected
        touch("Caches/com.apple.Safari/c.bin")                                                       // Apple: protected
        touch("Caches/com.vendor.other/c.bin")                                                       // same vendor as installed app: review-only
        touch("Application Support/TestDafStudio/x.bin")                                             // name-only: never reported
        touch("Caches/old.removed.app/c.bin")
        let known = ["old.removed.app": KnownApp(name: "Removed", firstSeen: Date(), lastSeen: Date(), path: "/Applications/Removed.app")]
        let env = makeEnv(home: home, installed: ["com.installed.app", "com.vendor.keeper"], known: known)
        let items = LeftoverScanner(env: env).scan(isCancelled: { false })
        let byID = Dictionary(grouping: items, by: \.bundleID)
        XCTAssertNotNil(byID["org.gone.tool"]); XCTAssertEqual(byID["org.gone.tool"]?.count, 2)
        XCTAssertEqual(byID["org.gone.tool"]?.first?.confidence, .medium)
        XCTAssertNil(byID["com.installed.app"]); XCTAssertNil(byID["com.installed.app.helper"]); XCTAssertNil(byID["com.apple.Safari"])
        XCTAssertEqual(byID["com.vendor.other"]?.first?.confidence, .low)
        XCTAssertFalse(byID["com.vendor.other"]!.first!.isEligible)
        XCTAssertEqual(byID["old.removed.app"]?.first?.confidence, .high)
        XCTAssertFalse(items.contains { $0.path.contains("TestDafStudio") })
    }
    func testSymlinksNeverCandidates() throws {
        try FileManager.default.createSymbolicLink(atPath: "\(home!)/Library/Caches/org.link.tool", withDestinationPath: NSTemporaryDirectory())
        let items = LeftoverScanner(env: makeEnv(home: home, installed: [])).scan(isCancelled: { false })
        XCTAssertTrue(items.isEmpty)
    }

    struct FakeTrash: Trashing {
        let dir: String
        func trash(_ url: URL) throws -> URL? { let d = URL(fileURLWithPath: dir).appendingPathComponent(url.lastPathComponent); try FileManager.default.moveItem(at: url, to: d); return d }
    }
    func testBatchRemoverDryRunAndRealBatch() throws {
        touch("Caches/org.gone.tool/c.bin"); touch("Caches/org.gone2.tool/c.bin")
        let trash = home + "/FakeTrash"; try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
        let a = LeftoverScanner.realPath("\(home!)/Library/Caches/org.gone.tool")!, b = LeftoverScanner.realPath("\(home!)/Library/Caches/org.gone2.tool")!
        let h = (a as NSString).deletingLastPathComponent.replacingOccurrences(of: "/Library/Caches", with: "")
        let remover = BatchRemover(trasher: FakeTrash(dir: trash), home: h)
        let reqs = [RemovalRequest(path: a, size: 10, appName: "A", requiresAdmin: false), RemovalRequest(path: b, size: 10, appName: "B", requiresAdmin: false)]
        let dry = remover.remove(reqs, dryRun: true, allowAdministrator: false, isCancelled: { false })
        XCTAssertEqual(dry.wouldRemove.count, 2); XCTAssertTrue(FileManager.default.fileExists(atPath: a))
        let real = remover.remove(reqs, dryRun: false, allowAdministrator: false, isCancelled: { false })
        XCTAssertEqual(real.removed.count, 2); XCTAssertFalse(FileManager.default.fileExists(atPath: a)); XCTAssertTrue(FileManager.default.fileExists(atPath: trash + "/org.gone.tool"))
    }
    func testBatchRemoverRefusesUnsafe() throws {
        let h = NSHomeDirectory()
        let remover = BatchRemover(trasher: FakeTrash(dir: NSTemporaryDirectory()), home: h)
        let sym = "\(home!)/Library/Caches/link"; try FileManager.default.createSymbolicLink(atPath: sym, withDestinationPath: "/tmp")
        let rep = remover.remove([
            RemovalRequest(path: "/etc/hosts", size: 1, appName: "x", requiresAdmin: false),
            RemovalRequest(path: "\(h)/Documents", size: 1, appName: "x", requiresAdmin: false),
            RemovalRequest(path: sym, size: 1, appName: "x", requiresAdmin: false),
            RemovalRequest(path: "\(h)/Library/Caches/com.apple.thing", size: 1, appName: "x", requiresAdmin: false)], dryRun: false, allowAdministrator: false, isCancelled: { false })
        XCTAssertEqual(rep.removed.count, 0); XCTAssertTrue(FileManager.default.fileExists(atPath: "/etc/hosts"))
        XCTAssertEqual(rep.skipped.count, 4)
    }
    @MainActor func testRejectsProtectedBatch() async {
        let result = await BatchRemover().recycle([.init(path:"/etc/hosts",size:0,appName:"test",requiresAdmin:true)],dryRun:true)
        XCTAssertEqual(result.skipped.count,1)
        XCTAssertTrue(result.wouldRemove.isEmpty)
    }
}

final class LocalizationCoverageTests: XCTestCase {
    /// Every L("…") key used by the UI must have a Persian translation (run from a source checkout).
    func testAllKeysTranslated() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fa = try String(contentsOf: root.appendingPathComponent("Sources/MacThermalMonitor/Resources/fa.lproj/Localizable.strings"), encoding: .utf8)
        let src = root.appendingPathComponent("Sources/MacThermalMonitor")
        let re = try NSRegularExpression(pattern: #"\bL\("((?:[^"\\]|\\.)*)""#)
        var missing: [String] = []
        for case let u as URL in FileManager.default.enumerator(at: src, includingPropertiesForKeys: nil)! where u.pathExtension == "swift" {
            let s = try String(contentsOf: u, encoding: .utf8)
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                let key = String(s[Range(m.range(at: 1), in: s)!])
                if !fa.contains("\"\(key)\" =") { missing.append(key) }
            }
        }
        XCTAssertTrue(missing.isEmpty, "Missing Persian translations: \(missing)")
    }
}
