import XCTest
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH 88 tests for `PhoneUse`.
final class PhoneUseTests: XCTestCase {
    private let t0 = 1_795_656_000

    private func session(_ start: Int, _ minutes: Int) -> SleepSession {
        let end = start + minutes * 60
        return SleepSession(start: start, end: end, efficiency: 1,
                            stages: [StageSegment(start: start, end: end, stage: "light")],
                            restingHR: 55, avgHRV: 60)
    }

    func testIntervalsPairUnlocksWithLocks() {
        let events: [(ts: Int, kind: String)] = [
            (t0 + 600, PhoneUse.lockedKind), (t0, PhoneUse.unlockedKind),          // out of order
            (t0 + 900, PhoneUse.unlockedKind), (t0 + 1_000, PhoneUse.unlockedKind), // unlock twice
            (t0 + 1_200, PhoneUse.lockedKind), (t0 + 1_300, PhoneUse.lockedKind),   // stray lock
            (t0 + 1_400, "WRIST_OFF")
        ]
        let got = PhoneUse.unlockedIntervals(events)
        XCTAssertEqual(got.map(\.start), [t0, t0 + 900, t0 + 1_000])
        XCTAssertEqual(got.map(\.end), [t0 + 600, t0 + 1_000, t0 + 1_200])
    }

    func testAnUnlockNeverClosedCountsTenMinutes() {
        // LOCAL PATCH 139: the app stopped seeing the phone; it was not three hours of use.
        let got = PhoneUse.unlockedIntervals([(t0, PhoneUse.unlockedKind)])
        XCTAssertEqual(got.first?.end, t0 + 10 * 60)
        let late = PhoneUse.unlockedIntervals([(t0, PhoneUse.unlockedKind), (t0 + 9 * 3_600, PhoneUse.unlockedKind)])
        XCTAssertEqual(late.first?.end, t0 + 10 * 60)
    }

    func testAnUnlockClosedWithinThreeHoursKeepsItsLength() {
        let got = PhoneUse.unlockedIntervals([(t0, PhoneUse.unlockedKind), (t0 + 69 * 60, PhoneUse.lockedKind)])
        XCTAssertEqual(got.first?.end, t0 + 69 * 60)
    }

