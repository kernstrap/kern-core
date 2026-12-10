import XCTest
@testable import StrandAnalytics

/// LOCAL PATCH 196: the live-display step tracker for packet 0x29.
final class LiveStepsTrackerTests: XCTestCase {

    /// Feed `(ts, counter)` pairs.
    private func feed(_ t: inout LiveStepsTracker, _ packets: [(Int, Int)]) -> [LiveStepsTracker.Event] {
        packets.map { t.ingest(counter: $0.1, ts: $0.0) }
    }

    /// A one-second walk of `seconds` packets at `perSecond` ticks, starting at `ts` with counter `c`.
    private func walk(from ts: Int, counter c: Int, seconds: Int, perSecond: Int = 2) -> [(Int, Int)] {
        (0...seconds).map { (ts + $0, (c + $0 * perSecond) & 0xFFFF) }
    }

    func testFirstPacketOnlySetsTheBase() {
        var t = LiveStepsTracker()
        XCTAssertEqual(t.ingest(counter: 5_000, ts: 100), .baseline)
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 0)
    }

    func testWalkCountsOnceTheBoutIsLongEnough() {
        var t = LiveStepsTracker()
        _ = feed(&t, walk(from: 1_000, counter: 100, seconds: 10))   // 20 ticks: below the 40-tick bout
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 0)
        _ = feed(&t, walk(from: 1_011, counter: 122, seconds: 20))
        // 20 + 2 (the step from 1010 to 1011) + 40 = 62 ticks, one bout.
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 62)
    }

    func testShortBurstsAreDroppedLikeHistory() {
        var t = LiveStepsTracker()
        _ = feed(&t, walk(from: 0, counter: 0, seconds: 10))     // 20 ticks, then a 20 s pause
        _ = feed(&t, walk(from: 30, counter: 20, seconds: 10))   // another 20 after the gap: a separate bout
        _ = t.ingest(counter: 40, ts: 90)
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 0)
    }

    func testWrapIsCountedAsTheSmallDifference() {
        var t = LiveStepsTracker()
        let packets = walk(from: 0, counter: 65_500, seconds: 40)   // crosses 65535 → 0
        let events = feed(&t, packets)
        XCTAssertFalse(events.contains { if case .reset = $0 { return true } else { return false } })
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 80)
    }

    func testCounterResetIsNotCounted() {
        var t = LiveStepsTracker()
        _ = feed(&t, walk(from: 0, counter: 30_000, seconds: 30))   // 60 ticks
        // The strap reboots: the counter restarts near zero. (3 - 30060) & 0xFFFF is huge → reset.
        XCTAssertEqual(t.ingest(counter: 3, ts: 31), .reset(rawDelta: (3 - 30_060) & 0xFFFF))
        XCTAssertEqual(t.resets, 1)
        _ = feed(&t, walk(from: 32, counter: 3, seconds: 25).map { ($0.0, $0.1) })
        // The first walk (60) plus the second (50 ticks from the new base); the reset jump itself never counts.
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 110)
    }

    func testImpossibleRateIsTreatedAsAReset() {
        var t = LiveStepsTracker()
        _ = t.ingest(counter: 100, ts: 0)
        // 300 ticks in one second is beyond 4 a second.
        XCTAssertEqual(t.ingest(counter: 400, ts: 1), .reset(rawDelta: 300))
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 0)
    }

    func testReconnectGapIsNeverCounted() {
        var t = LiveStepsTracker()
        _ = feed(&t, walk(from: 0, counter: 1_000, seconds: 25))    // 50 ticks
        t.linkDropped()
        // Ten minutes later, 300 ticks further on: the first packet is only a base again.
        XCTAssertEqual(t.ingest(counter: 1_350, ts: 625), .baseline)
        _ = feed(&t, walk(from: 626, counter: 1_352, seconds: 24))  // 2 + 48 = 50 ticks
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 100)
    }

    /// Live Steps runs only during workouts: OFF at the end of one forgets the base (`linkDropped`), so the walk
    /// between two workouts is never counted live, and a sync that covers the first workout takes it out of the
    /// live figure while the second still adds.
    func testTwoWorkoutsNeverCountTheGapAndHistoryTakesOverTheFirst() {
        var t = LiveStepsTracker()
        _ = feed(&t, walk(from: 10_000, counter: 2_000, seconds: 50))   // workout 1: 100 ticks, 10000...10050
        t.linkDropped()                                                  // workout ends: OFF
        // An hour of walking between the workouts moves the counter by 400; the next ON's first packet is a base.
        XCTAssertEqual(t.ingest(counter: 2_500, ts: 13_650), .baseline)
        _ = feed(&t, walk(from: 13_651, counter: 2_502, seconds: 49))    // workout 2: 2 + 98 = 100 ticks
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 200, "the 400 ticks between the workouts are left to history")
        // No history since before workout 1: both workouts add (200 ticks / 1.0 per step).
        XCTAssertEqual(t.displayed(stored: 5_000, storedThroughTs: 9_000, dayStart: 0, ticksPerStep: 1), 5_200)
        // A sync during workout 2 brought history through 13_000 (workout 1 and part of the gap are stored):
        // only workout 2 is added on top of the larger stored figure.
        XCTAssertEqual(t.displayed(stored: 5_400, storedThroughTs: 13_000, dayStart: 0, ticksPerStep: 1), 5_500)
        // The workout screen counts from its own start: workout 2 only.
        XCTAssertEqual(t.liveSteps(storedThroughTs: nil, dayStart: 13_650, ticksPerStep: 1), 100)
    }

    func testSameSecondPacketsAreHeldNotLost() {
        var t = LiveStepsTracker(policy: .init(minBoutTicks: 1))
        _ = t.ingest(counter: 0, ts: 10)
        XCTAssertEqual(t.ingest(counter: 2, ts: 10), .held)
        XCTAssertEqual(t.ingest(counter: 3, ts: 11), .counted(ticks: 3))
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 3)
    }

    func testStoredHistoryCutPreventsDoubleCounting() {
        var t = LiveStepsTracker(policy: .init(minBoutTicks: 1))
        _ = feed(&t, walk(from: 1_000, counter: 0, seconds: 100))   // 200 ticks, 1000...1100
        // History was synced through 1050: only increments starting at or after 1050 are added.
        XCTAssertEqual(t.ticks(startingAtOrAfter: 1_050), 100)
        // An increment that straddles the cut (1049.5 → 1050.5 does not exist at 1 Hz; 1049 → 1050) starts
        // before it and is left to history.
        XCTAssertEqual(t.ticks(startingAtOrAfter: 1_049), 102)
    }

    func testDisplayedAddsLiveToStoredAndScalesTicks() {
        var t = LiveStepsTracker()
        _ = feed(&t, walk(from: 5_000, counter: 0, seconds: 55))   // 110 ticks, one bout
        // 110 ticks / 1.1 ticks per step = 100 steps on top of the stored 2,000.
        XCTAssertEqual(t.displayed(stored: 2_000, storedThroughTs: 4_000, dayStart: 0, ticksPerStep: 1.1), 2_100)
        // History synced past the walk: nothing live left to add.
        XCTAssertEqual(t.displayed(stored: 2_110, storedThroughTs: 6_000, dayStart: 0, ticksPerStep: 1.1), 2_110)
        // A walk from yesterday does not count toward today.
        XCTAssertEqual(t.displayed(stored: nil, storedThroughTs: nil, dayStart: 5_100, ticksPerStep: 1.1), nil)
        XCTAssertEqual(t.displayed(stored: nil, storedThroughTs: nil, dayStart: 0, ticksPerStep: 1.1), 100)
    }

    func testPolicyForAStepCounterSkipsBoutsAndCalibration() {
        var t = LiveStepsTracker(policy: .init(counterIsStepMotionCounter: false))
        _ = feed(&t, [(0, 0), (1, 2), (2, 4)])      // 4 steps, far below a bout
        XCTAssertEqual(t.displayed(stored: 10, storedThroughTs: nil, dayStart: 0, ticksPerStep: 1.1), 14)
    }

    func testSparsePacketsStretchTheBoutGap() {
        var t = LiveStepsTracker()
        // A packet every 10 s while walking (20 ticks each): with a fixed 3 s gap every increment would be its
        // own short bout and nothing would ever count.
        _ = feed(&t, (0...6).map { ($0 * 10, $0 * 20) })
        XCTAssertGreaterThanOrEqual(t.effectiveGapSeconds, 15)
        XCTAssertEqual(t.ticks(startingAtOrAfter: 0), 120)
    }

    func testOldIncrementsArePruned() {
        var t = LiveStepsTracker(policy: .init(minBoutTicks: 1, retainSeconds: 100))
        _ = feed(&t, [(0, 0), (1, 2), (2, 4)])
        t.linkDropped()                              // settles the bout into `accepted`
        _ = t.ingest(counter: 4, ts: 500)
        XCTAssertTrue(t.accepted.isEmpty)
    }
}

