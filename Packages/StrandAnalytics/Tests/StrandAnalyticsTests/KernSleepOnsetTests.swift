import XCTest
import WhoopProtocol
@testable import StrandAnalytics

// LOCAL PATCH (Kern): sleep onset from micro-motion.
final class KernSleepOnsetTests: XCTestCase {
    /// One sample a second; `mg(minute)` gives that minute's dynAccel in milli-g.
    private func night(minutes: Int, mg: (Int) -> Double?) -> [GravitySample] {
        (0..<(minutes * 60)).map { s in
            GravitySample(ts: 1_000_000 + s, x: 0, y: 0, z: 1, dynAccel: mg(s / 60).map { $0 / 1000 })
        }
    }

    func testPhoneInBedBeforeSleepMovesOnsetToTheQuietMinute() {
        // 20 minutes of 12-30 mg (phone in bed), one roll-over burst, then the flat 6-7 mg of sleep.
        let g = night(minutes: 400) { m in m < 20 ? Double(12 + (m * 7) % 19) : m == 20 ? 400 : 6.5 }
        let onset = SleepStager.kernMicroMotionOnset(start: 1_000_000, end: 1_000_000 + 400 * 60, grav: g)
        XCTAssertEqual(onset, 1_000_000 + 21 * 60)
    }

    func testRollOversInsideSleepDoNotStopTheOnsetFromBeingFound() {
        let g = night(minutes: 300) { m in m < 15 ? 20 : (m == 18 || m == 22) ? 300 : 6.5 }
        let onset = SleepStager.kernMicroMotionOnset(start: 1_000_000, end: 1_000_000 + 300 * 60, grav: g)
        XCTAssertEqual(onset, 1_000_000 + 15 * 60)
    }

    func testAlreadyQuietNightKeepsItsStart() {
        let g = night(minutes: 300) { _ in 6.5 }
        XCTAssertEqual(SleepStager.kernMicroMotionOnset(start: 1_000_000, end: 1_000_000 + 300 * 60, grav: g),
                       1_000_000)
    }

    func testNoDynAccelKeepsTheStart() {
        let g = night(minutes: 300) { _ in nil }
        XCTAssertEqual(SleepStager.kernMicroMotionOnset(start: 1_000_000, end: 1_000_000 + 300 * 60, grav: g),
                       1_000_000)
    }

    func testRestlessBeyondTheSearchWindowKeepsTheStart() {
        let g = night(minutes: 400) { m in m < 120 ? 25 : 6.5 }
        XCTAssertEqual(SleepStager.kernMicroMotionOnset(start: 1_000_000, end: 1_000_000 + 400 * 60, grav: g),
                       1_000_000)
    }
}
