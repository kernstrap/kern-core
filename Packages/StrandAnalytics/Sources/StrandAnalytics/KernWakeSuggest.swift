import Foundation
import WhoopProtocol

// KernWakeSuggest.swift: LOCAL PATCH 160 (not upstream): the wake time the morning question offers.
//
// The night is not changed by this: it is the one button the morning question offers besides "Yes" and "Change…",
// so the wearer can confirm it with a tap. The answer is a lesson for the learned model (`KernSleepEdges`). The
// earliest of:
//   • the phone unlocked,
//   • a jolt (a minute at `jolt` times the floor, or `joltSteps` step ticks),
// in the last `lookback` before the stored end and at least `minBefore` before it, after which the wearer did
// not settle again: the quieter quarter of the minutes from it to the end stays at `restlessRatio` times the
// floor or more.
public enum KernWakeSuggest {
    static let lookback = 120 * 60
    static let minBefore = 8 * 60
    static let jolt = 8.0, joltSteps = 20
    static let restlessRatio = 1.5

    public enum Reason: String, Sendable { case phone, moving }

    /// The suggested wake time and why, or nil when nothing points earlier than `end`.
    public static func suggest(start: Int, end: Int, gravity: [GravitySample], steps: [StepSample],
                               phoneUnlocks: [Int]) -> (ts: Int, reason: Reason)? {
        // Per-minute motion over the night, and its floor from the part well before the end.
        var sum: [Int: Double] = [:], count: [Int: Double] = [:]
        for g in gravity where g.ts >= start && g.ts < end {
            guard let d = g.dynAccel, d.isFinite else { continue }
            sum[g.ts / 60, default: 0] += d; count[g.ts / 60, default: 0] += 1
        }
        func minute(_ m: Int) -> Double? { count[m].map { sum[m]! / $0 } }
        let early = sum.keys.filter { $0 * 60 < end - lookback }.compactMap(minute).sorted()
        guard early.count >= 60 else { return nil }
        let floor = max(1e-4, early[Int(Double(early.count - 1) * 0.2)])
        var ticks: [Int: Int] = [:]
        let sortedSteps = steps.filter { $0.ts >= end - lookback - 120 && $0.ts < end }.sorted { $0.ts < $1.ts }
        for (a, b) in zip(sortedSteps, sortedSteps.dropFirst()) where b.counter > a.counter && b.counter - a.counter < 1_000
            && b.ts - a.ts <= 120 { ticks[b.ts / 60, default: 0] += b.counter - a.counter }

        // Back asleep: the quieter quarter of the minutes after t is near the floor.
        func settledAfter(_ t: Int) -> Bool {
            let after = ((t / 60 + 2)..<(end / 60)).compactMap(minute).sorted()
            guard after.count >= 4 else { return true }
            return after[after.count / 4] < restlessRatio * floor
        }
        var candidates: [(Int, Reason)] = phoneUnlocks.map { ($0, .phone) }
        for m in stride(from: (end - lookback) / 60, to: (end - minBefore) / 60, by: 1) {
            if (minute(m) ?? 0) >= jolt * floor || (ticks[m] ?? 0) >= joltSteps { candidates.append((m * 60, .moving)) }
        }
        for (t, reason) in candidates.sorted(by: { $0.0 < $1.0 })
            where t >= end - lookback && t <= end - minBefore && t > start + 3_600 {
            if !settledAfter(t) { return (t, reason) }
        }
        return nil
    }
}
