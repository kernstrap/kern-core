import XCTest
@testable import StrandAnalytics

// LOCAL PATCH 130: the day-to-day resting-energy nudge.
final class KernRestingAdjustmentTests: XCTestCase {
    private let profile = UserProfile(weightKg: 80, heightCm: 180, age: 30, sex: "male")
    private var bmr: Double { Calories.bmrKcalPerDay(profile: profile) ?? 0 }

    func testBaselineNeedsFiveNightsAndTakesTheMedianOfTheLast28() {
        XCTAssertNil(KernRestingAdjustment.baseline(prior: [50, 51, 52, 53]))
        XCTAssertEqual(KernRestingAdjustment.baseline(prior: [50, 52, 51, 49, 53]), 51)
        // Older nights beyond 28 are left out: 30 nights of 70 then 28 of 50 read 50.
        XCTAssertEqual(KernRestingAdjustment.baseline(prior: Array(repeating: 70, count: 30)
                                                       + Array(repeating: 50, count: 28)), 50)
    }

    func testHeartRateAndSkinTemperatureAddUp() throws {
        let f = try XCTUnwrap(KernRestingAdjustment.fraction(restingHr: 53, baselineHr: 50, skinDeviationC: 0.5))
        XCTAssertEqual(f, 0.008 * 3 + 0.04 * 0.5, accuracy: 1e-9)
        let hrOnly = try XCTUnwrap(KernRestingAdjustment.fraction(restingHr: 48, baselineHr: 50, skinDeviationC: nil))
        XCTAssertEqual(hrOnly, -0.016, accuracy: 1e-9)
        let skinOnly = try XCTUnwrap(KernRestingAdjustment.fraction(restingHr: 55, baselineHr: nil, skinDeviationC: -0.3))
        XCTAssertEqual(skinOnly, -0.012, accuracy: 1e-9)
    }

    func testNothingToJudgeKeepsThePlainFigure() {
        XCTAssertNil(KernRestingAdjustment.fraction(restingHr: nil, baselineHr: 50, skinDeviationC: nil))
        XCTAssertNil(KernRestingAdjustment.fraction(restingHr: 52, baselineHr: nil, skinDeviationC: nil))
        XCTAssertNil(KernRestingAdjustment.fraction(restingHr: nil, baselineHr: nil, skinDeviationC: .nan))
    }

    func testClampedToSixPercentEitherWay() {
        XCTAssertEqual(KernRestingAdjustment.fraction(restingHr: 80, baselineHr: 50, skinDeviationC: 2), 0.06)
        XCTAssertEqual(KernRestingAdjustment.fraction(restingHr: 40, baselineHr: 50, skinDeviationC: -2), -0.06)
    }

    func testEngineMovesBasalButLeavesTheStrapsActiveEnergyAlone() throws {
        func day(_ adjustment: Double?) -> EnergyEngine.DayInputs {
            .init(day: "2026-11-25", strapTotalKcal: 2_600, strapCoverageSeconds: 86_400,
                  strapActiveKcal: 500, restingAdjustment: adjustment)
        }
        let plain = EnergyEngine.summarize(day(nil), profile: profile)
        let warm = EnergyEngine.summarize(day(0.03), profile: profile)
        XCTAssertEqual(try XCTUnwrap(plain.basalBurnedSoFar), bmr, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(warm.basalBurnedSoFar), bmr * 1.03, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(warm.estimatedBMR24h), bmr * 1.03, accuracy: 0.01)
        XCTAssertEqual(warm.activeBurnedSoFar, plain.activeBurnedSoFar)
        // An out-of-range value from a caller is clamped, never applied as given.
        let wild = EnergyEngine.summarize(day(0.5), profile: profile)
        XCTAssertEqual(try XCTUnwrap(wild.basalBurnedSoFar), bmr * 1.06, accuracy: 0.01)
    }

    func testLegacyStrapTotalTakesBasalOutAtThePlainRate() throws {
        // Without the hourly split the active half is the total minus the basal the bucket model priced in,
        // which was the plain BMR. Nudging basal must not eat into active energy.
        func day(_ adjustment: Double?) -> EnergyEngine.DayInputs {
            .init(day: "2026-11-25", strapTotalKcal: 2_600, strapCoverageSeconds: 86_400,
                  restingAdjustment: adjustment)
        }
        let plain = EnergyEngine.summarize(day(nil), profile: profile)
        let warm = EnergyEngine.summarize(day(0.04), profile: profile)
        XCTAssertEqual(try XCTUnwrap(warm.activeBurnedSoFar), try XCTUnwrap(plain.activeBurnedSoFar), accuracy: 0.01)
    }
}
