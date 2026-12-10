import XCTest
import SQLite3
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH: `SmartWake` against a real morning. Skipped unless `KERN_REPLAY_DB` names a copy of the
/// phone's database. For every alarm the strap fired, it asks the rule every 90 seconds of the half
/// hour before, with only the motion recorded up to that moment, and prints when it would have woken.
final class KernSmartWakeReplayTests: XCTestCase {
    func testReplay() throws {
        guard let path = ProcessInfo.processInfo.environment["KERN_REPLAY_DB"] else { throw XCTSkip("no database") }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return XCTFail("cannot open") }
        defer { sqlite3_close(db) }
        let tz = Int(ProcessInfo.processInfo.environment["KERN_REPLAY_TZ"] ?? "") ?? 3600

        func rows(_ sql: String, _ each: (OpaquePointer) -> Void) {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW { each(statement) }
        }
        func clock(_ ts: Int) -> String {
            let local = ts + tz
            return String(format: "%02d:%02d:%02d", (local / 3600) % 24, (local / 60) % 60, local % 60)
        }

        var alarms: [Int] = []
        rows("SELECT ts FROM event WHERE kind LIKE 'STRAP_DRIVEN_ALARM_EXECUTED%' ORDER BY ts") {
            alarms.append(Int(sqlite3_column_int64($0, 0)))
        }
        for alarm in alarms {
            var gravity: [GravitySample] = []
            rows("SELECT ts, x, y, z, dynAccel FROM gravitySample WHERE ts >= \(alarm - 110 * 60) AND ts < \(alarm) ORDER BY ts") {
                gravity.append(GravitySample(ts: Int(sqlite3_column_int64($0, 0)), x: sqlite3_column_double($0, 1),
                                             y: sqlite3_column_double($0, 2), z: sqlite3_column_double($0, 3),
                                             dynAccel: sqlite3_column_type($0, 4) == SQLITE_NULL ? nil : sqlite3_column_double($0, 4)))
            }
            var woke: Int?
            var now = alarm - SmartWake.windowMinutes * 60
            while now <= alarm, woke == nil {
                if SmartWake.shouldWake(gravity: gravity.filter { $0.ts < now }, now: now, alarm: alarm) { woke = now }
                now += 90
            }
            print("alarm \(clock(alarm)) samples \(gravity.count): " + (woke.map { "smart wake at \(clock($0)), \((alarm - $0) / 60) min early" } ?? "no movement, alarm at the set time"))
        }
    }
}