final class LiveStepsLockstepTests: XCTestCase {
    func testSameCounterFits() {
        let r = LiveStepsLockstep.compare(liveTs: 100, liveCounter: 12_000, historyTs: 101, historyCounter: 12_003)
        XCTAssertEqual(r.difference, 3)
        XCTAssertTrue(r.consistent)
        XCTAssertEqual(r.seconds, 1)
    }

    func testWrapBetweenTheTwoStillFits() {
        let r = LiveStepsLockstep.compare(liveTs: 0, liveCounter: 65_534, historyTs: 2, historyCounter: 3)
        XCTAssertEqual(r.difference, 5)
        XCTAssertTrue(r.consistent)
    }

    func testAnotherCounterDoesNotFit() {
        XCTAssertFalse(LiveStepsLockstep.compare(liveTs: 0, liveCounter: 12_000, historyTs: 1, historyCounter: 40_000).consistent)
        XCTAssertFalse(LiveStepsLockstep.compare(liveTs: 0, liveCounter: 12_000, historyTs: 5, historyCounter: 11_900).consistent)
        // More than 4 a second plus slack.
        XCTAssertFalse(LiveStepsLockstep.compare(liveTs: 0, liveCounter: 0, historyTs: 2, historyCounter: 11).consistent)
    }

    func testLine() {
        let r = LiveStepsLockstep.compare(liveTs: 0, liveCounter: 10, historyTs: 1, historyCounter: 12)
        XCTAssertEqual(LiveStepsLockstep.line(r),
                       "Live steps lockstep: live 10, next history @57 12 1 s later, difference +2 - fits one counter")
    }
}
