import Foundation
import SQLite3

public struct UsageBucket: Sendable {
    public var name: String
    public var received: Double
    public var sent: Double
    public var seconds: Double
    public var peakDown: Double
    public var peakUp: Double
}

/// Minute bins for observed intervals. No rows are generated for monitoring gaps.
public actor UsageJournal {
    private var db: OpaquePointer?
    private var lastPrune = Date.distantPast
    public init(url: URL) {
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK {
            sqlite3_exec(db, "PRAGMA journal_mode=WAL; CREATE TABLE IF NOT EXISTS traffic(minute INTEGER, source TEXT, rx REAL, tx REAL, seconds REAL, peakDown REAL, peakUp REAL, PRIMARY KEY(minute,source)) WITHOUT ROWID", nil,nil,nil)
        }
    }
    deinit { sqlite3_close(db) }
    public func append(_ rows: [UsageBucket], at date: Date, retention: Int) {
        guard let db, !rows.isEmpty else { return }
        let minute = Int64(date.timeIntervalSince1970 / 60)
        var stmt: OpaquePointer?
        let query = "INSERT INTO traffic VALUES(?,?,?,?,?,?,?) ON CONFLICT(minute,source) DO UPDATE SET rx=rx+excluded.rx,tx=tx+excluded.tx,seconds=seconds+excluded.seconds,peakDown=max(peakDown,excluded.peakDown),peakUp=max(peakUp,excluded.peakUp)"
        guard sqlite3_prepare_v2(db, query,-1,&stmt,nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_exec(db,"BEGIN",nil,nil,nil) == SQLITE_OK else { return }
        for row in rows {
            sqlite3_bind_int64(stmt,1,minute)
            sqlite3_bind_text(stmt,2,row.name,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
            for (index,value) in [row.received,row.sent,row.seconds,row.peakDown,row.peakUp].enumerated() {
                sqlite3_bind_double(stmt,Int32(index + 3),value)
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else { sqlite3_exec(db,"ROLLBACK",nil,nil,nil); return }
            sqlite3_reset(stmt)
        }
        sqlite3_exec(db,"COMMIT",nil,nil,nil)
        if date.timeIntervalSince(lastPrune) >= 3600 {
            sqlite3_exec(db,"DELETE FROM traffic WHERE minute < \(minute - Int64(max(1,min(30,retention)) * 1440))",nil,nil,nil)
            lastPrune = date
        }
    }
    public func clear() { sqlite3_exec(db,"DELETE FROM traffic",nil,nil,nil) }
    public func summary(since start: Date) -> [UsageBucket] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,"SELECT source,sum(rx),sum(tx),sum(seconds),max(peakDown),max(peakUp) FROM traffic WHERE minute>=? GROUP BY source ORDER BY sum(rx)+sum(tx) DESC",-1,&stmt,nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt,1,Int64(start.timeIntervalSince1970/60))
        var rows: [UsageBucket] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(UsageBucket(name: String(cString: sqlite3_column_text(stmt,0)),received:sqlite3_column_double(stmt,1),sent:sqlite3_column_double(stmt,2),seconds:sqlite3_column_double(stmt,3),peakDown:sqlite3_column_double(stmt,4),peakUp:sqlite3_column_double(stmt,5)))
        }
        return rows
    }
}

extension UsageBucket {
    public init(name: String, down: Double, up: Double, interval: Double) {
        self.init(name: name, received: down * interval, sent: up * interval, seconds: interval, peakDown: down, peakUp: up)
    }
}
