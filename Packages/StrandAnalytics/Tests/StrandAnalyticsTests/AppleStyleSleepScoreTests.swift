import XCTest
@testable import StrandAnalytics

/// LOCAL PATCH tests for `AppleStyleSleepScore`.
final class AppleStyleSleepScoreTests: XCTestCase {
    /// 20 Nov 2026 as Apple Health scored it: 43 + 30 + 7 = 80, asleep 42 minutes before the average.
    func testTheEarlierNightTheCurvesWereFittedTo() {
        let result = AppleStyleSleepScore.score(asleepMinutes: 407, awakeDuringSleepMinutes: 23,
                                                bedtimeMinutes: 140, priorBedtimeMinutes: [Double](repeating: 182, count: 13))
        XCTAssertEqual(result.duration, 43)
        XCTAssertEqual(result.bedtime, 30)
        XCTAssertEqual(result.interruptions, 7)
        XCTAssertEqual(result.total, 80)
        XCTAssertEqual(result.band, "OK")
    }

    /// 21 Nov 2026 as Apple Health scored it: 34 + 9 + 16 = 59, average bedtime 02:59, asleep at 04:50.
    func testTheNightTheCurvesWereFittedTo() {
        let prior = [Double](repeating: 179, count: 13)
        let result = AppleStyleSleepScore.score(asleepMinutes: 362, awakeDuringSleepMinutes: 7,
                                                bedtimeMinutes: 290, priorBedtimeMinutes: prior)
        XCTAssertEqual(result.duration, 34)
        XCTAssertEqual(result.bedtime, 9)
        XCTAssertEqual(result.interruptions, 16)
        XCTAssertEqual(result.total, 59)
        XCTAssertEqual(result.band, "Low")
        XCTAssertEqual(result.bedtimeDeviationMinutes ?? 0, 111, accuracy: 0.001)
    }

    func testAFullNightOnTimeWithoutWakingScoresOneHundred() {
        let result = AppleStyleSleepScore.score(asleepMinutes: 500, awakeDuringSleepMinutes: 0,
                                                bedtimeMinutes: 1_430, priorBedtimeMinutes: [1_420, 1_435, 5, 1_425])
        XCTAssertEqual(result.total, 100)
        XCTAssertEqual(result.band, "Very High")
    }

    func testBedtimesEitherSideOfMidnightAverageToMidnight() {
        XCTAssertEqual(AppleStyleSleepScore.circularMean([1_410, 30]) ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(AppleStyleSleepScore.circularDifference(20, 1_430), 30, accuracy: 0.001)
        XCTAssertEqual(AppleStyleSleepScore.circularDifference(1_430, 20), -30, accuracy: 0.001)
    }

    func testWithTooFewEarlierNightsTheOtherTwoPartsCarryTheScore() {
        let result = AppleStyleSleepScore.score(asleepMinutes: 480, awakeDuringSleepMinutes: 0,
                                                bedtimeMinutes: 60, priorBedtimeMinutes: [50, 70])
        XCTAssertNil(result.bedtime)
        XCTAssertEqual(result.total, 100)
    }

    func testOnlyTheLastThirteenNightsCount() {
        let prior = [Double](repeating: 600, count: 10) + [Double](repeating: 60, count: 13)
        let result = AppleStyleSleepScore.score(asleepMinutes: 480, awakeDuringSleepMinutes: 0,
                                                bedtimeMinutes: 60, priorBedtimeMinutes: prior)
        XCTAssertEqual(result.bedtime, 30)
    }

    func testTwoHoursFortyLateScoresNoBedtimePoints() {
        let result = AppleStyleSleepScore.score(asleepMinutes: 480, awakeDuringSleepMinutes: 50,
                                                bedtimeMinutes: 220, priorBedtimeMinutes: [60, 60, 60])
        XCTAssertEqual(result.bedtime, 0)
        XCTAssertEqual(result.interruptions, 0)
        XCTAssertEqual(result.total, 50)
    }

    func testTheFourthNightHealthScored() {
        // 24 Nov 2026: 6 h 1 m asleep, 51 m later than a 03:16 average. Health: duration 33, bedtime 22.
        let result = AppleStyleSleepScore.score(asleepMinutes: 361, awakeDuringSleepMinutes: 24, wakeUps: 12,
                                                bedtimeMinutes: 248, priorBedtimeMinutes: [196.5, 196.5, 196.5])
        XCTAssertEqual(result.duration, 33)
        XCTAssertEqual(result.bedtime, 22)
        XCTAssertEqual(result.interruptions, 7)
        // 21 Nov: 6 h 2 m scored 34, 1 h 51 m late scored 9. 20 Nov: 6 h 47 m scored 43.
        XCTAssertEqual(AppleStyleSleepScore.score(asleepMinutes: 362, awakeDuringSleepMinutes: 0, bedtimeMinutes: 307.5,
                                                  priorBedtimeMinutes: [196.5, 196.5, 196.5]).bedtime, 9)
        XCTAssertEqual(AppleStyleSleepScore.score(asleepMinutes: 362, awakeDuringSleepMinutes: 0, bedtimeMinutes: nil,
                                                  priorBedtimeMinutes: []).duration, 34)
        XCTAssertEqual(AppleStyleSleepScore.score(asleepMinutes: 407, awakeDuringSleepMinutes: 0, bedtimeMinutes: nil,
                                                  priorBedtimeMinutes: []).duration, 43)
    }

    // LOCAL PATCH 146: 29 Nov 2026, asleep at 23:34, 4 h 2 m earlier than a 03:36 average. Health: bedtime 24,
    // the same as 2 h 1 m early on 22 Nov, so early costs at most 6.
    func testTheFifthNightHealthScoredEarlyStopsCostingAtSix() {
        let prior = [Double](repeating: 215.9, count: 13)
        XCTAssertEqual(AppleStyleSleepScore.score(asleepMinutes: 482, awakeDuringSleepMinutes: 48, wakeUps: 16,
                                                  bedtimeMinutes: 1_414, priorBedtimeMinutes: prior).bedtime, 24)
        XCTAssertEqual(AppleStyleSleepScore.score(asleepMinutes: 482, awakeDuringSleepMinutes: 0,
                                                  bedtimeMinutes: 215.9 - 121, priorBedtimeMinutes: prior).bedtime, 24,
                       "22 Nov: 2 h 1 m early")
        XCTAssertEqual(AppleStyleSleepScore.score(asleepMinutes: 482, awakeDuringSleepMinutes: 0,
                                                  bedtimeMinutes: 215.9 - 42, priorBedtimeMinutes: prior).bedtime, 30,
                       "20 Nov: 42 m early is free")
    }
}
