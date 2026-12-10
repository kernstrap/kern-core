import XCTest
import SQLite3
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH 160 tests for `KernWakeSuggest`.
final class KernWakeSuggestTests: XCTestCase {
    private let start = 1_796_086_920   // 02:02

    /// Still at 6 mg, with `extra` minutes (offset from start, mg) and steps.
    private func night(minutes: Int, extra: [Int: Double], steps: [Int: Int] = [:]) -> ([GravitySample], [StepSample]) {
        var g: [GravitySample] = [], s: [StepSample] = [], counter = 0
        for m in 0..<minutes {
            for k in 0..<4 { g.append(GravitySample(ts: start + m * 60 + k * 15, x: 0, y: 0, z: 1, dynAccel: (extra[m] ?? 6) / 1000)) }
            counter += steps[m] ?? 0
            s.append(StepSample(ts: start + m * 60 + 30, counter: counter))
        }
        return (g, s)
    }

    func testAMovementThenRestlessUntilTheEndIsSuggested() {
        // 1 Dec: a jolt at 09:40 (458 min in), then 15 to 25 mg to 10:22 (500 min).
        var extra: [Int: Double] = [458: 229]
        for m in 459..<500 { extra[m] = 15 + Double(m % 3) * 5 }
        let (g, s) = night(minutes: 500, extra: extra, steps: [458: 34])
        let got = KernWakeSuggest.suggest(start: start, end: start + 500 * 60, gravity: g, steps: s, phoneUnlocks: [start + 468 * 60])
        XCTAssertEqual(got?.ts, start + 458 * 60)
        XCTAssertEqual(got?.reason, .moving)
    }

    func testTurningOverAndSleepingOnIsNotSuggested() {
        let (g, s) = night(minutes: 500, extra: [440: 200])
        XCTAssertNil(KernWakeSuggest.suggest(start: start, end: start + 500 * 60, gravity: g, steps: s, phoneUnlocks: []))
    }

    func testThePhoneIsSuggestedWhenNothingMovedEarlier() {
        var extra: [Int: Double] = [:]
        for m in 470..<500 { extra[m] = 12 }
        let (g, s) = night(minutes: 500, extra: extra)
        let got = KernWakeSuggest.suggest(start: start, end: start + 500 * 60, gravity: g, steps: s, phoneUnlocks: [start + 470 * 60])
        XCTAssertEqual(got?.ts, start + 470 * 60)
        XCTAssertEqual(got?.reason, .phone)
    }

    /// Prints the suggestion for every stored night of a backup (`KERN_SUGGEST_DB`), for a look by eye.
    func testOnABackup() throws {
        guard let path = ProcessInfo.processInfo.environment["KERN_SUGGEST_DB"] else { throw XCTSkip("no database") }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        func rows(_ sql: String, _ each: (OpaquePointer) -> Void) {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return }
            defer { sqlite3_finalize(st) }
            while sqlite3_step(st) == SQLITE_ROW { each(st) }
        }
        var nights: [(Int, Int)] = []
        rows("SELECT COALESCE(startTsAdjusted, startTs), endTs FROM sleepSession WHERE deviceId = 'my-whoop-noop' AND endTs - startTs >= 10800 ORDER BY startTs") {
            nights.append((Int(sqlite3_column_int64($0, 0)), Int(sqlite3_column_int64($0, 1))))
        }
        for (s, e) in nights {
            var g: [GravitySample] = [], st: [StepSample] = [], unlocks: [Int] = []
            rows("SELECT ts, dynAccel FROM gravitySample WHERE deviceId = 'my-whoop' AND ts BETWEEN \(s) AND \(e) ORDER BY ts") {
                g.append(GravitySample(ts: Int(sqlite3_column_int64($0, 0)), x: 0, y: 0, z: 1, dynAccel: sqlite3_column_double($0, 1)))
            }
            rows("SELECT ts, counter FROM stepSample WHERE deviceId = 'my-whoop' AND ts BETWEEN \(e - 8_000) AND \(e) ORDER BY ts") {
                st.append(StepSample(ts: Int(sqlite3_column_int64($0, 0)), counter: Int(sqlite3_column_int64($0, 1))))
            }
            rows("SELECT ts FROM event WHERE deviceId = 'kern-phone' AND kind = 'KERN_PHONE_UNLOCKED' AND ts BETWEEN \(s) AND \(e)") {
                unlocks.append(Int(sqlite3_column_int64($0, 0)))
            }
            let got = KernWakeSuggest.suggest(start: s, end: e, gravity: g, steps: st, phoneUnlocks: unlocks)
            let f = DateFormatter(); f.dateFormat = "dd.MM HH:mm"
            print("SUGGEST night \(f.string(from: Date(timeIntervalSince1970: TimeInterval(s)))) → \(f.string(from: Date(timeIntervalSince1970: TimeInterval(e)))): "
                  + (got.map { "woke \(f.string(from: Date(timeIntervalSince1970: TimeInterval($0.ts)))) (\($0.reason.rawValue))" } ?? "none"))
        }
    }
}
