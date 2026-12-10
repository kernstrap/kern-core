import Foundation

/// LOCAL PATCH 196 (Kern): turns the WHOOP 5.0/MG Live Steps counter (packet 0x29, firmware 50.44+) into steps
/// for the LIVE display only. Stored and daily steps keep coming from history (`step_motion_counter@57` through
/// `StepsCounter` and `MetricResolver.resolvedSteps`); nothing here is written anywhere.
///
/// The packet carries a running u16 counter, not a delta, so the tracker takes differences:
/// - **Wrap.** Differences are taken modulo 65536, so 65530 → 4 is 10 ticks.
/// - **Reset.** A difference the history path would reject (`StepsCounter.isPlausibleDelta`: under 512 and at
///   most 4 a second) is a strap reboot or a counter reset. Nothing is counted; the new value is the new base.
/// - **Reconnect gaps.** `linkDropped()` forgets the base, so the first packet of a new link only sets it. Steps
///   taken while the link was down are never counted live; history brings them in at the next sync.
/// - **No double counting with history.** `displayed(...)` adds only increments whose whole interval starts at or
///   after the newest stored history sample (`storedThroughTs`), and after the start of the day.
///
/// Which steps count follows the history path as closely as a live stream allows (see `Policy`): bouts of at
/// least `StepsCounter.minBoutTicks` ticks, then the wearer's ticks-per-step calibration. The live packet has
/// no activity class, so a burst of arm movement long enough to make a bout still counts here until the next
/// sync replaces it with history's figure.
public struct LiveStepsTracker: Sendable {

    /// Every assumption that rests on the unproven "Live Steps is the same counter as @57" lives here, so the
    /// lockstep check on a real strap can flip it in one place.
    public struct Policy: Sendable, Equatable {
        /// True: the live counter counts the same ticks as `step_motion_counter@57`, so the history path's bout
        /// filter and ticks-per-step calibration apply. False: the live counter already counts steps, so
        /// increments are steps as they are (no bout filter, no calibration).
        public var counterIsStepMotionCounter: Bool
        /// Bout size, in ticks (history: `StepsCounter.minBoutTicks`).
        public var minBoutTicks: Int
        /// A bout ends when this many seconds pass with no increment (history: `StepsCounter.maxBoutGapSeconds`),
        /// stretched to 1.5 times the packet interval when the strap sends less often than that.
        public var maxBoutGapSeconds: Int
        /// Increments older than this are dropped (memory bound; the display never needs more than a day).
        public var retainSeconds: Int

        public init(counterIsStepMotionCounter: Bool = true,
                    minBoutTicks: Int = StepsCounter.minBoutTicks,
                    maxBoutGapSeconds: Int = StepsCounter.maxBoutGapSeconds,
                    retainSeconds: Int = 36 * 3_600) {
            self.counterIsStepMotionCounter = counterIsStepMotionCounter
            self.minBoutTicks = minBoutTicks
            self.maxBoutGapSeconds = maxBoutGapSeconds
            self.retainSeconds = retainSeconds
        }

        public static let standard = Policy()
    }

    /// Ticks that accrued between two packets: from the earlier packet's time to the later one's.
    public struct Increment: Equatable, Sendable {
        public let fromTs: Int
        public let ts: Int
        public let ticks: Int
    }

    /// What one packet did.
    public enum Event: Equatable, Sendable {
        /// First packet of a link (or after a reset): the base, nothing counted.
        case baseline
        /// The counter moved by `ticks`.
        case counted(ticks: Int)
        /// Same value as before.
        case unchanged
        /// Same second as the previous packet and the counter moved: held until a later packet, so the
        /// increment keeps a positive duration.
        case held
        /// A difference history would reject: counter reset or strap reboot. The new value is the base.
        case reset(rawDelta: Int)
    }

    public let policy: Policy
    /// The last packet that set or moved the base.
    public private(set) var last: (ts: Int, counter: Int)?
    /// Increments of bouts already known to count.
    public private(set) var accepted: [Increment] = []
    /// The bout still running, not yet known to count.
    public private(set) var openBout: [Increment] = []
    public private(set) var resets = 0
    private var recentIntervals: [Int] = []
    private var lastPacketTs: Int?

    public init(policy: Policy = .standard) { self.policy = policy }

    /// The most recent counter value seen, if any.
    public var lastCounter: Int? { last?.counter }

    /// Feed one packet's counter, stamped with the phone's clock in seconds.
    @discardableResult
    public mutating func ingest(counter rawCounter: Int, ts: Int) -> Event {
        let counter = rawCounter & 0xFFFF
        if let p = lastPacketTs, ts > p {
            recentIntervals.append(ts - p)
            if recentIntervals.count > 8 { recentIntervals.removeFirst(recentIntervals.count - 8) }
        }
        lastPacketTs = max(lastPacketTs ?? ts, ts)
        prune(now: ts)

        guard let prev = last else {
            last = (ts, counter)
            return .baseline
        }
        let delta = (counter - prev.counter) & 0xFFFF
        if delta == 0 {
            if ts > prev.ts { last = (ts, counter) }
            return .unchanged
        }
        if ts <= prev.ts { return .held }
        guard StepsCounter.isPlausibleDelta(previousTs: prev.ts, currentTs: ts, delta: delta) else {
            resets += 1
            closeBout()
            last = (ts, counter)
            return .reset(rawDelta: delta)
        }
        let inc = Increment(fromTs: prev.ts, ts: ts, ticks: delta)
        last = (ts, counter)
        if !policy.counterIsStepMotionCounter {
            accepted.append(inc)
            return .counted(ticks: delta)
        }
        if let lastInc = openBout.last, inc.ts - lastInc.ts > effectiveGapSeconds { closeBout() }
        openBout.append(inc)
        return .counted(ticks: delta)
    }

