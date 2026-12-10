import XCTest
import SQLite3
import Foundation
import WhoopProtocol
@testable import StrandAnalytics

///
/// Three checks, printed as `REPLAY` lines:
///   • against the strap: each night's start and end next to the strap's own sleep/wake band state
///     (stored v18 state, independent of Kern's rules). More than 30 min apart is flagged.
///   • against disturbances: the same night with a phone lock missing, all phone events gone, a stray
///     unlock, a Bluetooth gap, the night still being offloaded, a stray alarm, or a later "now". Each
///     kind has the most it may move the night; more is flagged, and so is a night that disappears.
///   • against the last run (`KERN_REPLAY_BASE`): every night that moved more than 10 min since.
final class KernSleepReplayTests: XCTestCase {
    private struct Night: Codable { let day: String; let start: Int; let end: Int }
    private struct Streams {
        var hr: [HRSample] = [], rr: [RRInterval] = [], resp: [RespSample] = [], grav: [GravitySample] = []
        var steps: [StepSample] = [], strapEvents: [WhoopEvent] = [], phone: [(ts: Int, kind: String)] = []
        var band: [(ts: Int, state: Int)] = []
        var skin: [SkinTempSample] = []   // LOCAL PATCH: cold skin = off the wrist
    }

    func testReplay() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["KERN_REPLAY_DB"] else { throw XCTSkip("no database") }
        let tz = Int(env["KERN_REPLAY_TZ"] ?? "") ?? 3_600
        let variantsPerNight = Int(env["KERN_REPLAY_VARIANTS"] ?? "") ?? 120
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        func rows(_ sql: String, _ each: (OpaquePointer) -> Void) {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return }
            defer { sqlite3_finalize(st) }
            while sqlite3_step(st) == SQLITE_ROW { each(st) }
        }
        func i(_ s: OpaquePointer, _ c: Int32) -> Int { Int(sqlite3_column_int64(s, c)) }
        func text(_ s: OpaquePointer, _ c: Int32) -> String { String(cString: sqlite3_column_text(s, c)) }

        // LOCAL PATCH 159: replay with the learned values the phone would get (`KERN_LEARNED`, a learned.json),
        // so a model switched on is replayed and disturbed like any rule.
        if let p = env["KERN_LEARNED"], let d = try? Data(contentsOf: URL(fileURLWithPath: p)),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let params = obj["params"] as? [String: Double] {
            KernLearned.apply(params)
            print("REPLAY learned: edge model \(KernSleepEdges.model == nil ? "off" : "on")")
        }
        defer { KernLearned.apply([:]) }
        var all = Streams()
        let strap = "'my-whoop'"
        rows("SELECT ts, bpm FROM hrSample WHERE deviceId = \(strap) ORDER BY ts") { all.hr.append(HRSample(ts: i($0, 0), bpm: i($0, 1))) }
        rows("SELECT ts, rrMs FROM rrInterval WHERE deviceId = \(strap) ORDER BY ts") { all.rr.append(RRInterval(ts: i($0, 0), rrMs: i($0, 1))) }
        rows("SELECT ts, raw FROM respSample WHERE deviceId = \(strap) ORDER BY ts") { all.resp.append(RespSample(ts: i($0, 0), raw: i($0, 1))) }
        rows("SELECT ts, x, y, z, dynAccel FROM gravitySample WHERE deviceId = \(strap) ORDER BY ts") {
            let dyn: Double? = sqlite3_column_type($0, 4) == SQLITE_NULL ? nil : sqlite3_column_double($0, 4)
            all.grav.append(GravitySample(ts: i($0, 0), x: sqlite3_column_double($0, 1), y: sqlite3_column_double($0, 2),
                                          z: sqlite3_column_double($0, 3), dynAccel: dyn))
        }
        rows("SELECT ts, counter, activityClass FROM stepSample WHERE deviceId = \(strap) ORDER BY ts") {
            all.steps.append(StepSample(ts: i($0, 0), counter: i($0, 1),
                                        activityClass: sqlite3_column_type($0, 2) == SQLITE_NULL ? nil : i($0, 2)))
        }
        rows("SELECT ts, kind FROM event WHERE deviceId = \(strap) AND (kind LIKE 'WRIST_%' OR kind LIKE 'STRAP_DRIVEN_ALARM_EXECUTED%' OR kind LIKE 'DOUBLE_TAP%') ORDER BY ts") {
            all.strapEvents.append(WhoopEvent(ts: i($0, 0), kind: text($0, 1), payload: [:]))
        }
        rows("SELECT ts, kind FROM event WHERE deviceId = '\(PhoneUse.deviceId)' ORDER BY ts") { all.phone.append((i($0, 0), text($0, 1))) }
        rows("SELECT ts, state FROM sleepStateSample WHERE deviceId = \(strap) ORDER BY ts") { all.band.append((i($0, 0), i($0, 1))) }
        rows("SELECT ts, raw FROM skinTempSample WHERE deviceId = \(strap) ORDER BY ts") { all.skin.append(SkinTempSample(ts: i($0, 0), raw: i($0, 1))) }
        guard let firstTs = all.grav.first?.ts, let newest = all.hr.last?.ts else {
            return XCTFail("the database has no heart rate or motion rows")
        }

        // One day as the phone scores it: the night window [midnight - 30 h, next midnight or now].
        func slice<T>(_ a: [T], _ ts: (T) -> Int, _ lo: Int, _ hi: Int) -> [T] {
            var l = 0, h = a.count
            while l < h { let m = (l + h) / 2; if ts(a[m]) < lo { l = m + 1 } else { h = m } }
            var r = l
            while r < a.count, ts(a[r]) <= hi { r += 1 }
            return Array(a[l..<r])
        }
        func main(_ s: Streams, dayStart: Int, now: Int, tz: Int = tz) -> (start: Int, end: Int)? {
            let from = dayStart - StreamReadCap.lookbackSeconds
            let to = min(dayStart + 86_400, now)
            let hr = slice(s.hr, { $0.ts }, from, to)
            guard hr.count >= 600 else { return nil }
            let events = slice(s.strapEvents, { $0.ts }, from, to)
            let chain = AnalyticsEngine.kernNightChain(
                hr: hr, rr: slice(s.rr, { $0.ts }, from, to), resp: slice(s.resp, { $0.ts }, from, to),
                gravity: slice(s.grav, { $0.ts }, from, to), steps: slice(s.steps, { $0.ts }, from, to),
                tzOffsetSeconds: tz,
                wristOff: AnalyticsEngine.offWristIntervals(events: events, windowEnd: to, hr: hr)
                    + KernColdSkin.spans(slice(s.skin, { $0.ts }, from, to)),   // LOCAL PATCH: as analyzeDay
                alarmFired: events.filter { $0.kind.hasPrefix("STRAP_DRIVEN_ALARM_EXECUTED") }.map(\.ts),
                phoneUnlocked: PhoneUse.unlockedIntervals(slice(s.phone, { $0.ts }, from - 3 * 3_600, to)),
                phoneWitnessed: PhoneUse.witnessedIntervals(slice(s.phone, { $0.ts }, from - 3 * 3_600, to), now: now),
                alarmDismissed: KernWakeEvidence.alarmDismissals(
                    alarmFired: events.filter { $0.kind.hasPrefix("STRAP_DRIVEN_ALARM_EXECUTED") }.map(\.ts),
                    doubleTaps: events.filter { $0.kind.hasPrefix("DOUBLE_TAP") }.map(\.ts)),
                bandSleepState: slice(s.band, { $0.ts }, from, to), useSleepStagerV2: false,
                useMotionAwareWake: false, method: .v3)
            // The day's main night as the app picks it: sessions ending that day, split pieces joined.
            let mine = chain.kept.filter { $0.end >= dayStart && $0.end < dayStart + 86_400 }
            let group = (SleepStageTotals.mainNightGroupIndices(
                mine.map { SleepStageTotals.NightBlock(start: $0.start, end: $0.end) }, offsetSec: tz) ?? []).map { mine[$0] }
            guard let start = group.map(\.start).min(), let end = group.map(\.end).max(),
                  end - start >= 3 * 3_600 else { return nil }
            return (start, end)
        }
        func dayString(_ dayStart: Int) -> String {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(secondsFromGMT: tz)
            return f.string(from: Date(timeIntervalSince1970: TimeInterval(dayStart)))
        }

        // The strap's own night around one of Kern's: minutes the band calls still or asleep, wake runs of
        // up to 15 min bridged, the run that overlaps Kern's night most.
        func bandNight(_ start: Int, _ end: Int) -> (start: Int, end: Int)? {
            let b = slice(all.band, { $0.ts }, start - 4 * 3_600, end + 3 * 3_600)
            guard b.count > 600 else { return nil }
            var byMin: [Int: [Int]] = [:]
            for s in b { byMin[s.ts / 60, default: []].append(s.state) }
            let mins = byMin.keys.sorted()
            var runs: [(Int, Int)] = [], runStart: Int? = nil, last = 0
            for m in mins {
                let v = byMin[m]!; let sleepy = v.filter { $0 == 1 || $0 == 2 }.count * 2 > v.count
                if sleepy {
                    if let s = runStart, m - last > 15 { runs.append((s, last + 1)); runStart = m }
                    else if runStart == nil { runStart = m }
                    last = m
                }
            }
            if let s = runStart { runs.append((s, last + 1)) }
            let best = runs.max { a, c in
                max(0, min(a.1 * 60, end) - max(a.0 * 60, start)) < max(0, min(c.1 * 60, end) - max(c.0 * 60, start))
            }
            guard let best, best.1 - best.0 >= 120 else { return nil }
            return (best.0 * 60, best.1 * 60)
        }

        // Days with data, scored as past days.
        var nights: [Night] = []
        var dayStart = (firstTs + tz) / 86_400 * 86_400 - tz + 86_400 * 2
        var days: [Int] = []
        // Today too, scored up to the newest data as the phone does, so last night is in.
        while dayStart <= newest { days.append(dayStart); dayStart += 86_400 }
        let baseLock = NSLock()
        var baseByDay: [Int: (start: Int, end: Int)] = [:]
        DispatchQueue.concurrentPerform(iterations: days.count) { k in
            if let n = main(all, dayStart: days[k], now: newest) { baseLock.lock(); baseByDay[days[k]] = n; baseLock.unlock() }
        }
        for d in days { if let n = baseByDay[d] { nights.append(Night(day: dayString(d), start: n.start, end: n.end)) } }

        func hm(_ ts: Int) -> String {
            let f = DateFormatter(); f.dateFormat = "dd.MM HH:mm"; f.timeZone = TimeZone(secondsFromGMT: tz)
            return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
        }
        var flags: [String] = []
        let goldenSlack = 15 * 60
        // LOCAL PATCH 159: read from `KERN_LABELS`. An edge named in an entry's `replaySkip` is one the rules
        // cannot reach and is not checked.
        struct Label: Decodable { let day: String; let start: String?; let end: String?; let notBefore: String?
                                  let note: String; let replaySkip: [String]? }
        let golden: [Label] = env["KERN_LABELS"].flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
            .flatMap { try? JSONDecoder().decode([Label].self, from: $0) }
            .map { $0.map { l in Label(day: l.day, start: l.replaySkip?.contains("start") == true ? nil : l.start,
                                        end: l.replaySkip?.contains("end") == true ? nil : l.end,
                                        notBefore: l.notBefore, note: l.note, replaySkip: nil) } } ?? []
        if golden.isEmpty { print("REPLAY golden: no labels (KERN_LABELS unset or unreadable)") }
        func local(_ s: String) -> Int {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; f.timeZone = TimeZone(secondsFromGMT: tz)
            return Int(f.date(from: s)!.timeIntervalSince1970)
        }
        let byDay = Dictionary(nights.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        // Only days whose reported night lies inside the data (a backup taken at 01:20 has the day, not its night).
        for g in golden where days.contains(where: { dayString($0) == g.day })
            && (g.end ?? g.start ?? g.notBefore).map({ newest > local($0) + 3_600 }) == true {
            guard let n = byDay[g.day] else { flags.append("golden: \(g.day) has no night (\(g.note))"); continue }
            if let s = g.start, abs(n.start - local(s)) > goldenSlack {
                flags.append("golden: \(g.day) start \(hm(n.start)), said \(s.suffix(5)) (\(g.note))")
            }
            if let e = g.end, abs(n.end - local(e)) > goldenSlack {
                flags.append("golden: \(g.day) end \(hm(n.end)), said \(e.suffix(5)) (\(g.note))")
            }
            if let nb = g.notBefore, n.start < local(nb) {
                flags.append("golden: \(g.day) start \(hm(n.start)) before \(nb.suffix(5)) (\(g.note))")
            }
            print("REPLAY golden \(g.day) \(hm(n.start)) → \(hm(n.end)) (\(g.note))")
        }
        for n in nights {
            let line = "REPLAY night \(n.day) \(hm(n.start)) → \(hm(n.end))"
            if let b = bandNight(n.start, n.end) {
                let ds = (n.start - b.start) / 60, de = (n.end - b.end) / 60
                print(line + " strap \(hm(b.start)) → \(hm(b.end)) Δstart \(ds) Δend \(de) min")
                if abs(ds) > 30 { flags.append("strap: \(n.day) start \(hm(n.start)) vs strap \(hm(b.start)) (\(ds) min)") }
                // Wake is not checked against the strap: its "awake" state comes 30-90 min before alarms
                // the wearer confirmed woke them (28 Nov: alarm 11:12, strap state 10:00).
            } else { print(line + " strap -") }
        }

        // Disturbed copies. Each returns the streams, the "now" to score with, and how far start/end may move.
        enum Kind: String, CaseIterable {
            case missingLock, noPhone, strayUnlock, gap, offloading, strayAlarm, laterNow
            // Unusual nights: the real night rebuilt at another hour, longer, split, after a nap, past an
            // ignored alarm, or in summer time. Each knows where the night must land.
            case bedtime, lieIn, splitNight, nap, sleptThroughAlarm, summerTime
        }
        struct Variant {
            let kind: Kind; let streams: Streams; let now: Int; let maxStart: Int; let maxEnd: Int?; let note: String
            var expStart: Int? = nil, expEnd: Int? = nil, tz: Int? = nil
        }
        // Every stream rebuilt through one map from an old timestamp to its new ones (none drops it, two copy it).
        func remap(_ s: Streams, _ f: (Int) -> [Int]) -> Streams {
            var o = Streams()
            for x in s.hr { for t in f(x.ts) { o.hr.append(HRSample(ts: t, bpm: x.bpm)) } }
            for x in s.rr { for t in f(x.ts) { o.rr.append(RRInterval(ts: t, rrMs: x.rrMs)) } }
            for x in s.resp { for t in f(x.ts) { o.resp.append(RespSample(ts: t, raw: x.raw)) } }
            for x in s.grav { for t in f(x.ts) { o.grav.append(GravitySample(ts: t, x: x.x, y: x.y, z: x.z, dynAccel: x.dynAccel)) } }
            for x in s.steps { for t in f(x.ts) { o.steps.append(StepSample(ts: t, counter: x.counter, activityClass: x.activityClass)) } }
            for x in s.strapEvents { for t in f(x.ts) { o.strapEvents.append(WhoopEvent(ts: t, kind: x.kind, payload: [:])) } }
            for x in s.phone { for t in f(x.ts) { o.phone.append((t, x.kind)) } }
            for x in s.band { for t in f(x.ts) { o.band.append((t, x.state)) } }
            o.hr.sort { $0.ts < $1.ts }; o.rr.sort { $0.ts < $1.ts }; o.resp.sort { $0.ts < $1.ts }
            o.grav.sort { $0.ts < $1.ts }; o.steps.sort { $0.ts < $1.ts }; o.strapEvents.sort { $0.ts < $1.ts }
            o.phone.sort { $0.ts < $1.ts }; o.band.sort { $0.ts < $1.ts }
            return o
        }
        let seed = UInt64(env["KERN_REPLAY_SEED"] ?? "") ?? 2026
        // Only the day's own window is copied, so each run holds a day of data, not the database.
        func window(_ dayStart: Int) -> Streams {
            let lo = dayStart - StreamReadCap.lookbackSeconds - 3 * 3_600, hi = dayStart + 86_400
            var w = Streams()
            w.hr = slice(all.hr, { $0.ts }, lo, hi); w.rr = slice(all.rr, { $0.ts }, lo, hi)
            w.resp = slice(all.resp, { $0.ts }, lo, hi); w.grav = slice(all.grav, { $0.ts }, lo, hi)
            w.steps = slice(all.steps, { $0.ts }, lo, hi); w.strapEvents = slice(all.strapEvents, { $0.ts }, lo, hi)
            w.phone = slice(all.phone, { $0.ts }, lo, hi); w.band = slice(all.band, { $0.ts }, lo, hi)
            return w
        }
        func variant(_ kind: Kind, _ n: Night, _ dayStart: Int, _ all: Streams, _ rng: inout SplitMix) -> Variant? {
            var s = all
            let span = n.end - n.start
            switch kind {
            case .missingLock:
                let locks = all.phone.indices.filter { all.phone[$0].kind == PhoneUse.lockedKind
                    && all.phone[$0].ts > n.start - 3 * 3_600 && all.phone[$0].ts < n.end + 3_600 }
                guard let k = locks.randomElement(using: &rng) else { return nil }
                s.phone.remove(at: k)
                return Variant(kind: kind, streams: s, now: newest, maxStart: 15 * 60, maxEnd: 15 * 60, note: "lock \(hm(all.phone[k].ts)) gone")
            case .noPhone:
                s.phone = []
                return Variant(kind: kind, streams: s, now: newest, maxStart: 45 * 60, maxEnd: 45 * 60, note: "no phone events")
            case .strayUnlock:
                let t = n.start - 3_600 + Int.random(in: 0...(span + 2 * 3_600), using: &rng)
                s.phone.append((t, PhoneUse.unlockedKind)); s.phone.sort { $0.ts < $1.ts }
                return Variant(kind: kind, streams: s, now: newest, maxStart: 15 * 60, maxEnd: 15 * 60, note: "unlock \(hm(t)), no lock")
            case .gap:
                let len = Int.random(in: 10...45, using: &rng) * 60
                let a = n.start - 1_800 + Int.random(in: 0...(span + 3_600 - len), using: &rng), b = a + len
                s.hr.removeAll { $0.ts >= a && $0.ts < b }; s.rr.removeAll { $0.ts >= a && $0.ts < b }
                s.grav.removeAll { $0.ts >= a && $0.ts < b }; s.resp.removeAll { $0.ts >= a && $0.ts < b }
                s.band.removeAll { $0.ts >= a && $0.ts < b }; s.steps.removeAll { $0.ts >= a && $0.ts < b }
                return Variant(kind: kind, streams: s, now: newest, maxStart: len + 10 * 60, maxEnd: len + 10 * 60,
                               note: "no data \(hm(a))–\(hm(b))")
            case .offloading:
                let now = n.start + 3 * 3_600 + Int.random(in: 0...max(0, span - 3 * 3_600), using: &rng)
                guard now < dayStart + 86_400 else { return nil }
                return Variant(kind: kind, streams: s, now: now, maxStart: 5 * 60, maxEnd: nil, note: "data up to \(hm(now))")
            case .strayAlarm:
                let t = n.end - Int.random(in: 0...(3 * 3_600), using: &rng)
                s.strapEvents.append(WhoopEvent(ts: t, kind: "STRAP_DRIVEN_ALARM_EXECUTED(57)", payload: [:]))
                s.strapEvents.sort { $0.ts < $1.ts }
                return Variant(kind: kind, streams: s, now: newest, maxStart: 5 * 60, maxEnd: nil, note: "alarm \(hm(t))")
            case .bedtime:
                // The night alone (3 h before, 2 h after) moved to start at one of these local times.
                let targets = [21 * 60, 22 * 60 + 30, 30, 6 * 60, 9 * 60]
                let target = targets[Int.random(in: 0..<targets.count, using: &rng)]
                let local = ((n.start + tz) % 86_400 + 86_400) % 86_400 / 60
                var d = (target - local) * 60
                if d > 12 * 3_600 { d -= 86_400 } else if d < -12 * 3_600 { d += 86_400 }
                let lo = n.start - 3 * 3_600, hi = n.end + 2 * 3_600
                let out = remap(s) { $0 >= lo && $0 < hi ? [$0 + d] : [] }
                return Variant(kind: kind, streams: out, now: .max, maxStart: 15 * 60, maxEnd: 15 * 60,
                               note: "bedtime \(hm(n.start + d))", expStart: n.start + d, expEnd: n.end + d)
            case .lieIn:
                // Three more hours: the middle three hours of sleep played twice.
                let m = n.start + span / 3, l = 3 * 3_600
                guard span > 2 * l else { return nil }
                let out = remap(s) { $0 < m ? [$0] : ($0 < m + l ? [$0, $0 + l] : [$0 + l]) }
                return Variant(kind: kind, streams: out, now: .max, maxStart: 15 * 60, maxEnd: 20 * 60,
                               note: "3 h lie-in", expStart: n.start, expEnd: n.end + l)
            case .splitNight:
                // An hour awake in the middle: the hour before bed played again there.
                let m = n.start + span / 2, a = n.start - 75 * 60, l = 3_600
                let out = remap(s) { t in
                    t >= m ? [t + l] : (t >= a && t < a + l ? [t, t - a + m] : [t])
                }
                return Variant(kind: kind, streams: out, now: .max, maxStart: 15 * 60, maxEnd: 15 * 60,
                               note: "awake \(hm(m))–\(hm(m + l))", expStart: n.start, expEnd: n.end + l)
            case .nap:
                // A 90-minute nap ten hours before bed, taken from the night's own first deep hours.
                let c = n.start + 3_600, l = 90 * 60, napAt = n.start - 10 * 3_600
                let out = remap(s) { t in
                    t >= napAt && t < napAt + l ? [] : (t >= c && t < c + l ? [t, t - c + napAt] : [t])
                }
                return Variant(kind: kind, streams: out, now: .max, maxStart: 15 * 60, maxEnd: 15 * 60,
                               note: "nap \(hm(napAt))", expStart: n.start, expEnd: n.end)
            case .sleptThroughAlarm:
                let t = n.end - Int.random(in: 45...150, using: &rng) * 60
                s.strapEvents.append(WhoopEvent(ts: t, kind: "STRAP_DRIVEN_ALARM_EXECUTED(57)", payload: [:]))
                s.strapEvents.sort { $0.ts < $1.ts }
                return Variant(kind: kind, streams: s, now: newest, maxStart: 10 * 60, maxEnd: 15 * 60,
                               note: "alarm \(hm(t)) slept through")
            case .summerTime:
                // The same local clock an hour further from UTC.
                let out = remap(s) { [$0 - 3_600] }
                return Variant(kind: kind, streams: out, now: newest - 3_600, maxStart: 5 * 60, maxEnd: 5 * 60,
                               note: "UTC+\((tz + 3_600) / 3_600)", expStart: n.start - 3_600, expEnd: n.end - 3_600,
                               tz: tz + 3_600)
            case .laterNow:
                return Variant(kind: kind, streams: s, now: min(newest, n.end + Int.random(in: 1_800...(6 * 3_600), using: &rng)),
                               maxStart: 5 * 60, maxEnd: 5 * 60, note: "scored at a later time")
            }
        }
        var jobs: [(night: Night, dayStart: Int, kind: Kind, seed: UInt64)] = []
        let dayOf = Dictionary(uniqueKeysWithValues: days.map { (dayString($0), $0) })
        for n in nights {
            guard let ds = dayOf[n.day] else { continue }
            for v in 0..<variantsPerNight {
                jobs.append((n, ds, Kind.allCases[v % Kind.allCases.count], seed &+ UInt64(jobs.count) &* 7_919))
            }
        }
        var results = [String?](repeating: nil, count: jobs.count)
        var ran = [Bool](repeating: false, count: jobs.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: jobs.count) { k in
            let job = jobs[k], n = job.night
            var rng = SplitMix(seed: job.seed)
            guard let v = variant(job.kind, n, job.dayStart, window(job.dayStart), &rng) else { return }
            let vtz = v.tz ?? tz
            let expStart = v.expStart ?? n.start, expEnd = v.expEnd ?? n.end
            // Scored as the day the night should end on.
            let scoreDay = ((expEnd + vtz) / 86_400) * 86_400 - vtz
            let got = main(v.streams, dayStart: v.expEnd == nil && v.tz == nil ? job.dayStart : scoreDay, now: v.now, tz: vtz)
            var why: String? = nil
            if let got {
                let dS = abs(got.start - expStart), dE = abs(got.end - expEnd)
                if dS > v.maxStart { why = "start \(hm(expStart)) → \(hm(got.start))" }
                else if let m = v.maxEnd, dE > m { why = "end \(hm(expEnd)) → \(hm(got.end))" }
            } else if v.kind != .offloading { why = "night lost" }
            lock.lock(); ran[k] = true
            if let why { results[k] = "\(v.kind.rawValue): \(n.day) \(why) (\(v.note))" }
            lock.unlock()
        }
        var byKind: [String: (runs: Int, flagged: Int)] = [:]
        for (k, job) in jobs.enumerated() where ran[k] {
            byKind[job.kind.rawValue, default: (0, 0)].runs += 1
            if let r = results[k] { byKind[job.kind.rawValue, default: (0, 0)].flagged += 1; flags.append(r) }
        }
        for (k, v) in byKind.sorted(by: { $0.key < $1.key }) { print("REPLAY variants \(k) \(v.runs) runs, \(v.flagged) flagged") }

        // Against the last run.
        if let basePath = env["KERN_REPLAY_BASE"], let data = FileManager.default.contents(atPath: basePath),
           let base = try? JSONDecoder().decode([Night].self, from: data) {
            let now = Dictionary(uniqueKeysWithValues: nights.map { ($0.day, $0) })
            for b in base {
                guard let n = now[b.day] else { flags.append("changed: \(b.day) night gone (was \(hm(b.start)) → \(hm(b.end)))"); continue }
                let dS = (n.start - b.start) / 60, dE = (n.end - b.end) / 60
                if abs(dS) > 10 || abs(dE) > 10 {
                    flags.append("changed: \(b.day) \(hm(b.start)) → \(hm(b.end)) now \(hm(n.start)) → \(hm(n.end))")
                }
            }
        }
        if let out = env["KERN_REPLAY_OUT"] {
            try JSONEncoder().encode(nights).write(to: URL(fileURLWithPath: out))
        }
        print("REPLAY total \(nights.count) nights, \(ran.filter { $0 }.count) disturbed runs, \(flags.count) flagged")
        for f in flags { print("REPLAY FLAG \(f)") }
    }
}

/// A small seeded generator, so a run can be repeated exactly.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
