import XCTest
@testable import StrandAnalytics

// LOCAL PATCH 202: an "N days" window holds N days, and a carried figure is not counted twice.
final class KernDayWindowTests: XCTestCase {

    func testAWeekIsSevenDaysAndThirtyIsThirty() {
        XCTAssertEqual(KernDayWindow.firstKey(endingOn: "2026-12-07", count: 7), "2026-12-01")
        XCTAssertEqual(KernDayWindow.keys(endingOn: "2026-12-07", count: 7).count, 7)
        XCTAssertEqual(KernDayWindow.firstKey(endingOn: "2026-12-07", count: 30), "2026-11-08")
        XCTAssertEqual(KernDayWindow.keys(endingOn: "2026-03-02", count: 3), ["2026-02-28", "2026-03-01", "2026-03-02"])
    }

    /// The window is counted on keys, so the night the clocks change (29 Mar and 25 Oct 2026 in Europe) cannot
    /// add or drop a day, as `now − N × 86 400` from a local midnight could.
    func testDaylightSavingInsideTheWindowKeepsTheCount() {
        XCTAssertEqual(KernDayWindow.keys(endingOn: "2026-04-05", count: 14).count, 14)
        XCTAssertEqual(KernDayWindow.firstKey(endingOn: "2026-04-05", count: 14), "2026-03-23")
        XCTAssertEqual(KernDayWindow.firstKey(endingOn: "2026-11-01", count: 30), "2026-10-03")
    }

    /// Today's resting pulse carried from last night (no night today yet, or before 04:00) is yesterday's value:
    /// it must not be counted as yesterday and again as today.
    func testACarriedFigureIsNotCountedTwice() {
        let rows = ["2026-12-01": 50.0, "2026-12-02": 52, "2026-12-03": 54, "2026-12-04": 51,
                    "2026-12-05": 49, "2026-12-06": 51]
        let carried = KernDayWindow.values(byDay: rows, endingOn: "2026-12-07", count: 7,
                                           shown: 51, shownDay: "2026-12-06")
        XCTAssertEqual(carried, [50, 52, 54, 51, 49, 51])
        // The old reading: six days before the end, then the shown figure as the seventh.
        let old = ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05", "2026-12-06"].compactMap { rows[$0] } + [51]
        XCTAssertEqual(old.count, 7, "yesterday counted twice")
    }

    func testTodaysOwnFigureIsTheLastDay() {
        let rows = ["2026-12-05": 49.0, "2026-12-06": 51, "2026-12-07": 60]
        XCTAssertEqual(KernDayWindow.values(byDay: rows, endingOn: "2026-12-07", count: 7, shown: 47), [49, 51, 47])
        XCTAssertEqual(KernDayWindow.values(byDay: rows, endingOn: "2026-12-07", count: 7), [49, 51, 60])
    }

    /// A steps average read at 08:00 ends on yesterday, so the morning's few hundred steps do not pull it down.
    func testAnAverageEndingYesterdayLeavesTodaysPartialDayOut() {
        let rows = ["2026-12-04": 1231.0, "2026-12-05": 1919, "2026-12-06": 322]
        XCTAssertEqual(KernDayWindow.values(byDay: rows, endingOn: "2026-12-05", count: 7), [1231, 1919])
    }

    func testAFigureFromOutsideTheWindowIsLeftOut() {
        XCTAssertEqual(KernDayWindow.values(byDay: [:], endingOn: "2026-12-07", count: 7, shown: 48, shownDay: "2026-11-20"), [])
    }
}
