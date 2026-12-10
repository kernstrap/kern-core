import XCTest
import SQLite3
import WhoopProtocol
@testable import StrandAnalytics

/// Skipped unless `KERN_LEARN_DB` names a copy of the phone's database.
///
/// Lessons are the nights the wearer corrected by hand: their start and end are taken as what happened.
/// The start and end rules are replayed over the raw data with each candidate set of thresholds, and the
/// set with the smallest total miss on the lessons wins, provided it beats the defaults by five minutes
/// and moves no uncorrected night older than a day and a half by more than ten. With no lessons the
/// thresholds stay at their defaults.
///
/// The REM cap comes from `KERN_LEARN_WATCH`: one JSON object per line, a night as another device
/// recorded it in Apple Health (`remMin`, `deepMin`, `coreMin`). It is the 80th percentile of REM's share
/// of sleep over those nights, so a night has to be unusual for this wearer before it is held back.
final class KernLearnTests: XCTestCase {
    private struct Stored { let start: Int; let end: Int; let edited: Bool }
    private struct Candidate { let headQuiet: Double; let pulseDrop: Double; let tailQuiet: Double }

    func testLearn() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["KERN_LEARN_DB"], let out = env["KERN_LEARN_OUT"] else { throw XCTSkip("no database") }
        var db: OpaquePointer?
        // Read-write: the backup is in WAL mode without its side files, which a read-only open refuses. The
        // file is the job's own scratch copy.
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        let tz = Int(env["KERN_LEARN_TZ"] ?? "") ?? 3600

        func rows(_ sql: String, _ each: (OpaquePointer) -> Void) {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW { each(statement) }
        }
        var hr: [HRSample] = [], rr: [RRInterval] = [], resp: [RespSample] = [], grav: [GravitySample] = []
        var alarms: [Int] = [], stored: [Stored] = []
        rows("SELECT ts, bpm FROM hrSample ORDER BY ts") {
            hr.append(HRSample(ts: Int(sqlite3_column_int64($0, 0)), bpm: Int(sqlite3_column_int64($0, 1))))
        }
        rows("SELECT ts, rrMs FROM rrInterval ORDER BY ts") {
            rr.append(RRInterval(ts: Int(sqlite3_column_int64($0, 0)), rrMs: Int(sqlite3_column_int64($0, 1))))
        }
        rows("SELECT ts, raw FROM respSample ORDER BY ts") {
            resp.append(RespSample(ts: Int(sqlite3_column_int64($0, 0)), raw: Int(sqlite3_column_int64($0, 1))))
        }
        rows("SELECT ts, x, y, z, dynAccel FROM gravitySample ORDER BY ts") {
            let dyn: Double? = sqlite3_column_type($0, 4) == SQLITE_NULL ? nil : sqlite3_column_double($0, 4)
            grav.append(GravitySample(ts: Int(sqlite3_column_int64($0, 0)), x: sqlite3_column_double($0, 1),
                                      y: sqlite3_column_double($0, 2), z: sqlite3_column_double($0, 3), dynAccel: dyn))
        }
        rows("SELECT ts FROM event WHERE kind LIKE 'STRAP_DRIVEN_ALARM_EXECUTED%' ORDER BY ts") {
            alarms.append(Int(sqlite3_column_int64($0, 0)))
        }
        rows("SELECT COALESCE(startTsAdjusted, startTs), endTs, userEdited FROM sleepSession "
             + "WHERE deviceId = 'my-whoop-noop' AND endTs - startTs >= 10800 ORDER BY startTs") {
            stored.append(Stored(start: Int(sqlite3_column_int64($0, 0)), end: Int(sqlite3_column_int64($0, 1)),
                                 edited: sqlite3_column_int64($0, 2) != 0))
        }
        // An unreadable database must fail the run, not publish defaults as if they had been learned.
        guard !hr.isEmpty, !grav.isEmpty else { return XCTFail("the database has no heart rate or motion rows") }
        let newest = hr.last?.ts ?? 0

        // Detection does not read the thresholds being fitted, so it runs once.
        KernLearned.apply([:])
        let detected = SleepStager.detectSleep(hr: hr, rr: rr, resp: resp, gravity: grav,
                                               tzOffsetSeconds: tz, method: .v2)
            .filter { $0.end - $0.start >= 10_800 }

        func shaped(_ session: SleepSession, _ candidate: Candidate) -> (start: Int, end: Int) {
            QuietWakeHead.windowQuietFraction = candidate.headQuiet
            QuietWakeHead.dozePulseDrop = candidate.pulseDrop
            QuietWakeTail.windowQuietFraction = candidate.tailQuiet
            let tail = QuietWakeTail.trim(session, gravity: grav, alarmFired: alarms)
            let head = QuietWakeHead.trim(tail, gravity: grav, hr: hr)
            return (head.start, head.end)
        }
        func session(for night: Stored) -> SleepSession? {
            detected.max { a, b in
                min(a.end, night.end) - max(a.start, night.start) < min(b.end, night.end) - max(b.start, night.start)
            }.flatMap { min($0.end, night.end) - max($0.start, night.start) > 3_600 ? $0 : nil }
        }

