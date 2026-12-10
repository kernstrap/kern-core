import XCTest
@testable import StrandAnalytics

// LOCAL PATCH: the personal Strain target and the ways to reach it.
final class KernStrainTargetTests: XCTestCase {

    private func days(_ values: [Double]) -> [Double] { values }

    func testFormulaModeIsTheChargePlanBand() {
        let t = KernStrainTarget.target(mode: .formula, charge: 62, history: Array(repeating: 30, count: 28))
        XCTAssertEqual(t?.band, KernChargePlan.effortTargetStored(charge: 62))
        XCTAssertNil(t?.personal)
        XCTAssertFalse(t?.fellBack ?? true)
    }

    func testNoChargeNoTarget() {
        XCTAssertNil(KernStrainTarget.target(mode: .personal, charge: nil, history: Array(repeating: 30, count: 28)))
    }

    func testTooFewDaysFallsBackToTheFormula() {
        let t = KernStrainTarget.target(mode: .personal, charge: 62, history: Array(repeating: 50, count: 13))
        XCTAssertEqual(t?.band, KernChargePlan.effortTargetStored(charge: 62))
        XCTAssertTrue(t?.fellBack ?? false)
    }

    func testHigherChargeAsksForABiggerDay() {
        let history = (0..<28).map { 20 + Double($0) * 2 }   // 20 … 74
        let low = KernStrainTarget.personal(charge: 10, history: history)!
        let high = KernStrainTarget.personal(charge: 90, history: history)!
        XCTAssertLessThan(low.band.upperBound, high.band.upperBound)
        XCTAssertLessThan(low.percentile, high.percentile)
    }

    func testQuietMonthIsLimitedBelowTheFormula() {
        let history = Array(repeating: 12.0, count: 28)
        let p = KernStrainTarget.personal(charge: 80, history: history)!
        XCTAssertTrue(p.quiet)
        XCTAssertTrue(p.limited)
        XCTAssertEqual(p.fromFormula, -KernStrainTarget.maxBelowFormula, accuracy: 0.001)
    }

    func testVeryActiveMonthIsLimitedAboveTheFormula() {
        let history = Array(repeating: 95.0, count: 28)
        let p = KernStrainTarget.personal(charge: 20, history: history)!
        XCTAssertFalse(p.quiet)
        XCTAssertEqual(p.fromFormula, KernStrainTarget.maxAboveFormula, accuracy: 0.001)
    }

    func testBandWidthFollowsTheSpreadWithinLimits() {
        let flat = KernStrainTarget.personal(charge: 50, history: Array(repeating: 50, count: 28))!
        XCTAssertEqual(flat.band.upperBound - flat.band.lowerBound, 2 * KernStrainTarget.minHalfWidth, accuracy: 0.001)
        let wide = KernStrainTarget.personal(charge: 50, history: (0..<28).map { Double($0) * 3.5 })!
        XCTAssertEqual(wide.band.upperBound - wide.band.lowerBound, 2 * KernStrainTarget.maxHalfWidth, accuracy: 0.001)
    }

    func testBandStaysOnTheAxis() {
        let p = KernStrainTarget.personal(charge: 100, history: Array(repeating: 99, count: 28))!
        XCTAssertLessThan(p.band.upperBound, 100)
        XCTAssertGreaterThanOrEqual(p.band.lowerBound, 0)
    }

    // MARK: ways

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testWaysReachTheTargetOnTheLoadAxis() {
        let walk = KernStrainTarget.Activity(sport: "Walking", start: now, minutes: 25, effort: 22, steps: 3000)
        let ways = KernStrainTarget.ways(current: 31, targetLow: 47, recent: [walk])
        XCTAssertEqual(ways.count, 1)
        let w = ways[0]
        XCTAssertGreaterThanOrEqual(31 + w.adds, 47 - 0.01)
        // One minute less would fall short.
        let short = StrainScorer.effortValue(load: StrainScorer.effortLoad(forEffortValue: 31)
                                              + walk.loadPerMinute * Double(w.minutes - 1))
        XCTAssertLessThan(short, 47)
        XCTAssertEqual(w.steps, Int((3000.0 / 25 * Double(w.minutes) / 100).rounded() * 100))
    }

    func testTheSameWorkoutAddsFewerPointsLaterInABigDay() {
        let run = KernStrainTarget.Activity(sport: "Running", start: now, minutes: 40, effort: 45, steps: nil)
        let quiet = StrainScorer.effortValue(load: StrainScorer.effortLoad(forEffortValue: 10) + run.loadPerMinute * 20) - 10
        let busy = StrainScorer.effortValue(load: StrainScorer.effortLoad(forEffortValue: 60) + run.loadPerMinute * 20) - 60
        XCTAssertGreaterThan(quiet, busy)
    }

    func testNoWaysOnceTheTargetIsReached() {
        let walk = KernStrainTarget.Activity(sport: "Walking", start: now, minutes: 25, effort: 22, steps: nil)
        XCTAssertTrue(KernStrainTarget.ways(current: 50, targetLow: 47, recent: [walk]).isEmpty)
    }

    func testOnePerSportMostRecentWalksFirstAndUnrealisticLeftOut() {
        let old = KernStrainTarget.Activity(sport: "Running", start: now.addingTimeInterval(-86_400 * 3), minutes: 30, effort: 40, steps: nil)
        let recentRun = KernStrainTarget.Activity(sport: "running", start: now, minutes: 35, effort: 38, steps: nil)
        let walk = KernStrainTarget.Activity(sport: "Walking", start: now.addingTimeInterval(-86_400), minutes: 25, effort: 22, steps: nil)
        let stroll = KernStrainTarget.Activity(sport: "Yoga", start: now, minutes: 10, effort: 3.5, steps: nil)
        let ways = KernStrainTarget.ways(current: 31, targetLow: 47, recent: [old, recentRun, walk, stroll])
        XCTAssertEqual(ways.map { $0.like.sport }, ["Walking", "running"])
    }
}
