import XCTest
@testable import MTMCore

final class NetworkEvidenceTests: XCTestCase {
    func testJournalRestartAndClear() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { for suffix in ["","-wal","-shm"] { try? FileManager.default.removeItem(atPath:url.path+suffix) } }
        let date = Date()
        let journal = UsageJournal(url:url)
        for _ in 0..<2 { await journal.append([.init(name:"Example",down:12,up:4,interval:2)],at:date,retention:7) }
        let reopened = UsageJournal(url:url)
        let rows = await reopened.summary(since:date.addingTimeInterval(-60))
        XCTAssertEqual(rows.count,1)
        XCTAssertEqual(rows.first?.received,48)
        XCTAssertEqual(rows.first?.sent,16)
        XCTAssertEqual(rows.first?.peakDown,12)
        XCTAssertEqual(rows.first?.seconds,4)
        await reopened.clear()
        let empty = await journal.summary(since:.distantPast)
        XCTAssertTrue(empty.isEmpty)
    }
    func testPartialFileEvidenceRequiresGrowthAndIdentity() {
        func sample(_ size: Int64,_ inode: UInt64,_ t: Double) -> PartialDownload {
            .init(pid:42,path:"/tmp/example.part",bytes:size,identity:inode,device:1,observed:t)
        }
        let initial = sample(100,1,1)
        XCTAssertEqual(sample(500,1,3).growth(since:initial),200)
        XCTAssertNil(sample(500,2,3).growth(since:initial))
        XCTAssertNil(sample(90,1,3).growth(since:initial))
        XCTAssertNil(initial.growth(since:nil))
    }
}
