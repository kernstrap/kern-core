import Foundation
import WhoopProtocol

// KernWakeEvidence.swift: LOCAL PATCH 155 (not upstream): the night ends where the wearer was plainly up.
//
// The strap's own reading cannot tell lying still with the phone from sleep, so every rule built on it has
// missed some morning. This rule only looks at things nobody does asleep:
//   • the phone unlocked for at least `minSustainedSeconds` (stretches the app saw, `PhoneUse.witnessedIntervals`);
//   • walking: at least `walkMinutes` minutes with `walkTicksPerMinute` step ticks inside `minSustainedSeconds`;
//   • the strap alarm turned off with a double tap.
// A trip to the toilet or a few minutes on the phone in the night is the same evidence, so it only ends the
// night when sleep does not come back: less than `backToSleepSeconds` asleep in the rest of the detected night.
// The earliest such moment becomes the night's end; it never moves an end later and never leaves less than
// `minNightSeconds`.
public enum KernWakeEvidence {

    static let minSustainedSeconds = 15 * 60
    static let walkTicksPerMinute = 40
    static let walkMinutes = 3
    static let backToSleepSeconds = 30 * 60
    static let minNightSeconds = 60 * 60
    /// A double tap this soon after the alarm went off turned it off.
    static let dismissWindowSeconds = 180

    /// Stretches of plain wakefulness, [start, end], in time order. Phone stretches a short lock apart (an
    /// auto-lock, a same-second lock and unlock) count as one.
    public static func evidence(phone: [(start: Int, end: Int)], steps: [StepSample],
                                alarmDismissed: [Int]) -> [(start: Int, end: Int)] {
        var joined: [(start: Int, end: Int)] = []
        for p in phone.sorted(by: { $0.start < $1.start }) {
            if let last = joined.last, p.start - last.end <= joinGapSeconds {
                joined[joined.count - 1].end = max(last.end, p.end)
            } else { joined.append(p) }
        }
        var out = joined.filter { $0.end - $0.start >= minSustainedSeconds }
        out += walking(steps)
        out += alarmDismissed.map { ($0, $0) }
        return out.sorted { $0.start < $1.start }
    }
    static let joinGapSeconds = 120

    /// Double taps within `dismissWindowSeconds` after an alarm went off.
    public static func alarmDismissals(alarmFired: [Int], doubleTaps: [Int]) -> [Int] {
        doubleTaps.filter { tap in alarmFired.contains { tap >= $0 && tap - $0 <= dismissWindowSeconds } }
    }

    /// Walking stretches: from a minute with `walkTicksPerMinute` ticks that has `walkMinutes` such minutes
    /// within `minSustainedSeconds`, to the last such minute before a gap of that length.
    static func walking(_ steps: [StepSample]) -> [(start: Int, end: Int)] {
        var perMinute: [Int: Int] = [:]
        let sorted = steps.sorted { $0.ts < $1.ts }
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            let d = b.counter - a.counter
            guard d > 0, d < 1_000, b.ts - a.ts <= 120 else { continue }
            perMinute[b.ts / 60 * 60, default: 0] += d
        }
        let minutes = perMinute.filter { $0.value >= walkTicksPerMinute }.keys.sorted()
        var out: [(start: Int, end: Int)] = []
        var i = 0
        while i < minutes.count {
            var j = i
            while j + 1 < minutes.count, minutes[j + 1] - minutes[j] < minSustainedSeconds { j += 1 }
            // Inside this cluster, the first minute that has enough company within the window.
            if let first = (i...j).first(where: { k in
                (k...j).filter { minutes[$0] - minutes[k] < minSustainedSeconds }.count >= walkMinutes }) {
                out.append((minutes[first], minutes[j] + 60))
            }
            i = j + 1
        }
        return out
    }

    /// The sessions with each end moved to the first plain wakefulness after which sleep did not come back,
    /// and pieces of "sleep" after that point dropped. Sessions less than `groupGapSeconds` apart are one
    /// night here, as the day's main-night grouping joins them later (the audit of 1 Dec: a piece the stager
    /// split off after the wearer got up would otherwise be joined back on and bring the old end back).
    static let groupGapSeconds = 90 * 60
    static let minPieceSeconds = 10 * 60
    public static func apply(_ sessions: [SleepSession], evidence: [(start: Int, end: Int)]) -> [SleepSession] {
        guard !evidence.isEmpty else { return sessions }
        var out: [SleepSession] = []
        var groupStart = Int.min, lastEnd = Int.min, upAt: Int? = nil
        for s in sessions.sorted(by: { $0.start < $1.start }) {
            let prevEnd = lastEnd
            if lastEnd == Int.min || s.start - lastEnd > groupGapSeconds { groupStart = s.start; upAt = nil }
            lastEnd = max(lastEnd, s.end)
            let firstOfGroup = groupStart == s.start
            // Up between the previous piece and this one.
            if upAt == nil, !firstOfGroup, let e = evidence.first(where: {
                $0.start > groupStart + minNightSeconds && $0.start >= prevEnd && $0.start <= s.start }) {
                upAt = e.start
            }
            if upAt != nil, asleep(s, from: s.start) < backToSleepSeconds { continue }
            var cut: Int? = nil
            for e in evidence where e.start > groupStart + minNightSeconds && e.start < s.end
                && max(e.start, e.end) >= s.start {
                guard asleep(s, from: max(e.start, e.end, s.start)) < backToSleepSeconds else { continue }
                cut = max(e.start, s.start)
                break
            }
            guard let c = cut else { out.append(s); continue }
            upAt = upAt ?? c
            if c - s.start >= minPieceSeconds { out.append(ended(s, at: c)) }
        }
        return out
    }

    static func asleep(_ s: SleepSession, from t: Int) -> Int {
        s.stages.filter { $0.stage != "wake" }.reduce(0) { $0 + max(0, $1.end - max($1.start, t)) }
    }

    static func ended(_ session: SleepSession, at end: Int) -> SleepSession {
        let stages = session.stages.compactMap { st -> StageSegment? in
            let b = min(st.end, end)
            return b > st.start ? StageSegment(start: st.start, end: b, stage: st.stage) : nil
        }
        let inBed = Double(end - session.start)
        let awake = stages.filter { $0.stage == "wake" }.reduce(0.0) { $0 + Double($1.end - $1.start) }
        let efficiency = stages.isEmpty || inBed <= 0 ? session.efficiency : max(0, min(1, (inBed - awake) / inBed))
        return SleepSession(start: session.start, end: end, efficiency: efficiency, stages: stages,
                            restingHR: session.restingHR, avgHRV: session.avgHRV, hrOnly: session.hrOnly)
    }
}
