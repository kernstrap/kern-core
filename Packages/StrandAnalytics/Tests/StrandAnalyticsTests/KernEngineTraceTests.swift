import XCTest
import SQLite3
import Foundation
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH 175: the dashboard's Engine trace. Runs the recent nights through the phone's own night chain
/// (`AnalyticsEngine.kernNightChain`) and records the main night after every step (`stepSink`), the detector's
/// gate lines, the final stages and five-minute lanes of what went in (heart rate, motion, step ticks, band
/// state, phone use, alarms). Also each day's steps as the counter splits them. Writes JSON to
/// `KERN_TRACE_OUT`. Nothing here runs on the phone.
final class KernEngineTraceTests: XCTestCase {
    private struct Streams {
        var hr: [HRSample] = [], rr: [RRInterval] = [], resp: [RespSample] = [], grav: [GravitySample] = []
        var steps: [StepSample] = [], strapEvents: [WhoopEvent] = [], phone: [(ts: Int, kind: String)] = []
        var band: [(ts: Int, state: Int)] = []
    }

    func testTrace() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["KERN_TRACE_DB"], let out = env["KERN_TRACE_OUT"] else { throw XCTSkip("no database") }
        let tz = Int(env["KERN_TRACE_TZ"] ?? "") ?? 3_600
        let dayCount = Int(env["KERN_TRACE_DAYS"] ?? "") ?? 14
        let ticksPerStep = Double(env["KERN_TRACE_TICKS_PER_STEP"] ?? "") ?? 1.1
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        func rows(_ sql: String, _ each: (OpaquePointer) -> Void) {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return XCTFail(sql) }
            defer { sqlite3_finalize(st) }
            while sqlite3_step(st) == SQLITE_ROW { each(st) }
        }
        func i(_ s: OpaquePointer, _ c: Int32) -> Int { Int(sqlite3_column_int64(s, c)) }
        func text(_ s: OpaquePointer, _ c: Int32) -> String { String(cString: sqlite3_column_text(s, c)) }

        var learnedOn = false
        if let p = env["KERN_LEARNED"], let d = try? Data(contentsOf: URL(fileURLWithPath: p)),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let params = obj["params"] as? [String: Double] {
            KernLearned.apply(params)
            learnedOn = KernSleepEdges.model != nil
        }
        defer { KernLearned.apply([:]) }

        // Only the stretch the trace needs, plus the chain's own lookback.
        var newest = 0
        rows("SELECT MAX(ts) FROM hrSample WHERE deviceId = 'my-whoop'") { newest = i($0, 0) }
        guard newest > 0 else { return XCTFail("no heart rate rows") }
        let lastDay = (newest + tz) / 86_400 * 86_400 - tz
        let days = (0..<dayCount).map { lastDay - 86_400 * (dayCount - 1 - $0) }
        let lo = days[0] - StreamReadCap.lookbackSeconds - 4 * 3_600, hi = newest
        var all = Streams()
        let strap = "deviceId = 'my-whoop' AND ts >= \(lo) AND ts <= \(hi)"
        rows("SELECT ts, bpm FROM hrSample WHERE \(strap) ORDER BY ts") { all.hr.append(HRSample(ts: i($0, 0), bpm: i($0, 1))) }
        rows("SELECT ts, rrMs FROM rrInterval WHERE \(strap) ORDER BY ts") { all.rr.append(RRInterval(ts: i($0, 0), rrMs: i($0, 1))) }
        rows("SELECT ts, raw FROM respSample WHERE \(strap) ORDER BY ts") { all.resp.append(RespSample(ts: i($0, 0), raw: i($0, 1))) }
        rows("SELECT ts, x, y, z, dynAccel FROM gravitySample WHERE \(strap) ORDER BY ts") {
            let dyn: Double? = sqlite3_column_type($0, 4) == SQLITE_NULL ? nil : sqlite3_column_double($0, 4)
            all.grav.append(GravitySample(ts: i($0, 0), x: sqlite3_column_double($0, 1), y: sqlite3_column_double($0, 2),
                                          z: sqlite3_column_double($0, 3), dynAccel: dyn))
        }
        rows("SELECT ts, counter, activityClass FROM stepSample WHERE \(strap) ORDER BY ts") {
            all.steps.append(StepSample(ts: i($0, 0), counter: i($0, 1),
                                        activityClass: sqlite3_column_type($0, 2) == SQLITE_NULL ? nil : i($0, 2)))
        }
        rows("SELECT ts, kind FROM event WHERE \(strap) AND (kind LIKE 'WRIST_%' OR kind LIKE 'STRAP_DRIVEN_ALARM_EXECUTED%' OR kind LIKE 'DOUBLE_TAP%') ORDER BY ts") {
            all.strapEvents.append(WhoopEvent(ts: i($0, 0), kind: text($0, 1), payload: [:]))
        }
        rows("SELECT ts, kind FROM event WHERE deviceId = '\(PhoneUse.deviceId)' AND ts >= \(lo) AND ts <= \(hi) ORDER BY ts") {
            all.phone.append((i($0, 0), text($0, 1)))
        }
        rows("SELECT ts, state FROM sleepStateSample WHERE \(strap) ORDER BY ts") { all.band.append((i($0, 0), i($0, 1))) }

        func slice<T>(_ a: [T], _ ts: (T) -> Int, _ lo: Int, _ hi: Int) -> [T] {
            var l = 0, h = a.count
            while l < h { let m = (l + h) / 2; if ts(a[m]) < lo { l = m + 1 } else { h = m } }
            var r = l
            while r < a.count, ts(a[r]) <= hi { r += 1 }
            return Array(a[l..<r])
        }
        func dayString(_ dayStart: Int) -> String {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(secondsFromGMT: tz)
            return f.string(from: Date(timeIntervalSince1970: TimeInterval(dayStart)))
        }
        func pairs(_ sessions: [SleepSession]) -> [[Int]] { sessions.map { [$0.start, $0.end] } }

        var nights: [[String: Any]] = []
        for dayStart in days {
            let from = dayStart - StreamReadCap.lookbackSeconds
            let to = min(dayStart + 86_400, newest)
            let hr = slice(all.hr, { $0.ts }, from, to)
            guard hr.count >= 600 else { continue }
            let events = slice(all.strapEvents, { $0.ts }, from, to)
            let fired = events.filter { $0.kind.hasPrefix("STRAP_DRIVEN_ALARM_EXECUTED") }.map(\.ts)
            let taps = events.filter { $0.kind.hasPrefix("DOUBLE_TAP") }.map(\.ts)
            let phoneEvents = slice(all.phone, { $0.ts }, from - 3 * 3_600, to)
            let unlocked = PhoneUse.unlockedIntervals(phoneEvents)
            let witnessed = PhoneUse.witnessedIntervals(phoneEvents, now: newest)
            let dismissed = KernWakeEvidence.alarmDismissals(alarmFired: fired, doubleTaps: taps)
            var gates: [String] = []
            var stepsSeen: [(String, [SleepSession])] = []
            let chain = AnalyticsEngine.kernNightChain(
                hr: hr, rr: slice(all.rr, { $0.ts }, from, to), resp: slice(all.resp, { $0.ts }, from, to),
                gravity: slice(all.grav, { $0.ts }, from, to), steps: slice(all.steps, { $0.ts }, from, to),
                tzOffsetSeconds: tz,
                wristOff: AnalyticsEngine.offWristIntervals(events: events, windowEnd: to, hr: hr),
                alarmFired: fired, phoneUnlocked: unlocked, phoneWitnessed: witnessed, alarmDismissed: dismissed,
                bandSleepState: slice(all.band, { $0.ts }, from, to), useSleepStagerV2: false,
                useMotionAwareWake: false, traceSink: { gates.append($0) },
                stepSink: { stepsSeen.append(($0, $1)) }, method: .v3)
            // The day's main night as the app picks it: sessions ending that day, split pieces joined.
            let mine = chain.kept.filter { $0.end >= dayStart && $0.end < dayStart + 86_400 }
            let group = (SleepStageTotals.mainNightGroupIndices(
                mine.map { SleepStageTotals.NightBlock(start: $0.start, end: $0.end) }, offsetSec: tz) ?? []).map { mine[$0] }
            guard let start = group.map(\.start).min(), let end = group.map(\.end).max(), end - start >= 3 * 3_600 else { continue }
            // Each step's sessions that touch the night's neighbourhood, so a piece a later step removed still shows.
            let near = (start - 4 * 3_600, end + 3 * 3_600)
            let steps: [[String: Any]] = stepsSeen.map { key, sessions in
                ["key": key, "sessions": pairs(sessions.filter { $0.end > near.0 && $0.start < near.1 })]
            }
            let stages = group.flatMap(\.stages).map { [$0.stage, $0.start, $0.end] as [Any] }
            // Five-minute lanes from 4 h before to 3 h after: mean bpm, mean dynAccel (mg), gated step ticks,
            // the band's most common state.
            let laneFrom = (near.0 / 300) * 300, laneTo = near.1
            let n = (laneTo - laneFrom) / 300 + 1
            var bpm = [Double](repeating: 0, count: n), bpmN = [Int](repeating: 0, count: n)
            var dyn = [Double](repeating: 0, count: n), dynN = [Int](repeating: 0, count: n)
            var ticks = [Int](repeating: 0, count: n)
            var band = [[Int: Int]](repeating: [:], count: n)
            for s in slice(all.hr, { $0.ts }, laneFrom, laneTo) { let k = (s.ts - laneFrom) / 300; bpm[k] += Double(s.bpm); bpmN[k] += 1 }
            for g in slice(all.grav, { $0.ts }, laneFrom, laneTo) {
                guard let d = g.dynAccel else { continue }
                let k = (g.ts - laneFrom) / 300; dyn[k] += d; dynN[k] += 1
            }
            for inc in StepsCounter.acceptedIncrements(slice(all.steps, { $0.ts }, laneFrom - 60, laneTo)) where inc.ts >= laneFrom {
                ticks[(inc.ts - laneFrom) / 300] += inc.ticks
            }
            for b in slice(all.band, { $0.ts }, laneFrom, laneTo) { band[(b.ts - laneFrom) / 300][b.state, default: 0] += 1 }
            func around<T>(_ list: [T], _ ts: (T) -> Int) -> [T] { list.filter { ts($0) >= near.0 && ts($0) <= near.1 } }
            nights.append([
                "day": dayString(dayStart), "start": start, "end": end,
                "pieces": pairs(group), "steps": steps,
                "gates": gates.filter { line in
                    // Gate lines carry the run's times; keep those in the neighbourhood.
                    let nums = line.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { $0 > 1_000_000_000 }
                    return nums.contains { $0 > near.0 && $0 < near.1 }
                },
                "stages": stages,
                "lanes": [
                    "from": laneFrom, "step": 300,
                    "bpm": (0..<n).map { bpmN[$0] > 0 ? (bpm[$0] / Double(bpmN[$0])).rounded() : -1 },
                    "motionMg": (0..<n).map { dynN[$0] > 0 ? (dyn[$0] / Double(dynN[$0]) * 10_000).rounded() / 10 : -1 },
                    "ticks": ticks,
                    "band": band.map { $0.max { $0.value < $1.value }?.key ?? -1 },
                ] as [String: Any],
                "phoneUnlocked": around(unlocked, { $0.end }).map { [$0.start, $0.end] },
                "phoneSeen": around(witnessed, { $0.end }).map { [$0.start, $0.end] },
                "alarmFired": around(fired, { $0 }), "alarmDismissed": around(dismissed, { $0 }),
            ])
        }

        // Each local day's steps as the counter splits them (LOCAL PATCH 132, 174).
        var stepDays: [[String: Any]] = []
        for dayStart in days {
            let samples = slice(all.steps, { $0.ts }, dayStart - 60, min(dayStart + 86_400, newest))
            let gated = StepsCounter.acceptedIncrements(samples).filter { $0.ts >= dayStart && $0.ts < dayStart + 86_400 }
            var filter = StepsCounter.BoutFilter()
            var kept: [StepsCounter.Increment] = []
            for inc in gated { kept += filter.add(inc) }
            kept += filter.finish()
            let keptTicks = kept.reduce(0) { $0 + $1.ticks }
            var raw = 0
            if samples.count > 1 {
                for k in 1..<samples.count where samples[k].ts >= dayStart && samples[k].ts < dayStart + 86_400 {
                    raw += (samples[k].counter - samples[k - 1].counter) & 0xFFFF
                }
            }
            stepDays.append(["day": dayString(dayStart), "rawTicks": raw,
                             "gatedTicks": gated.reduce(0) { $0 + $1.ticks }, "boutTicks": keptTicks,
                             "droppedTicks": filter.dropped, "steps": Int((Double(keptTicks) / ticksPerStep).rounded())])
        }

        let body: [String: Any] = ["newest": newest, "tz": tz, "edgeModelOn": learnedOn,
                                   "ticksPerStep": ticksPerStep, "minBoutTicks": StepsCounter.minBoutTicks,
                                   "nights": nights, "stepDays": stepDays]
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        try data.write(to: URL(fileURLWithPath: out))
        print("TRACE \(nights.count) nights, \(stepDays.count) step days -> \(out)")
    }
}
