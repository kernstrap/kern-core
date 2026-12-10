import XCTest
import SQLite3
import Foundation
import WhoopProtocol
@testable import StrandAnalytics

/// Skipped unless `KERN_LEARN_DB` and `KERN_EDGE_OUT` are set.
///
/// Lessons are the nights the wearer told about: `KERN_LABELS`, nights corrected in the app
/// (`sleepSession.userEdited`) and answers to the morning question (`event`, device `kern-label`, kind
/// `KERN_SLEEP_LABEL`, payload `{"start": ts, "end": ts}`, either optional).
///
/// The model is fitted to all lessons; to decide whether the phone should use it, each lesson night is also
/// predicted by a model fitted to the other nights only. It is switched on (`edge.on` = 1) when, on those
/// unseen nights, it misses at least `gainTotalMin` less in all than the rules (the rules are right on most
/// nights, so the gain is a total, not an average), misses no edge by more than `worseLimitMin` beyond them, there are at least `minLessonNights`, and it moves no
/// night nobody told about by more than `freeMoveLimitMin`. Otherwise `edge.on` = 0 and the rules stand.
final class KernEdgeLearnTests: XCTestCase {
    static let minLessonNights = 4, gainTotalMin = 10.0, worseLimitMin = 15.0, freeMoveLimitMin = 120.0

    private struct DayData {
        let day: String
        let kept: [SleepSession]
        let detected: [SleepSession]
        let inputs: KernSleepEdges.Inputs
        let rules: (start: Int, end: Int)
    }

    func testFitEdges() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["KERN_LEARN_DB"], let out = env["KERN_EDGE_OUT"] else { throw XCTSkip("no database") }
        let tz = Int(env["KERN_LEARN_TZ"] ?? "") ?? 3_600
        let lambda = Double(env["KERN_EDGE_LAMBDA"] ?? "") ?? 1.0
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
        func text(_ s: OpaquePointer, _ c: Int32) -> String {
            sqlite3_column_type(s, c) == SQLITE_NULL ? "" : String(cString: sqlite3_column_text(s, c))
        }

        let strap = "'my-whoop'"
        var hr: [HRSample] = [], rr: [RRInterval] = [], resp: [RespSample] = [], grav: [GravitySample] = []
        var steps: [StepSample] = [], strapEvents: [(ts: Int, kind: String)] = [], phone: [(ts: Int, kind: String)] = []
        var band: [(ts: Int, state: Int)] = []
        rows("SELECT ts, bpm FROM hrSample WHERE deviceId = \(strap) ORDER BY ts") { hr.append(HRSample(ts: i($0, 0), bpm: i($0, 1))) }
        rows("SELECT ts, rrMs FROM rrInterval WHERE deviceId = \(strap) ORDER BY ts") { rr.append(RRInterval(ts: i($0, 0), rrMs: i($0, 1))) }
        rows("SELECT ts, raw FROM respSample WHERE deviceId = \(strap) ORDER BY ts") { resp.append(RespSample(ts: i($0, 0), raw: i($0, 1))) }
        rows("SELECT ts, x, y, z, dynAccel FROM gravitySample WHERE deviceId = \(strap) ORDER BY ts") {
            let dyn: Double? = sqlite3_column_type($0, 4) == SQLITE_NULL ? nil : sqlite3_column_double($0, 4)
            grav.append(GravitySample(ts: i($0, 0), x: sqlite3_column_double($0, 1), y: sqlite3_column_double($0, 2),
                                      z: sqlite3_column_double($0, 3), dynAccel: dyn))
        }
        rows("SELECT ts, counter FROM stepSample WHERE deviceId = \(strap) ORDER BY ts") { steps.append(StepSample(ts: i($0, 0), counter: i($0, 1))) }
        rows("SELECT ts, kind FROM event WHERE deviceId = \(strap) AND (kind LIKE 'WRIST_%' OR kind LIKE 'STRAP_DRIVEN_ALARM_EXECUTED%' OR kind LIKE 'DOUBLE_TAP%') ORDER BY ts") {
            strapEvents.append((i($0, 0), text($0, 1)))
        }
        rows("SELECT ts, kind FROM event WHERE deviceId = '\(PhoneUse.deviceId)' ORDER BY ts") { phone.append((i($0, 0), text($0, 1))) }
        rows("SELECT ts, state FROM sleepStateSample WHERE deviceId = \(strap) ORDER BY ts") { band.append((i($0, 0), i($0, 1))) }
        guard let firstTs = grav.first?.ts, let newest = hr.last?.ts else {
            return XCTFail("the database has no heart rate or motion rows")
        }

