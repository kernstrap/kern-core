import XCTest
import GRDB
@testable import WhoopStore

// LOCAL PATCH (Kern): deleting a stretch of time keeps everything outside it.
final class KernPeriodDeleteTests: XCTestCase {
    private func makeDB() throws -> DatabaseQueue {
        let dbq = try DatabaseQueue()
        try WhoopStore.makeMigrator().migrate(dbq)
        return dbq
    }

    func testDeletesOnlyTheWindowAndKeepsTheNextNight() throws {
        let dbq = try makeDB()
        let from = 1_000_000, to = 1_100_000
        try dbq.write { db in
            for ts in [from - 1, from, to - 1, to] {
                try db.execute(sql: "INSERT INTO hrSample (deviceId, ts, bpm) VALUES ('my-whoop', ?, 60)", arguments: [ts])
            }
            // A fake night inside the window and the real night that starts after it.
            try db.execute(sql: "INSERT INTO sleepSession (deviceId, startTs, endTs) VALUES ('my-whoop-noop', ?, ?)",
                           arguments: [from + 100, from + 40_000])
            try db.execute(sql: "INSERT INTO sleepSession (deviceId, startTs, endTs) VALUES ('my-whoop-noop', ?, ?)",
                           arguments: [to + 3_600, to + 30_000])
            for day in ["2026-12-06", "2026-12-07", "2026-12-09", "2026-12-10"] {
                try db.execute(sql: "INSERT INTO dailyMetric (deviceId, day) VALUES ('my-whoop-noop', ?)", arguments: [day])
            }
            // Another device's row in the window stays.
            try db.execute(sql: "INSERT INTO hrSample (deviceId, ts, bpm) VALUES ('apple-health', ?, 70)", arguments: [from + 5])
        }

        let removed = try DeviceRegistryStore(dbQueue: dbq).deletePeriod(
            deviceIds: ["my-whoop", "my-whoop-noop"], from: from, to: to, fromDay: "2026-12-07", toDay: "2026-12-09")

        try dbq.read { db in
            XCTAssertEqual(try Int.fetchAll(db, sql: "SELECT ts FROM hrSample WHERE deviceId = 'my-whoop' ORDER BY ts"),
                           [from - 1, to])
            XCTAssertEqual(try Int.fetchAll(db, sql: "SELECT startTs FROM sleepSession"), [to + 3_600])
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT day FROM dailyMetric ORDER BY day"), ["2026-12-06", "2026-12-10"])
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM hrSample WHERE deviceId = 'apple-health'"), 1)
        }
        XCTAssertEqual(removed, 2 + 1 + 2)
    }

    func testEveryListedTableAndColumnExists() throws {
        let dbq = try makeDB()
        try dbq.read { db in
            for (table, column) in DeviceRegistryStore.periodInstantTables {
                let cols = try db.columns(in: table).map(\.name)
                XCTAssertTrue(cols.contains(column), "\(table).\(column)")
                XCTAssertTrue(cols.contains("deviceId"), table)
            }
            for table in DeviceRegistryStore.periodDayTables {
                XCTAssertTrue(try db.columns(in: table).map(\.name).contains("day"), table)
            }
        }
    }

    func testEmptyWindowDeletesNothing() throws {
        let dbq = try makeDB()
        XCTAssertEqual(try DeviceRegistryStore(dbQueue: dbq).deletePeriod(
            deviceIds: ["my-whoop"], from: 10, to: 10, fromDay: "2026-12-07", toDay: "2026-12-07"), 0)
    }
}
