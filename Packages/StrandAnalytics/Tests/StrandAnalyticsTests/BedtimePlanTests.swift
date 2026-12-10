import XCTest
@testable import StrandAnalytics

/// LOCAL PATCH tests for `BedtimePlan`.
final class BedtimePlanTests: XCTestCase {

    func testBedtimeLeavesRoomForTheNeedAndFallingAsleep() {
        let alarm = 1_795_161_600
        XCTAssertEqual(BedtimePlan.bedtime(beforeAlarm: alarm, needMinutes: 480), alarm - (480 + 15) * 60)
    }

    func testDebtIsTheShortfallOfTheLastSevenNights() {
        XCTAssertEqual(BedtimePlan.debtMinutes(needMinutes: 480, sleptMinutes: [362, 406]), 192)
    }

    func testALongNightPaysAShortOneBackAndDebtIsNeverNegative() {
        XCTAssertEqual(BedtimePlan.debtMinutes(needMinutes: 480, sleptMinutes: [420, 540]), 0)
        XCTAssertEqual(BedtimePlan.debtMinutes(needMinutes: 480, sleptMinutes: [600, 600]), 0)
        XCTAssertEqual(BedtimePlan.debtMinutes(needMinutes: 480, sleptMinutes: []), 0)
    }

    func testOnlyTheLastSevenNightsCount() {
        XCTAssertEqual(BedtimePlan.debtMinutes(needMinutes: 480, sleptMinutes: [0, 0] + [Double](repeating: 450, count: 7)), 210)
    }
}