        func slice<T>(_ a: [T], _ ts: (T) -> Int, _ lo: Int, _ hi: Int) -> [T] {
            var l = 0, h = a.count
            while l < h { let m = (l + h) / 2; if ts(a[m]) < lo { l = m + 1 } else { h = m } }
            var r = l
            while r < a.count, ts(a[r]) <= hi { r += 1 }
            return Array(a[l..<r])
        }
        func dayString(_ ts: Int) -> String {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(secondsFromGMT: tz)
            return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
        }
        func local(_ s: String) -> Int? {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; f.timeZone = TimeZone(secondsFromGMT: tz)
            return f.date(from: s).map { Int($0.timeIntervalSince1970) }
        }
        func hm(_ ts: Int) -> String {
            let f = DateFormatter(); f.dateFormat = "dd.MM HH:mm"; f.timeZone = TimeZone(secondsFromGMT: tz)
            return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
        }
        func mainNight(_ sessions: [SleepSession], dayStart: Int) -> (start: Int, end: Int)? {
            let mine = sessions.filter { $0.end >= dayStart && $0.end < dayStart + 86_400 }
            let group = (SleepStageTotals.mainNightGroupIndices(
                mine.map { SleepStageTotals.NightBlock(start: $0.start, end: $0.end) }, offsetSec: tz) ?? []).map { mine[$0] }
            guard let s = group.map(\.start).min(), let e = group.map(\.end).max(), e - s >= 3 * 3_600 else { return nil }
            return (s, e)
        }

        // Every day as the phone scores it, with the rules alone.
        let saved = KernSleepEdges.model
        KernSleepEdges.model = nil
        defer { KernSleepEdges.model = saved }
        var dayStarts: [Int] = []
        var d = (firstTs + tz) / 86_400 * 86_400 - tz + 86_400 * 2
        while d <= newest { dayStarts.append(d); d += 86_400 }
        let lock = NSLock()
        var byDay: [Int: DayData] = [:]
        DispatchQueue.concurrentPerform(iterations: dayStarts.count) { k in
            let dayStart = dayStarts[k]
            let from = dayStart - StreamReadCap.lookbackSeconds, to = min(dayStart + 86_400, newest)
            let h = slice(hr, { $0.ts }, from, to)
            guard h.count >= 600 else { return }
            let ev = slice(strapEvents, { $0.ts }, from, to)
            let alarms = ev.filter { $0.kind.hasPrefix("STRAP_DRIVEN_ALARM_EXECUTED") }.map(\.ts)
            let ph = slice(phone, { $0.ts }, from - 3 * 3_600, to)
            let unlocked = PhoneUse.unlockedIntervals(ph), witnessed = PhoneUse.witnessedIntervals(ph, now: newest)
            let g = slice(grav, { $0.ts }, from, to), st = slice(steps, { $0.ts }, from, to), b = slice(band, { $0.ts }, from, to)
            var detected: [SleepSession] = []
            let chain = AnalyticsEngine.kernNightChain(
                hr: h, rr: slice(rr, { $0.ts }, from, to), resp: slice(resp, { $0.ts }, from, to), gravity: g, steps: st,
                tzOffsetSeconds: tz,
                wristOff: AnalyticsEngine.offWristIntervals(events: ev.map { WhoopEvent(ts: $0.ts, kind: $0.kind, payload: [:]) },
                                                            windowEnd: to, hr: h),
                alarmFired: alarms, phoneUnlocked: unlocked, phoneWitnessed: witnessed,
                alarmDismissed: KernWakeEvidence.alarmDismissals(
                    alarmFired: alarms, doubleTaps: ev.filter { $0.kind.hasPrefix("DOUBLE_TAP") }.map(\.ts)),
                bandSleepState: b, useSleepStagerV2: false, useMotionAwareWake: false,
                detectedSink: { detected = $0 }, method: .v3)
            guard let rules = mainNight(chain.kept, dayStart: dayStart) else { return }
            let data = DayData(day: dayString(dayStart + 43_200), kept: chain.kept, detected: detected,
                               inputs: .init(hr: h, gravity: g, steps: st, band: b, phone: unlocked + witnessed, alarmFired: alarms),
                               rules: rules)
            lock.lock(); byDay[dayStart] = data; lock.unlock()
        }
        let days = dayStarts.compactMap { byDay[$0] }
        func modelNight(_ data: DayData, _ m: KernSleepEdges.Model) -> (start: Int, end: Int)? {
            let dayStart = local(data.day + " 00:00") ?? 0
            return mainNight(KernSleepEdges.apply(data.kept, detected: data.detected, inputs: data.inputs, model: m),
                             dayStart: dayStart)
        }

