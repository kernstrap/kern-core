import XCTest
@testable import StrandAnalytics

/// LOCAL PATCH tests for `ActivityRings`.
final class ActivityRingsTests: XCTestCase {

    func testExerciseThresholdUsesTheHeartRateReserve() {
        XCTAssertEqual(ActivityRings.exerciseBpm(maxHr: 195, restingHr: 55), 111)   // 55 + 0.4 × 140
    }

    func testWithoutARestingPulseTheThresholdIsAShareOfTheMaximum() {
        XCTAssertEqual(ActivityRings.exerciseBpm(maxHr: 190, restingHr: nil), 122)
        XCTAssertEqual(ActivityRings.exerciseBpm(maxHr: 190, restingHr: 200), 122)
    }

    func testAMinuteCountsFromTheThresholdUp() {
        let rings = ActivityRings.compute(activeKcal: 250, minuteBpm: [60, 110, 111, 140, 111.4], maxHr: 195,
                                          restingHr: 55, stepsByHour: [])
        XCTAssertEqual(rings.exerciseMinutes, 3)
        XCTAssertEqual(rings.exerciseBpm, 111)
    }

    func testAnHourCountsWithEnoughSteps() {
        var steps = [Int](repeating: 0, count: 24)
        steps[9] = 39
        steps[10] = 40
        steps[18] = 900
        let rings = ActivityRings.compute(activeKcal: nil, minuteBpm: [], maxHr: 195, restingHr: 55, stepsByHour: steps)
        XCTAssertEqual(rings.standHours, 2)
        XCTAssertEqual(rings.stoodInHour.enumerated().filter { $0.element }.map(\.offset), [10, 18])
        XCTAssertEqual(rings.moveKcal, 0)
    }

    func testFractionsAndClosedRings() {
        var steps = [Int](repeating: 100, count: 24)
        steps[0] = 0
        let rings = ActivityRings.compute(activeKcal: 500, minuteBpm: [Double](repeating: 130, count: 15), maxHr: 195,
                                          restingHr: 55, stepsByHour: steps,
                                          goals: .init(moveKcal: 400, exerciseMinutes: 30, standHours: 12))
        XCTAssertEqual(rings.moveFraction, 1.25, accuracy: 0.0001)
        XCTAssertEqual(rings.exerciseFraction, 0.5, accuracy: 0.0001)
        XCTAssertEqual(rings.standHours, 23)
        XCTAssertEqual(rings.closed, 2)
    }

    func testGoalsAreNeverZero() {
        let goals = ActivityRings.Goals(moveKcal: 0, exerciseMinutes: 0, standHours: -3)
        XCTAssertEqual(goals, .init(moveKcal: 1, exerciseMinutes: 1, standHours: 1))
    }
}
