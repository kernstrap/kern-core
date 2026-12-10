import XCTest
import SQLite3
import Foundation
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH: score the last days of a copy of the phone's database through `DaytimeStress`, in both
/// lenses, and print one `STRESS` line per day (calm / medium / high hours, masked hours, day mean, the hourly
/// mean heart rates). Run before and after a stress rule change to compare. Skipped unless
/// `KERN_REPLAY_DB` names a database.
final class KernStressCompareTests: XCTestCase {
    func testCompare() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["KERN_REPLAY_DB"] else { throw XCTSkip("no database") }
        let tz = Int(env["KERN_REPLAY_TZ"] ?? "") ?? 3_600
        let dayCount = Int(env["KERN_STRESS_DAYS"] ?? "") ?? 30
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        func rows(_ sql: String, _ each: (OpaquePointer) -> Void) {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return }
            defer { sqlite3_finalize(st) }
            while sqlite3_step(st) == SQLITE_ROW { each(st) }
        }
        func i(_ s: OpaquePointer, _ c: Int32) -> Int { Int(sqlite3_column_int64(s, c)) }
        var newest = 0
        rows("SELECT MAX(ts) FROM hrSample WHERE deviceId = 'my-whoop'") { newest = i($0, 0) }
        let todayStart = ((newest + tz) / 86_400) * 86_400 - tz
        let from = todayStart - (dayCount + 31) * 86_400
        var hr: [HRSample] = [], rr: [RRInterval] = [], grav: [GravitySample] = []
        rows("SELECT ts, bpm FROM hrSample WHERE deviceId = 'my-whoop' AND ts >= \(from) ORDER BY ts") {
            hr.append(HRSample(ts: i($0, 0), bpm: i($0, 1)))
        }
        rows("SELECT ts, rrMs FROM rrInterval WHERE deviceId = 'my-whoop' AND ts >= \(from) ORDER BY ts") {
            rr.append(RRInterval(ts: i($0, 0), rrMs: i($0, 1)))
        }
        rows("SELECT ts, x, y, z, dynAccel FROM gravitySample WHERE deviceId = 'my-whoop' AND ts >= \(from) ORDER BY ts") {
            let dyn: Double? = sqlite3_column_type($0, 4) == SQLITE_NULL ? nil : sqlite3_column_double($0, 4)
            grav.append(GravitySample(ts: i($0, 0), x: sqlite3_column_double($0, 1), y: sqlite3_column_double($0, 2),
                                      z: sqlite3_column_double($0, 3), dynAccel: dyn))
        }
        func slice<T>(_ a: [T], _ ts: (T) -> Int, _ lo: Int, _ hi: Int) -> [T] {
            var l = 0, h = a.count
            while l < h { let m = (l + h) / 2; if ts(a[m]) < lo { l = m + 1 } else { h = m } }
            var out: [T] = []
            var k = l
            while k < a.count, ts(a[k]) < hi { out.append(a[k]); k += 1 }
            return out
        }
        // One aggregate per day for the personal baseline, as the phone folds it.
        var aggregates: [Int: (hr: Double?, rmssd: Double?)] = [:]
        for d in 0..<(dayCount + 31) {
            let lo = from + d * 86_400
            aggregates[lo] = DaytimeStress.dayDaytimeAggregate(hr: slice(hr, { $0.ts }, lo, lo + 86_400),
                                                               rr: slice(rr, { $0.ts }, lo, lo + 86_400),
                                                               tzOffsetSeconds: tz)
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.timeZone = TimeZone(secondsFromGMT: tz)
        for d in stride(from: dayCount - 1, through: 0, by: -1) {
            let lo = todayStart - d * 86_400
            let hi = min(lo + 86_400, newest + 1)
            let dh = slice(hr, { $0.ts }, lo, hi)
            guard dh.count > 600 else { continue }
            let history = (1...30).compactMap { aggregates[lo - $0 * 86_400] }.reversed()
            let personal = DaytimeStress.scoringModeFromAggregates(Array(history))
            for (name, mode) in [("day", DaytimeStress.ScoringMode.dayRelative), ("personal", personal)] {
                let r = DaytimeStress.analyze(hr: dh, rr: slice(rr, { $0.ts }, lo, hi),
                                              gravity: slice(grav, { $0.ts }, lo, hi),
                                              tzOffsetSeconds: tz, mode: mode)
                let scored = r.hours.compactMap { $0.level }
                let calm = scored.filter { $0 < 1 }.count
                let high = scored.filter { $0 >= 2 }.count
                let mean = r.dayMean.map { String(format: "%.2f", $0) } ?? "-"
                let hours = r.hours.map { h -> String in
                    let bpm = h.meanHR.map { String(Int($0.rounded())) } ?? "--"
                    let lv = h.level.map { String(format: "%.1f", $0) } ?? (h.maskedForActivity ? "walk" : "-")
                    return "\(h.hour):\(bpm)/\(lv)"
                }.joined(separator: " ")
                print("STRESS \(fmt.string(from: Date(timeIntervalSince1970: TimeInterval(lo)))) \(name) "
                      + "calm=\(calm) med=\(scored.count - calm - high) high=\(high) masked=\(r.activityMaskedHours) "
                      + "mean=\(mean) | \(hours)")
            }
        }
    }
}