        // The lessons, by day. Later sources win over earlier ones for the same edge.
        var lessons: [String: (start: Int?, end: Int?, from: String)] = [:]
        func add(_ day: String, _ start: Int?, _ end: Int?, _ from: String) {
            let had = lessons[day]
            lessons[day] = (start ?? had?.start, end ?? had?.end, had.map { $0.from + "+" + from } ?? from)
        }
        struct Label: Decodable { let day: String; let start: String?; let end: String? }
        if let p = env["KERN_LABELS"], let data = try? Data(contentsOf: URL(fileURLWithPath: p)),
           let labels = try? JSONDecoder().decode([Label].self, from: data) {
            for l in labels where l.start != nil || l.end != nil { add(l.day, l.start.flatMap(local), l.end.flatMap(local), "told") }
        }
        rows("SELECT COALESCE(startTsAdjusted, startTs), endTs FROM sleepSession WHERE deviceId = 'my-whoop-noop' "
             + "AND userEdited = 1 AND endTs - startTs >= 10800") {
            add(dayString(i($0, 1)), i($0, 0), i($0, 1), "edited")
        }
        rows("SELECT ts, payloadJSON FROM event WHERE deviceId = 'kern-label' AND kind = 'KERN_SLEEP_LABEL' ORDER BY ts") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(text($0, 1).utf8)) as? [String: Any] else { return }
            let s = (obj["start"] as? NSNumber)?.intValue, e = (obj["end"] as? NSNumber)?.intValue
            guard let any = e ?? s else { return }
            add(dayString(any), s, e, "answered")
        }
        // Only nights the data reaches.
        let taught = days.compactMap { data -> (DayData, KernSleepEdges.Lesson)? in
            guard let l = lessons[data.day], let last = l.end ?? l.start, newest > last + 3_600 else { return nil }
            return (data, KernSleepEdges.Lesson(start: l.start, end: l.end))
        }

        func samples(_ set: [(DayData, KernSleepEdges.Lesson)]) -> ([KernSleepEdges.Sample], [Int]) {
            var xs: [KernSleepEdges.Sample] = [], ns: [Int] = []
            for (k, (data, lesson)) in set.enumerated() {
                let got = KernSleepEdges.samples(night: data.rules, lesson: lesson, inputs: data.inputs)
                xs += got; ns += Array(repeating: k, count: got.count)
            }
            return (xs, ns)
        }
        func misses(_ night: (start: Int, end: Int)?, _ lesson: KernSleepEdges.Lesson) -> [Double] {
            [lesson.start.map { s in night.map { Double(abs($0.start - s)) / 60 } ?? 600 },
             lesson.end.map { e in night.map { Double(abs($0.end - e)) / 60 } ?? 600 }].compactMap { $0 }
        }

        // Leave one night out.
        var lines: [String] = []
        var rulesTotal = 0.0, modelTotal = 0.0, edges = 0, worst = 0.0
        for (k, (data, lesson)) in taught.enumerated() {
            let rest = taught.enumerated().filter { $0.offset != k }.map(\.element)
            let (xs, ns) = samples(rest)
            let m = xs.isEmpty ? KernSleepEdges.prior : KernSleepEdges.fit(xs, nights: ns, lambda: lambda)
            let mn = modelNight(data, m)
            let r = misses(data.rules, lesson), g = misses(mn, lesson)
            rulesTotal += r.reduce(0, +); modelTotal += g.reduce(0, +); edges += r.count
            for (a, b) in zip(r, g) { worst = max(worst, b - a) }
            lines.append("\(data.day) told \(lesson.start.map(hm) ?? "–") → \(lesson.end.map(hm) ?? "–") | rules "
                         + "\(hm(data.rules.start)) → \(hm(data.rules.end)) miss \(Int(r.reduce(0, +))) min | unseen model "
                         + "\(mn.map { hm($0.start) + " → " + hm($0.end) } ?? "no night") miss \(Int(g.reduce(0, +))) min")
        }
        let (allX, allN) = samples(taught)
        let model = allX.isEmpty ? KernSleepEdges.prior : KernSleepEdges.fit(allX, nights: allN, lambda: lambda)
        // Nights nobody told about: how far the fitted model would move them.
        var freeMoves: [String] = [], freeMax = 0.0
        for data in days where lessons[data.day] == nil {
            guard let mn = modelNight(data, model) else { freeMoves.append("\(data.day) no night"); freeMax = 999; continue }
            let move = Double(max(abs(mn.start - data.rules.start), abs(mn.end - data.rules.end))) / 60
            freeMax = max(freeMax, move)
            freeMoves.append("\(data.day) rules \(hm(data.rules.start)) → \(hm(data.rules.end)), model \(hm(mn.start)) → \(hm(mn.end))")
        }
        var why: [String] = []
        if taught.count < Self.minLessonNights { why.append("only \(taught.count) told nights, \(Self.minLessonNights) needed") }
        if modelTotal > rulesTotal - Self.gainTotalMin {
            why.append("unseen nights: model misses \(Int(modelTotal)) min, rules \(Int(rulesTotal)) min over \(edges) edges")
        }
        if worst > Self.worseLimitMin { why.append("one edge \(Int(worst)) min worse than the rules") }
        if freeMax > Self.freeMoveLimitMin { why.append("moves an untold night \(Int(freeMax)) min") }
        let on = why.isEmpty
        func r3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        let params: [String: Double] = on ? KernSleepEdges.published(model).mapValues(r3) : [KernSleepEdges.onKey: 0]
        let result: [String: Any] = [
            "params": params,
            "report": [
                "on": on, "why": why, "lambda": lambda, "toldNights": taught.count, "edges": edges,
                "unseenMissRulesMin": r3(rulesTotal), "unseenMissModelMin": r3(modelTotal), "worstEdgeVsRulesMin": r3(worst),
                "untoldMaxMoveMin": r3(freeMax), "nights": lines, "untold": freeMoves,
                "fitted": Dictionary(uniqueKeysWithValues: zip(["bias"] + KernSleepEdges.featureNames,
                                                               ([model.bias] + model.weights).map(r3))),
            ] as [String: Any],
        ]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: out))
        print("EDGES " + (String(data: data, encoding: .utf8) ?? ""))
    }
}