        let standard = Candidate(headQuiet: KernLearned.headQuiet.fallback, pulseDrop: KernLearned.headPulseDrop.fallback,
                                 tailQuiet: KernLearned.tailQuiet.fallback)
        let lessons = stored.filter(\.edited).compactMap { night in session(for: night).map { (night, $0) } }
        let unreachable = stored.filter(\.edited).count - lessons.count
        // Nights the wearer has had a day and a half to correct and left alone.
        let settled = detected.filter { found in
            found.end < newest - 129_600 && !stored.contains { $0.edited && min($0.end, found.end) - max($0.start, found.start) > 3_600 }
        }
        let settledNow = settled.map { shaped($0, standard) }

        func miss(_ candidate: Candidate) -> Double {
            lessons.reduce(0.0) { total, lesson in
                let got = shaped(lesson.1, candidate)
                return total + Double(abs(got.start - lesson.0.start) + abs(got.end - lesson.0.end)) / 60
            }
        }
        func keepsSettled(_ candidate: Candidate) -> Bool {
            zip(settled, settledNow).allSatisfy { found, now in
                let got = shaped(found, candidate)
                return abs(got.start - now.start) <= 600 && abs(got.end - now.end) <= 600
            }
        }
        func distance(_ c: Candidate) -> Double {
            abs(c.headQuiet - standard.headQuiet) / 0.05 + abs(c.pulseDrop - standard.pulseDrop)
                + abs(c.tailQuiet - standard.tailQuiet) / 0.05
        }

        let standardMiss = miss(standard)
        var best = standard, bestMiss = standardMiss, tried = 0
        if !lessons.isEmpty {
            for headQuiet in [0.75, 0.80, 0.85, 0.90] {
                for pulseDrop in [3.0, 4.0, 5.0, 6.0, 8.0] {
                    for tailQuiet in [0.70, 0.75, 0.80, 0.85, 0.90] {
                        let candidate = Candidate(headQuiet: headQuiet, pulseDrop: pulseDrop, tailQuiet: tailQuiet)
                        tried += 1
                        let got = miss(candidate)
                        guard got < bestMiss - 0.01 || (abs(got - bestMiss) <= 0.01 && distance(candidate) < distance(best)),
                              keepsSettled(candidate) else { continue }
                        best = candidate
                        bestMiss = got
                    }
                }
            }
            if standardMiss - bestMiss < 5 { best = standard; bestMiss = standardMiss }
        }
        KernLearned.apply([:])

        // The REM cap, from the other device's nights.
        var shares: [Double] = [], deepShares: [Double] = []
        if let watch = env["KERN_LEARN_WATCH"], let text = try? String(contentsOfFile: watch, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let rem = object["remMin"] as? Double, let deep = object["deepMin"] as? Double,
                      let core = object["coreMin"] as? Double, rem > 0, rem + deep + core >= 180 else { continue }
                shares.append(rem / (rem + deep + core))
                deepShares.append(deep / (rem + deep + core))
            }
        }
        func percentile(_ values: [Double], _ p: Double) -> Double? {
            guard !values.isEmpty else { return nil }
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
        }
        var remCap = KernLearned.remCap.fallback
        if shares.count >= 14, let high = percentile(shares, 0.8) {
            remCap = min(KernLearned.remCap.range.upperBound, max(KernLearned.remCap.range.lowerBound, high))
        }

        func rounded(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
        let result: [String: Any] = [
            "version": 1,
            "generatedAt": Int(Date().timeIntervalSince1970),
            "params": [KernLearned.headQuiet.name: best.headQuiet, KernLearned.headPulseDrop.name: best.pulseDrop,
                       KernLearned.tailQuiet.name: best.tailQuiet, KernLearned.remCap.name: rounded(remCap)],
            "report": [
                "nightsInBackup": stored.count, "lessons": lessons.count, "lessonsWithoutDetection": unreachable,
                "settledNights": settled.count, "candidatesTried": tried,
                "missWithDefaultsMin": rounded(standardMiss), "missWithLearnedMin": rounded(bestMiss),
                "watchNights": shares.count,
                "watchRemShareMedian": percentile(shares, 0.5).map(rounded) as Any? ?? NSNull(),
                "watchRemShareP80": percentile(shares, 0.8).map(rounded) as Any? ?? NSNull(),
                "watchDeepShareMedian": percentile(deepShares, 0.5).map(rounded) as Any? ?? NSNull(),
            ] as [String: Any],
        ]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: out))
        print("LEARN " + (String(data: data, encoding: .utf8) ?? ""))
    }
}
