import XCTest
@testable import StrandAnalytics

// LOCAL PATCH: the sleep need that moves with debt, effort and naps.
final class KernSleepNeedTests: XCTestCase {

    private func nights(_ minutes: [Double?]) -> [(day: String, sleptMin: Double?)] {
        minutes.enumerated().map { (day: String(format: "2026-11-%02d", $0.offset + 1), sleptMin: $0.element) }
    }

    func testRestedOrdinaryDayIsTheUsualNeed() {
        let b = KernSleepNeed.breakdown(usualMin: 480, nightsBefore: nights([480, 500, 490]),
                                        effortBefore: 20, napMinBefore: 0)
        XCTAssertEqual(b.debtMin, 0)
        XCTAssertEqual(b.effortMin, 0)
        XCTAssertEqual(b.totalMin, 480)
    }

    func testShortNightsAddTheCarriedDebt() {
        // One night 60 min short: 0.55 × 60 = 33 min carried.
        let b = KernSleepNeed.breakdown(usualMin: 480, nightsBefore: nights([420]),
                                        effortBefore: nil, napMinBefore: 0)
        XCTAssertEqual(b.debtMin, 33, accuracy: 0.05)
        XCTAssertEqual(b.totalMin, 513, accuracy: 0.05)
    }

    func testDebtIsCapped() {
        let b = KernSleepNeed.breakdown(usualMin: 480, nightsBefore: nights(Array(repeating: 240, count: 10)),
                                        effortBefore: nil, napMinBefore: 0)
        XCTAssertEqual(b.debtMin, KernSleepNeed.maxDebtMin)
    }

    func testMissingNightsAreSkippedNotCountedAsNoSleep() {
        let b = KernSleepNeed.breakdown(usualMin: 480, nightsBefore: nights([nil, 0, 485]),
                                        effortBefore: nil, napMinBefore: 0)
        XCTAssertEqual(b.debtMin, 0)
    }

    func testEffortAddsUpToFortyFiveMinutes() {
        XCTAssertEqual(KernSleepNeed.effortMinutes(nil), 0)
        XCTAssertEqual(KernSleepNeed.effortMinutes(33), 0)
        XCTAssertEqual(KernSleepNeed.effortMinutes(66.5), 22.5, accuracy: 0.05)
        XCTAssertEqual(KernSleepNeed.effortMinutes(100), 45)
        XCTAssertEqual(KernSleepNeed.effortMinutes(140), 45)
    }

    func testNapsComeOffMinuteForMinute() {
        let b = KernSleepNeed.breakdown(usualMin: 480, nightsBefore: [], effortBefore: 100, napMinBefore: 30)
        XCTAssertEqual(b.totalMin, 495)
    }

    func testTotalIsHeldInRange() {
        XCTAssertEqual(KernSleepNeed.breakdown(usualMin: 480, nightsBefore: [], effortBefore: nil,
                                               napMinBefore: 400).totalMin, KernSleepNeed.minTotalMin)
        XCTAssertEqual(KernSleepNeed.breakdown(usualMin: 620, nightsBefore: nights([300, 300]),
                                               effortBefore: 100, napMinBefore: 0).totalMin, KernSleepNeed.maxTotalMin)
    }

    /// The debt is measured against the usual need, never against the moved one.
    func testDebtReadsTheUsualNeed() {
        let b = KernSleepNeed.breakdown(usualMin: 480, nightsBefore: nights([480]),
                                        effortBefore: 100, napMinBefore: 0)
        XCTAssertEqual(b.debtMin, 0)
        XCTAssertEqual(b.totalMin, 525)
    }
}
