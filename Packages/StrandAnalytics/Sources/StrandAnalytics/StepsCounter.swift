import Foundation
import WhoopProtocol

/// Wrap-aware step derivation from the strap's cumulative `step_motion_counter@57`, shared by the daily
/// total (`AnalyticsEngine.analyzeDay`) and any windowed total (a manual workout's `[start, end]`, #398).
///
/// `step_motion_counter@57` is a CUMULATIVE u16 motion counter: it climbs for both locomotion and some
/// non-step wrist motion, and wraps at 65536. On classed WHOOP 5/MG records, the increment ending at each
/// sample is counted only when the strap labels that sample walk (1) or run (2); still (0) and unknown are
/// rejected. A wholly unclassed legacy window retains the old counter-only estimate so pre-migration history
/// remains readable. The caller applies its per-user `stepTicksPerStep` calibration afterwards. The result is
/// still an estimate, not cloud/clinical parity.
///
/// Kept byte-for-byte in lockstep with the Kotlin twin `StepsCounter.stepsInWindow`.
public enum StepsCounter {
    private static let locomotionActivityClasses: Set<Int> = [1, 2]

    static func hasActivityClasses(_ samples: [StepSample]) -> Bool {
        samples.contains { $0.activityClass != nil }
    }

    /// Kotlin twin: `StepsCounter.shouldCountDelta`.
    static func shouldCountDelta(activityClass: Int?, hasActivityClasses: Bool) -> Bool {
        !hasActivityClasses || activityClass.map(locomotionActivityClasses.contains) == true
    }

    /// Absolute reboot/wrap guard, independent from the per-second plausibility gate below.
    public static let maxStepDelta = 512
    public static let maxTicksPerSecond = 4

    /// Kotlin twin: `StepsCounter.isPlausibleDelta`.
    static func isPlausibleDelta(previousTs: Int, currentTs: Int, delta: Int) -> Bool {
        guard delta >= 1, delta < maxStepDelta else { return false }
        let elapsed = currentTs - previousTs
        guard elapsed > 0 else { return false }
        let rateAllowance = elapsed >= maxStepDelta / maxTicksPerSecond
            ? maxStepDelta - 1
            : elapsed * maxTicksPerSecond
        return delta <= rateAllowance
    }

    /// Raw wrap-aware locomotion-tick total across `samples`. When any sample carries `activityClass`, each
    /// positive increment is attributed to the later sample and retained only for walk/run. When the whole
    /// window is legacy-unclassed, all valid increments retain the historical counter-only fallback. Sorts
    /// by `ts` internally and returns `nil` for fewer than two samples or no retained movement.
    public static func stepsInWindow(_ samples: [StepSample],
                                     minBoutTicks: Int = StepsCounter.minBoutTicks) -> Int? {
        // LOCAL PATCH 132: only walking bouts of at least `minBoutTicks` count (see `boutFiltered`). Tests of
        // the per-delta gates pass 0 to see every gated tick.
        let total = boutFiltered(acceptedIncrements(samples), minTicks: minBoutTicks).reduce(0) { $0 + $1.ticks }
        return total > 0 ? total : nil
    }

    // MARK: - LOCAL PATCH 132 (Kern only): bouts

    /// One retained counter increment: `ticks` accrued in the interval ending at `ts`.
    public typealias Increment = (ts: Int, ticks: Int)

    /// A bout ends when more than this many seconds pass between two increments.
    public static let maxBoutGapSeconds = 3
    /// The fewest ticks a bout needs to count as walking. On the owner's strap, sustained walking runs at
    /// ~99 ticks a minute (a real cadence), while about half of all locomotion-class ticks came in short
    /// bursts of arm movement: 6,637 ticks a day against ~2,060 steps a day from the Apple Watch the strap
    /// replaced. Counting only bouts of 30 or more gave ~3,400 a day over the same week (2026-11-28).
    /// LOCAL PATCH 174: 40. In hours the iPhone was carried while walking (where it had matched the Apple
    /// Watch 1.00), 30 still counted 1.30-1.37x the iPhone; 40 with 1.1 ticks per step (`ProfileStore`)
    /// gives ~2,680 a day on 20-30 Nov against an estimated 2,450-2,860 true, while keeping the short
    /// phone-free stretches a stricter 50 lost.
    public static let minBoutTicks = 40

    /// The class- and plausibility-gated increments of `samples` (sorted by `ts` here), each attributed to
    /// the later sample. `spans`, when given, also drops an increment whose (earlier, later) sample times it
    /// rejects (a data gap whose accrued ticks must not land on one instant).
    public static func acceptedIncrements(_ samples: [StepSample],
                                          spans: ((Int, Int) -> Bool)? = nil) -> [Increment] {
        let sorted = samples.sorted { $0.ts < $1.ts }
        guard sorted.count >= 2 else { return [] }
        let hasActivityClasses = hasActivityClasses(sorted)
        var out: [Increment] = []
        for i in 1..<sorted.count {
            let delta = (sorted[i].counter - sorted[i - 1].counter) & 0xFFFF  // wrap-aware u16 increment
            if let spans, !spans(sorted[i - 1].ts, sorted[i].ts) { continue }
            let isLocomotion = shouldCountDelta(
                activityClass: sorted[i].activityClass,
                hasActivityClasses: hasActivityClasses)
            if isLocomotion && isPlausibleDelta(
                previousTs: sorted[i - 1].ts, currentTs: sorted[i].ts, delta: delta) {
                out.append((sorted[i].ts, delta))
            }
        }
        return out
    }

    /// Keeps only the increments that belong to a bout of at least `minTicks` ticks. A bout is a run of
    /// increments (ascending `ts`) with no more than `maxGap` seconds between neighbours.
    public static func boutFiltered(_ increments: [Increment], minTicks: Int = minBoutTicks,
                                    maxGap: Int = maxBoutGapSeconds) -> [Increment] {
        var filter = BoutFilter(minTicks: minTicks, maxGap: maxGap)
        var out: [Increment] = []
        for inc in increments { out += filter.add(inc) }
        out += filter.finish()
        return out
    }

    /// Streaming form of `boutFiltered`, for counters fed page by page. `add` and `finish` return the
    /// increments of any bout they close that is long enough; `dropped` totals the rest.
    public struct BoutFilter: Sendable {
        public let minTicks: Int
        public let maxGap: Int
        private var pending: [Increment] = []
        private var pendingTicks = 0
        public private(set) var dropped = 0

        public init(minTicks: Int = StepsCounter.minBoutTicks, maxGap: Int = StepsCounter.maxBoutGapSeconds) {
            self.minTicks = minTicks; self.maxGap = maxGap
        }

        public mutating func add(_ inc: Increment) -> [Increment] {
            var released: [Increment] = []
            if let last = pending.last, inc.ts - last.ts > maxGap { released = close() }
            pending.append(inc); pendingTicks += inc.ticks
            return released
        }

        public mutating func finish() -> [Increment] { close() }

        private mutating func close() -> [Increment] {
            defer { pending.removeAll(keepingCapacity: true); pendingTicks = 0 }
            guard !pending.isEmpty else { return [] }
            if pendingTicks >= minTicks { return pending }
            dropped += pendingTicks
            return []
        }
    }
}
