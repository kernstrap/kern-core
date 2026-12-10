import Foundation
import WhoopProtocol

//
// What a package holds: the night as Kern had it and as the wearer gave it, the answer, his tags for that night,
// the stages, one row a minute (heart rate, movement, steps) from an hour before the night to an hour after, and
// when the phone was unlocked in that window. Times are unix seconds plus the phone's UTC offset, because the
// learner works on clock time. What it never holds: a device id, a name, a place, a score, another night.
// `forbiddenKeys` is the list the test checks against. JSON, deflated by the caller.
public enum KernSleepShare {
    public static let schema = "kern-sleep-answer/1"
    /// How far either side of the night the minutes run.
    public static let margin = 3_600
    public static let forbiddenKeys: Set<String> = ["deviceId", "device_id", "name", "email", "latitude",
                                                    "longitude", "recovery", "charge", "rest", "score"]

    public enum Answer: String, Sendable { case right, woke, changed }

    public struct Stage: Equatable, Sendable {
        public let start: Int, end: Int, stage: String
        public init(start: Int, end: Int, stage: String) { self.start = start; self.end = end; self.stage = stage }
    }

    public struct Minute: Equatable, Sendable {
        /// Seconds from the window's start to this minute's start.
        public let t: Int
        public let hr: Int?
        /// Mean change of the gravity vector between samples, in g; nil with no motion samples that minute.
        public let motion: Double?
        public let steps: Int
    }

    public struct Unlock: Equatable, Sendable {
        public let unlocked: Int, locked: Int?
        public init(unlocked: Int, locked: Int?) { self.unlocked = unlocked; self.locked = locked }
    }

    /// The window the minutes cover for a night Kern had and a night the wearer gave.
    public static func window(kernStart: Int, kernEnd: Int, givenStart: Int?, givenEnd: Int?) -> ClosedRange<Int> {
        let lo = min(kernStart, givenStart ?? kernStart) - margin
        let hi = max(kernEnd, givenEnd ?? kernEnd) + margin
        return (lo / 60 * 60)...hi
    }

    /// One row a minute over `window`: mean heart rate, mean gravity change, and the steps the counter added.
    public static func minutes(window: ClosedRange<Int>, hr: [HRSample], gravity: [GravitySample],
                               steps: [StepSample]) -> [Minute] {
        let start = window.lowerBound
        let count = (window.upperBound - start) / 60 + 1
        guard count > 0 else { return [] }
        var hrSum = [Int](repeating: 0, count: count), hrN = [Int](repeating: 0, count: count)
        for s in hr where window.contains(s.ts) && s.bpm > 0 {
            let i = (s.ts - start) / 60
            hrSum[i] += s.bpm; hrN[i] += 1
        }
        var moveSum = [Double](repeating: 0, count: count), moveN = [Int](repeating: 0, count: count)
        let g = gravity.filter { window.contains($0.ts) }.sorted { $0.ts < $1.ts }
        for (a, b) in zip(g, g.dropFirst()) where b.ts - a.ts <= 5 {
            let d = ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y) + (b.z - a.z) * (b.z - a.z)).squareRoot()
            let i = (b.ts - start) / 60
            moveSum[i] += d; moveN[i] += 1
        }
        var stepCount = [Int](repeating: 0, count: count)
        let st = steps.sorted { $0.ts < $1.ts }
        for (a, b) in zip(st, st.dropFirst()) where window.contains(b.ts) {
            let added = b.counter - a.counter
            if added > 0 && added < 1_000 { stepCount[(b.ts - start) / 60] += added }
        }
        return (0..<count).map { i in
            Minute(t: i * 60,
                   hr: hrN[i] > 0 ? Int((Double(hrSum[i]) / Double(hrN[i])).rounded()) : nil,
                   motion: moveN[i] > 0 ? (moveSum[i] / Double(moveN[i]) * 1_000).rounded() / 1_000 : nil,
                   steps: stepCount[i])
        }
    }

    /// Unlock and lock events paired in time order; an unlock with no lock after it keeps `locked` nil.
    public static func unlocks(unlocked: [Int], locked: [Int]) -> [Unlock] {
        let locks = locked.sorted()
        return unlocked.sorted().map { u in Unlock(unlocked: u, locked: locks.first { $0 >= u }) }
    }

    /// The package as JSON (sorted keys, so the same night always packs the same).
    public static func package(shareId: String, kernStart: Int, kernEnd: Int, givenStart: Int?, givenEnd: Int?,
                               answer: Answer, tags: [String], stages: [Stage], window: ClosedRange<Int>,
                               minutes: [Minute], unlocks: [Unlock], utcOffsetSeconds: Int,
                               appVersion: String, strap: String?, firmware: String?) -> Data? {
        var night: [String: Any] = ["kern_start": kernStart, "kern_end": kernEnd, "answer": answer.rawValue, "tags": tags]
        if let givenStart { night["given_start"] = givenStart }
        if let givenEnd { night["given_end"] = givenEnd }
        var root: [String: Any] = [
            "schema": schema,
            "share": shareId,
            "utc_offset_s": utcOffsetSeconds,
            "app_version": appVersion,
            "night": night,
            "stages": stages.map { ["start": $0.start, "end": $0.end, "stage": $0.stage] },
            "window_start": window.lowerBound,
            "minutes": [
                "columns": ["t", "hr", "motion", "steps"],
                "rows": minutes.map { m -> [Any] in
                    [m.t, m.hr.map { $0 as Any } ?? NSNull(), m.motion.map { $0 as Any } ?? NSNull(), m.steps]
                },
            ],
            "phone": unlocks.map { u -> [String: Any] in
                var row: [String: Any] = ["unlocked": u.unlocked]
                if let l = u.locked { row["locked"] = l }
                return row
            },
        ]
        if let strap { root["strap"] = strap }
        if let firmware { root["firmware"] = firmware }
        return try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }
}
