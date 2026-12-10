import XCTest
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH 87 tests for `AwakeStillness`. The shapes follow the MG data of 26 Nov 2026 (Netflix in bed,
/// a few seconds over 20 mg in nearly every minute) and 22 Nov 2026 (forty restless minutes, then still).
final class AwakeStillnessTests: XCTestCase {
    private let start = 1_795_656_360   // a minute boundary

    /// `active(minute)` seconds of that minute at 45 mg, the rest at 7 mg; nil = no dynAccel that minute.
    private func gravity(from: Int, minutes: Int, active: (Int) -> Int?) -> [GravitySample] {
        var out: [GravitySample] = []
        for minute in 0..<minutes {
            let busy = active(minute)
            for second in 0..<60 {
                let dyn: Double? = busy.map { second < $0 ? 0.045 : 0.007 }
                out.append(GravitySample(ts: from + minute * 60 + second, x: 0, y: 0, z: 1, dynAccel: dyn))
            }
        }
        return out
    }

    private func session(from: Int, minutes: Int) -> SleepSession {
        SleepSession(start: from, end: from + minutes * 60, efficiency: 0.9,
                     stages: [StageSegment(start: from, end: from + minutes * 60, stage: "light")],
                     restingHR: 58, avgHRV: 66)
    }

    func testFilmInBedIsDropped() {
        // Stirring in every minute but the odd one, never two still minutes in a row: 26 Nov.
        let grav = gravity(from: start, minutes: 87) { $0 % 7 == 0 ? 0 : 4 }
        let result = AwakeStillness.partition([session(from: start, minutes: 87)], gravity: grav)
        XCTAssertTrue(result.kept.isEmpty)
        XCTAssertEqual(result.awake.count, 1)
    }

    func testRestlessStartThenStillIsKept() {
        // 22 Nov: forty restless minutes, then the wrist goes still.
        let grav = gravity(from: start, minutes: 120) { $0 < 40 ? 6 : ($0 % 30 == 0 ? 8 : 0) }
        let result = AwakeStillness.partition([session(from: start, minutes: 120)], gravity: grav)
        XCTAssertEqual(result.kept.count, 1)
        XCTAssertTrue(result.awake.isEmpty)
    }

    func testOneStrayActiveSecondStillCountsAsStill() {
        let grav = gravity(from: start, minutes: 70) { _ in 1 }
        XCTAssertFalse(AwakeStillness.isAwake(session(from: start, minutes: 70), gravity: grav))
    }

    func testNoDynAccelIsLeftAlone() {
        let grav = gravity(from: start, minutes: 90) { _ in nil }
        XCTAssertFalse(AwakeStillness.isAwake(session(from: start, minutes: 90), gravity: grav))
    }

    func testThinStreamIsLeftAlone() {
        // Only every third minute carries data: too thin to judge.
        let grav = gravity(from: start, minutes: 90) { $0 % 3 == 0 ? 5 : nil }
        XCTAssertFalse(AwakeStillness.isAwake(session(from: start, minutes: 90), gravity: grav))
    }

    func testRestlessTailOfAKeptNightIsKept() {
        let night = session(from: start, minutes: 300)
        let tailStart = start + 300 * 60 + 30 * 60
        let tail = session(from: tailStart, minutes: 65)
        let grav = gravity(from: start, minutes: 300) { _ in 0 }
            + gravity(from: tailStart, minutes: 65) { _ in 5 }
        let result = AwakeStillness.partition([night, tail], gravity: grav)
        XCTAssertEqual(result.kept.map(\.start), [start, tailStart])
        XCTAssertTrue(result.awake.isEmpty)
    }

    func testFilmBeforeARealNightDropsOnlyTheFilm() {
        let film = session(from: start, minutes: 85)
        let nightStart = start + 85 * 60 + 40 * 60
        let night = session(from: nightStart, minutes: 400)
        let grav = gravity(from: start, minutes: 85) { _ in 5 }
            + gravity(from: nightStart, minutes: 400) { $0 < 20 ? 5 : 0 }
        let result = AwakeStillness.partition([film, night], gravity: grav)
        XCTAssertEqual(result.kept.map(\.start), [nightStart])
        XCTAssertEqual(result.awake.map(\.start), [start])
    }
}
