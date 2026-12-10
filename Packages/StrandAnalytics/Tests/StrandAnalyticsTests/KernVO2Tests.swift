import XCTest
@testable import StrandAnalytics

// LOCAL PATCH 94: the fitted VO₂max estimate.
final class KernVO2Tests: XCTestCase {

    /// With a reading measured on today's body, the estimate gives that reading back.
    func testAReadingOnTodaysBodyComesBack() {
        let anchor = KernVO2.Anchor(day: "2026-11-26", vo2max: 34.4, weightKg: 83, restingHR: 50)
        let offset = KernVO2.offset(anchors: [anchor], sex: "male", age: 23, heightCm: 178, today: "2026-11-26")
        let v = KernVO2.estimate(sex: "male", age: 23, weightKg: 83, heightCm: 178, restingHR: 50, offset: offset)
        XCTAssertEqual(v ?? 0, 34.4, accuracy: 0.001)
    }

    /// Weight lost since the reading raises the estimate by Jurca's BMI term: 5 kg at 178 cm is
    /// 1.58 BMI · 0.17 · 3.5 ≈ 0.94 ml/kg/min.
    func testWeightLostSinceRaisesIt() {
        let anchor = KernVO2.Anchor(day: "2026-11-26", vo2max: 34.4, weightKg: 88, restingHR: 50)
        let offset = KernVO2.offset(anchors: [anchor], sex: "male", age: 23, heightCm: 178, today: "2026-11-26")
        let v = KernVO2.estimate(sex: "male", age: 23, weightKg: 83, heightCm: 178, restingHR: 50, offset: offset)
        XCTAssertEqual(v ?? 0, 34.4 + 5 / (1.78 * 1.78) * 0.17 * 3.5, accuracy: 0.001)
    }

    /// The median gap is used, so one odd reading does not move it; readings older than the window and
    /// after today are left out.
    func testMedianAndWindow() {
        let a = [
            KernVO2.Anchor(day: "2026-11-01", vo2max: 34, weightKg: 83, restingHR: 50),
            KernVO2.Anchor(day: "2026-11-02", vo2max: 35, weightKg: 83, restingHR: 50),
            KernVO2.Anchor(day: "2026-11-03", vo2max: 60, weightKg: 83, restingHR: 50),
            KernVO2.Anchor(day: "2025-01-01", vo2max: 10, weightKg: 83, restingHR: 50),
            KernVO2.Anchor(day: "2026-12-01", vo2max: 10, weightKg: 83, restingHR: 50),
        ]
        let offset = KernVO2.offset(anchors: a, sex: "male", age: 23, heightCm: 178, today: "2026-11-03")
        let v = KernVO2.estimate(sex: "male", age: 23, weightKg: 83, heightCm: 178, restingHR: 50, offset: offset)
        XCTAssertEqual(v ?? 0, 35, accuracy: 0.05)
    }

    /// No reading: plain Jurca, level 1. Missing height: nothing.
    func testWithoutReadings() {
        XCTAssertNil(KernVO2.offset(anchors: [], sex: "male", age: 23, heightCm: 178, today: "2026-11-26"))
        let plain = KernVO2.estimate(sex: "male", age: 23, weightKg: 83, heightCm: 178, restingHR: 50, offset: nil)
        let bmi = 83 / (1.78 * 1.78)
        XCTAssertEqual(plain ?? 0, 3.5 * (18.07 + 2.77 - 2.3 - 0.17 * bmi - 1.5), accuracy: 0.001)
        XCTAssertNil(KernVO2.estimate(sex: "male", age: 23, weightKg: 83, heightCm: 0, restingHR: 50, offset: nil))
    }
}
