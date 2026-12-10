import XCTest
@testable import StrandCore
import WhoopStore

/// The wearer's taps as the bounds of a detected night: only inside it, only inward, never below an hour.
final class SleepMarkBoundsTests: XCTestCase {
    private let h = 3_600

    func testABedtimeTapLaterThanTheDetectedStartMovesTheStart() {
        // Detected from 2 am (awake in bed) to 11 am; "going to sleep" tapped at 4 am.
        let b = SleepMarkBounds.bounds(start: 2 * h, end: 11 * h, bedtimes: [4 * h], wakes: [])
        XCTAssertEqual(b?.start, 4 * h)
        XCTAssertEqual(b?.end, 11 * h)
    }

    func testAWakeTapBeforeTheDetectedEndMovesTheEnd() {
        let b = SleepMarkBounds.bounds(start: 0, end: 9 * h, bedtimes: [], wakes: [7 * h])
        XCTAssertEqual(b?.start, 0)
        XCTAssertEqual(b?.end, 7 * h)
    }

    func testTapsOutsideTheNightOrOnTheWrongHalfChangeNothing() {
        XCTAssertNil(SleepMarkBounds.bounds(start: 0, end: 8 * h, bedtimes: [-h], wakes: [9 * h]), "outside")
        XCTAssertNil(SleepMarkBounds.bounds(start: 0, end: 8 * h, bedtimes: [6 * h], wakes: [h]),
                     "a bedtime late in the night or a wake early in it is no bound for this night")
    }

    func testANightIsNeverCutBelowAnHour() {
        XCTAssertNil(SleepMarkBounds.bounds(start: 0, end: 2 * h, bedtimes: [h - 60], wakes: [h + 60]))
    }

    func testSeveralTapsTakeTheLatestBedtimeAndTheEarliestWake() {
        let b = SleepMarkBounds.bounds(start: 0, end: 10 * h, bedtimes: [h, 2 * h], wakes: [8 * h, 9 * h])
        XCTAssertEqual(b?.start, 2 * h)
        XCTAssertEqual(b?.end, 8 * h)
    }

    // LOCAL PATCH 144: the bounds are applied to the detected night, which stays detected.
    func testABoundedNightStaysADetectedNightWithClippedStages() {
        let stages = #"[{"stage":"wake","start":\#(2 * h),"end":\#(4 * h)},{"stage":"light","start":\#(4 * h),"end":\#(11 * h)}]"#
        let night = CachedSleepSession(startTs: 2 * h, endTs: 11 * h, efficiency: 0.8, restingHr: 50,
                                       avgHrv: 60, stagesJSON: stages)
        let b = SleepMarkBounds.bounded(night, bedtimes: [4 * h], wakes: [])
        XCTAssertEqual(b?.startTs, 2 * h, "the detected key stays, so the next pass finds the same row")
        XCTAssertEqual(b?.effectiveStartTs, 4 * h)
        XCTAssertEqual(b?.endTs, 11 * h)
        XCTAssertEqual(b?.userEdited, false, "not frozen: the end keeps following the data")
        XCTAssertNotEqual(b?.stagesJSON, stages)
    }

    func testAnEditedNightOrNoMarkLeavesTheNightAlone() {
        let night = CachedSleepSession(startTs: 0, endTs: 8 * h, efficiency: nil, restingHr: nil, avgHrv: nil,
                                       stagesJSON: nil)
        XCTAssertNil(SleepMarkBounds.bounded(night, bedtimes: [], wakes: []))
        let edited = CachedSleepSession(startTs: 0, endTs: 8 * h, efficiency: nil, restingHr: nil, avgHrv: nil,
                                        stagesJSON: nil, userEdited: true)
        XCTAssertNil(SleepMarkBounds.bounded(edited, bedtimes: [h], wakes: []))
    }
}