    /// The link went down: forget the base so the gap is never counted live, and settle the running bout.
    public mutating func linkDropped() {
        closeBout()
        last = nil
        lastPacketTs = nil
        recentIntervals.removeAll()
    }

    /// Everything gone (a different strap, or Live Steps switched off).
    public mutating func reset() {
        self = LiveStepsTracker(policy: policy)
    }

    /// The bout gap in force: the policy's, or 1.5 times the median packet interval when packets are sparser.
    public var effectiveGapSeconds: Int {
        guard !recentIntervals.isEmpty else { return policy.maxBoutGapSeconds }
        let sorted = recentIntervals.sorted()
        let median = sorted[sorted.count / 2]
        return max(policy.maxBoutGapSeconds, Int((Double(median) * 1.5).rounded(.up)))
    }

    /// Live ticks in increments that start at or after `cut`: accepted bouts, plus the running bout once it is
    /// long enough to count.
    public func ticks(startingAtOrAfter cut: Int) -> Int {
        func sum(_ list: [Increment]) -> Int { list.reduce(0) { $1.fromTs >= cut ? $0 + $1.ticks : $0 } }
        let open = openBout.reduce(0) { $0 + $1.ticks } >= policy.minBoutTicks ? sum(openBout) : 0
        return sum(accepted) + open
    }

    /// Live steps to add to a day's stored count. `storedThroughTs` is the time of the newest history sample in
    /// the store (nil when there is none), `dayStart` the start of the day shown. Ticks become steps through
    /// `ticksPerStep` when the policy says the counter is @57's.
    public func liveSteps(storedThroughTs: Int?, dayStart: Int, ticksPerStep: Double) -> Int {
        let cut = max(storedThroughTs ?? dayStart, dayStart)
        let t = ticks(startingAtOrAfter: cut)
        guard policy.counterIsStepMotionCounter else { return t }
        return Int((Double(t) / max(ticksPerStep, 0.5)).rounded())
    }

    /// The day's step count for the live display: the stored figure plus live steps since it. Nil only when
    /// there is neither.
    public func displayed(stored: Int?, storedThroughTs: Int?, dayStart: Int, ticksPerStep: Double) -> Int? {
        let live = liveSteps(storedThroughTs: storedThroughTs, dayStart: dayStart, ticksPerStep: ticksPerStep)
        if stored == nil && live == 0 { return nil }
        return (stored ?? 0) + live
    }

    private mutating func closeBout() {
        guard !openBout.isEmpty else { return }
        if openBout.reduce(0, { $0 + $1.ticks }) >= policy.minBoutTicks { accepted += openBout }
        openBout.removeAll()
    }

    private mutating func prune(now: Int) {
        let floor = now - policy.retainSeconds
        if let first = accepted.first, first.ts < floor { accepted.removeAll { $0.ts < floor } }
    }
}

/// LOCAL PATCH 196: the lockstep check. Is the Live Steps counter (packet 0x29) the same counter history stores
/// as `step_motion_counter@57`? One live reading is set beside the first history sample at or after it. On
/// the same counter the history value is the live one plus whatever was walked in between (at most about 4
/// ticks a second); on another counter the difference is anything. The verdict feeds a log line only; the
/// assumption itself is `LiveStepsTracker.Policy.counterIsStepMotionCounter`.
public enum LiveStepsLockstep {
    public struct Result: Equatable, Sendable {
        public let liveTs: Int
        public let liveCounter: Int
        public let historyTs: Int
        public let historyCounter: Int
        /// history − live, modulo 65536, in −32768...32767.
        public let difference: Int
        /// The difference fits the time between them (0 to 4 ticks a second, ±2 for timing).
        public let consistent: Bool

        public var seconds: Int { historyTs - liveTs }
    }

    public static func compare(liveTs: Int, liveCounter: Int, historyTs: Int, historyCounter: Int) -> Result {
        let raw = ((historyCounter & 0xFFFF) - (liveCounter & 0xFFFF)) & 0xFFFF
        let signed = raw >= 32_768 ? raw - 65_536 : raw
        let seconds = max(historyTs - liveTs, 0)
        let ceiling = StepsCounter.maxTicksPerSecond * max(seconds, 1) + 2
        return Result(liveTs: liveTs, liveCounter: liveCounter & 0xFFFF, historyTs: historyTs,
                      historyCounter: historyCounter & 0xFFFF, difference: signed,
                      consistent: signed >= -2 && signed <= ceiling)
    }

    /// One log line, without the time of day (the log stamps it).
    public static func line(_ r: Result) -> String {
        "Live steps lockstep: live \(r.liveCounter), next history @57 \(r.historyCounter) \(r.seconds) s later, "
            + "difference \(r.difference >= 0 ? "+" : "")\(r.difference) - "
            + (r.consistent ? "fits one counter" : "does NOT fit one counter")
    }
}