    func testAnUnseenLockAtBedtimeDoesNotMoveTheStartByHours() {
        // 28-29 Nov 2026: unlocked 23:04:50, nothing more seen until 08:11; the night began about 23:43.
        let got = PhoneUse.unlockedIntervals([(t0, PhoneUse.unlockedKind),
                                              (t0 + 9 * 3_600, PhoneUse.unlockedKind)])
        let night = session(t0 + 5 * 60, 480)
        let kept = PhoneUse.apply([night], unlocked: got).kept
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept.first?.start, t0 + 10 * 60)
    }

    func testALockAndUnlockInOneSecondOpenNothing() {
        // 26 Nov 2026: locked and unlocked at 05:22:23, then asleep until 10:52.
        let events: [(ts: Int, kind: String)] = [
            (t0, PhoneUse.unlockedKind), (t0 + 180, PhoneUse.unlockedKind), (t0 + 180, PhoneUse.lockedKind)
        ]
        let got = PhoneUse.unlockedIntervals(events)
        XCTAssertEqual(got.map(\.start), [t0])
        XCTAssertEqual(got.map(\.end), [t0 + 180])
        let night = session(t0 + 180 + 3 * 60, 327)
        XCTAssertEqual(PhoneUse.apply([night], unlocked: got).kept.count, 1)
    }

    func testASessionMostlyOnThePhoneIsDropped() {
        // Netflix in bed: unlocked 02:26 to 03:30 of an 85-minute stretch.
        let s = session(t0, 85)
        let result = PhoneUse.apply([s], unlocked: [(t0 - 600, t0 + 64 * 60)])
        XCTAssertTrue(result.kept.isEmpty)
        XCTAssertEqual(result.awake.map(\.start), [t0])
    }

    func testAGlanceAtTheClockIsMarkedAwakeAndTheNightKept() {
        let s = session(t0, 420)
        let glance = (start: t0 + 200 * 60, end: t0 + 202 * 60)
        let result = PhoneUse.apply([s], unlocked: [glance, (t0 + 300 * 60, t0 + 300 * 60 + 10)])  // 10 s: ignored
        XCTAssertEqual(result.kept.count, 1)
        let night = result.kept[0]
        XCTAssertEqual(night.start, s.start)
        XCTAssertEqual(night.end, s.end)
        let wakes = night.stages.filter { $0.stage == "wake" }
        XCTAssertEqual(wakes.count, 1)
        XCTAssertEqual(wakes.first?.start, glance.start)
        XCTAssertEqual(wakes.first?.end, glance.end)
        XCTAssertEqual(night.efficiency, 418.0 / 420.0, accuracy: 1e-9)
    }

    func testNoEventsChangeNothing() {
        let s = session(t0, 300)
        let result = PhoneUse.apply([s], unlocked: [])
        XCTAssertEqual(result.kept.count, 1)
        XCTAssertEqual(result.kept[0].stages.count, 1)
    }

    // LOCAL PATCH 137: 28 Nov 2026, unlocks from 03:33, locked 03:59:13, the night began 03:38.
    func testPhoneUseAtBedtimeMovesTheStartToTheLock() {
        let night = session(t0, 450)
        let unlocked = PhoneUse.unlockedIntervals([
            (t0 - 300, PhoneUse.unlockedKind), (t0 + 60, PhoneUse.unlockedKind),
            (t0 + 1_140, PhoneUse.unlockedKind), (t0 + 1_260, PhoneUse.lockedKind)
        ])
        let kept = PhoneUse.apply([night], unlocked: unlocked).kept
        XCTAssertEqual(kept.first?.start, t0 + 1_260)
        XCTAssertEqual(kept.first?.end, night.end)
        XCTAssertEqual(kept.first?.stages.first?.start, t0 + 1_260)
    }

    func testPhoneUseAtTheEndMovesTheEndToTheUnlock() {
        let night = session(t0, 450)
        let unlocked = [(start: night.end - 900, end: night.end + 600)]
        let kept = PhoneUse.apply([night], unlocked: unlocked).kept
        XCTAssertEqual(kept.first?.start, t0)
        XCTAssertEqual(kept.first?.end, night.end - 900)
    }

    func testAMidNightCheckLeavesTheBoundsAlone() {
        let night = session(t0, 450)
        let kept = PhoneUse.apply([night], unlocked: [(start: t0 + 7_200, end: t0 + 7_300)]).kept
        XCTAssertEqual(kept.first?.start, t0)
        XCTAssertEqual(kept.first?.end, night.end)
        XCTAssertLessThan(kept.first?.efficiency ?? 1, 1)
    }

    // LOCAL PATCH 140
    func testPhoneTimeEndsWhereTheStrapHasTheWearerAsleep() {
        // Awake 30 min, then asleep: an inferred 3-hour stretch ends where the asleep run began.
        let band = (0..<(3 * 3_600)).map { (ts: t0 + $0, state: $0 < 1_800 ? 0 : 2) }
        let got = PhoneUse.clippedBySleep([(t0, t0 + 3 * 3_600)], band: band)
        XCTAssertEqual(got.map(\.start), [t0])
        XCTAssertEqual(got.map(\.end), [t0 + 1_800])
    }

    func testShortDozesAndNoBandLeaveTheStretchAlone() {
        // Asleep only 5 min at a time: not a witness.
        let band = (0..<3_600).map { (ts: t0 + $0, state: ($0 / 300) % 2 == 0 ? 2 : 0) }
        XCTAssertEqual(PhoneUse.clippedBySleep([(t0, t0 + 3_600)], band: band).map(\.end), [t0 + 3_600])
        XCTAssertEqual(PhoneUse.clippedBySleep([(t0, t0 + 3_600)], band: []).map(\.end), [t0 + 3_600])
    }

    func testAStretchThatBeginsAsleepIsDropped() {
        let band = (0..<3_600).map { (ts: t0 + $0, state: 2) }
        XCTAssertTrue(PhoneUse.clippedBySleep([(t0, t0 + 3_600)], band: band).isEmpty)
    }

    // LOCAL PATCH 154: 1 Dec 2026, unlocked at 09:50 and still unlocked, the band asleep until 10:22.
    func testWitnessedStretchesAreOnlyTheOnesTheAppSaw() {
        let events: [(ts: Int, kind: String)] = [
            (t0, PhoneUse.unlockedKind), (t0 + 840, PhoneUse.lockedKind),          // seen end to end
            (t0 + 2_000, PhoneUse.unlockedKind), (t0 + 9_000, PhoneUse.unlockedKind), // lock missed
            (t0 + 9_000 + 4 * 3_600, PhoneUse.lockedKind),                          // closed too late
            (t0 + 30_000, PhoneUse.unlockedKind)                                    // still open
        ]
        let got = PhoneUse.witnessedIntervals(events, now: t0 + 32_400)
        XCTAssertEqual(got.map(\.start), [t0, t0 + 30_000])
        XCTAssertEqual(got.map(\.end), [t0 + 840, t0 + 32_400])
        // An unlock open for more than three hours at `now` was not seen.
        XCTAssertEqual(PhoneUse.witnessedIntervals(events, now: t0 + 30_000 + 4 * 3_600).count, 1)
    }

    func testAnOpenUnlockAtTheEndEndsTheNightWhateverTheBandSays() {
        let night = session(t0, 500)                                 // 02:02 → 10:22
        let unlock = night.end - 32 * 60                             // 09:50
        let events: [(ts: Int, kind: String)] = [(unlock, PhoneUse.unlockedKind)]
        let band = (0..<(night.end - t0 + 60)).map { (ts: t0 + $0, state: 2) }
        let clipped = PhoneUse.clippedBySleep(PhoneUse.unlockedIntervals(events), band: band)
        // Before: the unclosed unlock counted ten minutes inside the night, and the end stayed at 10:22.
        XCTAssertEqual(PhoneUse.apply([night], unlocked: clipped).kept.first?.end, night.end)
        let kept = PhoneUse.apply([night], unlocked: clipped,
                                  witnessed: PhoneUse.witnessedIntervals(events, now: night.end + 600)).kept
        XCTAssertEqual(kept.first?.start, t0)
        XCTAssertEqual(kept.first?.end, unlock)
        // Once locked, the same stretch still ends the night there.
        let locked = events + [(night.end + 1_800, PhoneUse.lockedKind)]
        let later = PhoneUse.apply([night], unlocked: [],
                                   witnessed: PhoneUse.witnessedIntervals(locked, now: night.end + 7_200)).kept
        XCTAssertEqual(later.first?.end, unlock)
    }

    func testAWitnessedCheckInTheNightOrAMissedLockLeavesTheEnd() {
        let night = session(t0, 500)
        // 08:56 to 09:10, back to sleep: not at the end.
        let check: [(ts: Int, kind: String)] = [(t0 + 24_000, PhoneUse.unlockedKind), (t0 + 24_840, PhoneUse.lockedKind)]
        let kept = PhoneUse.apply([night], unlocked: [],
                                  witnessed: PhoneUse.witnessedIntervals(check, now: night.end + 600)).kept
        XCTAssertEqual(kept.first?.end, night.end)
        // An unlock whose lock was missed (the next event is an unlock after the night) is not witnessed.
        let missed: [(ts: Int, kind: String)] = [(night.end - 3_600, PhoneUse.unlockedKind),
                                                 (night.end + 1_800, PhoneUse.unlockedKind)]
        XCTAssertTrue(PhoneUse.witnessedIntervals(missed, now: night.end + 1_800 + 4 * 3_600).isEmpty)
    }

    // LOCAL PATCH 155: from the sighting era, a stretch lasts only while the app kept seeing the phone.
    func testALockNoticedHoursLateEndsTheStretchAtTheLastSighting() {
        let t = PhoneUse.heartbeatEra + 86_400        // a later night
        let events: [(ts: Int, kind: String)] = [
            (t, PhoneUse.unlockedKind),                                 // 07:00, checks the time
            (t + 70 * 60, PhoneUse.lockedKind)                          // noticed at 08:10
        ]
        XCTAssertTrue(PhoneUse.witnessedIntervals(events, now: t + 3 * 3_600).isEmpty)
        // Seen every few minutes for 25 min, then the lock: the whole stretch counts.
        let used = [(t, PhoneUse.unlockedKind)] + (1...6).map { (t + $0 * 240, PhoneUse.stillUnlockedKind) }
            + [(t + 25 * 60, PhoneUse.lockedKind)]
        XCTAssertEqual(PhoneUse.witnessedIntervals(used, now: t + 3 * 3_600).map(\.end), [t + 25 * 60])
        // Still unlocked at `now`, last seen 4 min ago.
        let open = Array(used.dropLast())
        XCTAssertEqual(PhoneUse.witnessedIntervals(open, now: t + 6 * 240 + 240).map(\.end), [t + 6 * 240 + 240])
        // Seen again after a long silence: two stretches, the gap not counted.
        let gap = [(t, PhoneUse.unlockedKind), (t + 240, PhoneUse.stillUnlockedKind),
                   (t + 3_600, PhoneUse.stillUnlockedKind), (t + 3_840, PhoneUse.lockedKind)]
        let got = PhoneUse.witnessedIntervals(gap, now: t + 3 * 3_600)
        XCTAssertEqual(got.map(\.start), [t, t + 3_600])
        XCTAssertEqual(got.map(\.end), [t + 240, t + 3_840])
    }
}
