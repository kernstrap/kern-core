import XCTest
import SQLite3
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH: replays the sleep detection over a copy of the phone's database, to check a rule
/// against a real night. Skipped unless `KERN_REPLAY_DB` names the file. `KERN_REPLAY_TO` (unix
/// seconds) cuts the data off, to see what a pass at that moment would have stored.
final class KernNightReplayTests: XCTestCase {
    func testReplay() throws {
        guard let path = ProcessInfo.processInfo.environment["KERN_REPLAY_DB"] else { throw XCTSkip("no database") }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        let to = Int(ProcessInfo.processInfo.environment["KERN_REPLAY_TO"] ?? "") ?? Int.max
        let from = Int(ProcessInfo.processInfo.environment["KERN_REPLAY_FROM"] ?? "") ?? 0
        let tz = Int(ProcessInfo.processInfo.environment["KERN_REPLAY_TZ"] ?? "") ?? 3600

        func rows(_ sql: String, _ each: (OpaquePointer) -> Void) {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW { each(statement) }
        }
        let window = "ts >= \(from) AND ts < \(to == Int.max ? "9999999999" : String(to)) ORDER BY ts"
        var hr: [HRSample] = [], rr: [RRInterval] = [], resp: [RespSample] = [], grav: [GravitySample] = []
        var alarms: [Int] = []
        rows("SELECT ts, bpm FROM hrSample WHERE \(window)") {
            hr.append(HRSample(ts: Int(sqlite3_column_int64($0, 0)), bpm: Int(sqlite3_column_int64($0, 1))))
        }
        rows("SELECT ts, rrMs FROM rrInterval WHERE \(window)") {
            rr.append(RRInterval(ts: Int(sqlite3_column_int64($0, 0)), rrMs: Int(sqlite3_column_int64($0, 1))))
        }
        rows("SELECT ts, raw FROM respSample WHERE \(window)") {
            resp.append(RespSample(ts: Int(sqlite3_column_int64($0, 0)), raw: Int(sqlite3_column_int64($0, 1))))
        }
        rows("SELECT ts, x, y, z, dynAccel FROM gravitySample WHERE \(window)") {
            let dyn: Double? = sqlite3_column_type($0, 4) == SQLITE_NULL ? nil : sqlite3_column_double($0, 4)
            grav.append(GravitySample(ts: Int(sqlite3_column_int64($0, 0)), x: sqlite3_column_double($0, 1),
                                      y: sqlite3_column_double($0, 2), z: sqlite3_column_double($0, 3), dynAccel: dyn))
        }
        rows("SELECT ts FROM event WHERE kind LIKE 'STRAP_DRIVEN_ALARM_EXECUTED%' AND \(window)") {
            alarms.append(Int(sqlite3_column_int64($0, 0)))
        }
        func clock(_ ts: Int) -> String {
            let local = ts + tz
            return String(format: "%02d %02d:%02d", (local / 86_400) % 100, (local % 86_400) / 3_600, (local % 3_600) / 60)
        }
        print("REPLAY hr=\(hr.count) rr=\(rr.count) resp=\(resp.count) grav=\(grav.count) alarms=\(alarms.map(clock))")
        SleepStagerV2.remShareCap = Double(ProcessInfo.processInfo.environment["KERN_REM_CAP"] ?? "")
        for method in [SleepStager.Method.v1, .v2] {
            let detected = SleepStager.detectSleep(hr: hr, rr: rr, resp: resp, gravity: grav,
                                                   tzOffsetSeconds: tz, method: method)
            let kept = QuietWakeTail.droppingPostAlarmFragments(
                detected.map { QuietWakeTail.trim($0, gravity: grav, alarmFired: alarms) }, alarmFired: alarms)
            print("REPLAY \(method) kept \(kept.map { "\(clock($0.start))–\(clock($0.end))" })")
            for session in detected {
                let tail = QuietWakeTail.trim(session, gravity: grav, alarmFired: alarms)
                let head = QuietWakeHead.trim(tail, gravity: grav, hr: hr)
                let asleep = head.stages.filter { $0.stage != "wake" }.reduce(0) { $0 + $1.end - $1.start } / 60
                print("REPLAY \(method) detected \(clock(session.start))–\(clock(session.end))"
                    + " tail \(clock(tail.start))–\(clock(tail.end)) in bed \(clock(head.start))–\(clock(head.end)) asleep from \(clock(head.stages.first { $0.stage != "wake" }?.start ?? 0))"
                    + " asleep \(asleep) m shares \(["deep", "rem", "light", "wake"].map { name in "\(name) \(head.stages.filter { $0.stage == name }.reduce(0) { $0 + $1.end - $1.start } / 60)" }) longestREM \((head.stages.filter { $0.stage == "rem" }.map { $0.end - $0.start }.max() ?? 0) / 60) first=\(head.stages.prefix(8).map { "\($0.stage) \(clock($0.start))" })")
            }
        }
    }
}
