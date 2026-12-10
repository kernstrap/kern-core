import XCTest
@testable import StrandAnalytics

// LOCAL PATCH 131: the Charge → Effort target and bedtime rules.
final class KernChargePlanTests: XCTestCase {

    func testTargetFollowsChargeThroughUpstreamMiddles() throws {
        // Upstream band middles: 16 at the top band, 12 in the middle one, 7 at the bottom.
        let high = try XCTUnwrap(KernChargePlan.effortTarget21(charge: 83))
        XCTAssertEqual((high.lowerBound + high.upperBound) / 2, 16, accuracy: 0.1)
        let mid = try XCTUnwrap(KernChargePlan.effortTarget21(charge: 50))
        XCTAssertEqual((mid.lowerBound + mid.upperBound) / 2, 11.5, accuracy: 0.1)
        let low = try XCTUnwrap(KernChargePlan.effortTarget21(charge: 17))
        XCTAssertEqual((low.lowerBound + low.upperBound) / 2, 7, accuracy: 0.1)
    }

    func testTargetIsMonotonicAndInsideTheScale() throws {
        var previous = -1.0
        for c in stride(from: 0.0, through: 100.0, by: 5) {
            let t = try XCTUnwrap(KernChargePlan.effortTarget21(charge: c))
            XCTAssertGreaterThanOrEqual(t.lowerBound, 0)
            XCTAssertLessThanOrEqual(t.upperBound, 21)
            XCTAssertGreaterThan(t.lowerBound, previous)
            previous = t.lowerBound
        }
        XCTAssertNil(KernChargePlan.effortTarget21(charge: nil))
        XCTAssertNil(KernChargePlan.effortTarget21(charge: .nan))
    }

    func testStoredAxis() throws {
        let t21 = try XCTUnwrap(KernChargePlan.effortTarget21(charge: 72))
        let stored = try XCTUnwrap(KernChargePlan.effortTargetStored(charge: 72))
        XCTAssertEqual(stored.lowerBound, t21.lowerBound * 100 / 21, accuracy: 1e-9)
        XCTAssertEqual(stored.upperBound, t21.upperBound * 100 / 21, accuracy: 1e-9)
    }

    func testAdvice() {
        XCTAssertEqual(KernChargePlan.advice(charge: 20), "keep it easy today")
        XCTAssertEqual(KernChargePlan.advice(charge: 50), "a steady day")
        XCTAssertEqual(KernChargePlan.advice(charge: 80), "ready for a hard day")
    }

    func testBedtimeAfterLowMornings() {
        XCTAssertEqual(KernChargePlan.bedtimeEarlierMinutes(charges: []), 0)
        XCTAssertEqual(KernChargePlan.bedtimeEarlierMinutes(charges: [80, 20]), 0)
        XCTAssertEqual(KernChargePlan.bedtimeEarlierMinutes(charges: [80, 20, 30]), 20)
        XCTAssertEqual(KernChargePlan.bedtimeEarlierMinutes(charges: [20, 20, 30]), 30)
        // A day without a Charge breaks the run.
        XCTAssertEqual(KernChargePlan.bedtimeEarlierMinutes(charges: [20, nil, 30]), 0)
        // The newest day must itself be low.
        XCTAssertEqual(KernChargePlan.bedtimeEarlierMinutes(charges: [20, 20, 70]), 0)
    }
}
