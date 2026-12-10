import XCTest
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH tests for `SmartWake`. Motion levels are the MG night on record: 6.2 mg asleep.
final class SmartWakeTests: XCTestCase {
    private let now = 1_795_160_400          // a minute boundary
    private var alarm: Int { now + 15 * 60 }

    /// `level` is given minutes before `now`: 1 is the minute that has just ended.
    private func gravity(minutes: Int = 70, level: (Int) -> Double?) -> [GravitySample] {
        var out: [GravitySample] = []
        for ago in 1...minutes {
            let start = now - ago * 60
            let dyn = level(ago)
            for second in 0..<60 { out.append(GravitySample(ts: start + second, x: 0, y: 0, z: 1, dynAccel: dyn)) }
        }
        return out
    }

    func testAStirInTheWindowWakes() {
        XCTAssertTrue(SmartWake.shouldWake(gravity: gravity { $0 == 2 ? 0.080 : 0.0062 }, now: now, alarm: alarm))
    }

    func testStillSleepDoesNotWake() {
        XCTAssertFalse(SmartWake.shouldWake(gravity: gravity { _ in 0.0062 }, now: now, alarm: alarm))
    }

    func testOutsideTheWindowNothingHappens() {
        let stir = gravity { $0 == 1 ? 0.080 : 0.0062 }
        XCTAssertFalse(SmartWake.shouldWake(gravity: stir, now: now, alarm: now + 31 * 60))
        XCTAssertFalse(SmartWake.shouldWake(gravity: stir, now: now, alarm: now + 60))
        XCTAssertFalse(SmartWake.shouldWake(gravity: stir, now: now, alarm: now - 60))
    }

    func testAStirOlderThanTheRecentMinutesDoesNotWake() {
        XCTAssertFalse(SmartWake.shouldWake(gravity: gravity { $0 == 6 ? 0.080 : 0.0062 }, now: now, alarm: alarm))
    }

    func testStaleMotionDoesNotWake() {
        // The last sync ended ten minutes ago, with a stir in its newest minute.
        let stale = gravity { $0 <= 10 ? nil : ($0 == 11 ? 0.080 : 0.0062) }
        XCTAssertFalse(SmartWake.shouldWake(gravity: stale, now: now, alarm: alarm))
    }

    func testSomeoneAlreadyUpIsLeftToTheAlarm() {
        XCTAssertFalse(SmartWake.shouldWake(gravity: gravity { $0 % 2 == 0 ? 0.090 : 0.0062 }, now: now, alarm: alarm))
    }

    func testTooLittleMotionDataDoesNotWake() {
        XCTAssertFalse(SmartWake.shouldWake(gravity: gravity(minutes: 20) { $0 == 1 ? 0.080 : 0.0062 }, now: now, alarm: alarm))
        XCTAssertFalse(SmartWake.shouldWake(gravity: [], now: now, alarm: alarm))
    }

    func testASmallTwitchIsNotAStir() {
        XCTAssertFalse(SmartWake.shouldWake(gravity: gravity { $0 == 1 ? 0.012 : 0.0062 }, now: now, alarm: alarm))
    }
}
