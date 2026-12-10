import XCTest
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH tests for `QuietWakeHead`. The motion levels are the real MG night of 21 Nov 2026: a
/// 6.2 mg floor asleep, 12–36 mg on the phone, 269 mg turning over.
final class QuietWakeHeadTests: XCTestCase {
    private let start = 1_795_137_000   // a minute boundary

    private func gravity(minutes: Int, level: (Int) -> Double?) -> [GravitySample] {
        var out: [GravitySample] = []
        out.reserveCapacity(minutes * 60)
        for minute in 0..<minutes {
            let dyn = level(minute)
            for second in 0..<60 {
                out.append(GravitySample(ts: start + minute * 60 + second, x: 0, y: 0, z: 1, dynAccel: dyn))
            }
        }
        return out
    }

    private func session(minutes: Int) -> SleepSession {
        let end = start + minutes * 60
        return SleepSession(start: start, end: end, efficiency: 1,
                            stages: [StageSegment(start: start, end: start + 600, stage: "light"),
                                     StageSegment(start: start + 600, end: end, stage: "deep")],
                            restingHR: 55, avgHRV: 60)
    }

    /// 17 minutes on the phone, 17 lying still, a turn to look at the clock, then asleep.
    private func realNight(_ minute: Int) -> Double {
        switch minute {
        case 0..<17: return 0.018
        case 17..<34: return 0.0062
        case 34: return 0.269
        case 35: return 0.038
        default: return 0.0062
        }
    }

    func testLyingAwakeBeforeSleepIsNotCounted() {
        let trimmed = QuietWakeHead.trim(session(minutes: 400), gravity: gravity(minutes: 400, level: realNight))
        XCTAssertEqual(trimmed.start, start)
        XCTAssertEqual(trimmed.stages.first, StageSegment(start: start, end: start + 36 * 60, stage: "wake"))
        XCTAssertEqual(trimmed.stages.dropFirst().first, StageSegment(start: start + 36 * 60, end: start + 400 * 60, stage: "deep"))
        XCTAssertEqual(trimmed.end, start + 400 * 60)
        XCTAssertEqual(trimmed.efficiency, 364.0 / 400.0, accuracy: 0.0001)
    }

    func testANightThatStartsAsleepIsReturnedUnchanged() {
        let night = session(minutes: 400)
        XCTAssertEqual(QuietWakeHead.trim(night, gravity: gravity(minutes: 400) { _ in 0.0062 }).stages, night.stages)
    }

    func testATrimUnderFiveMinutesIsNotMade() {
        let night = session(minutes: 400)
        let grav = gravity(minutes: 400) { $0 < 3 ? 0.030 : 0.0062 }
        XCTAssertEqual(QuietWakeHead.trim(night, gravity: grav).stages, night.stages)
    }

    func testALargeMovementLaterInTheNightChangesNothing() {
        let night = session(minutes: 400)
        let grav = gravity(minutes: 400) { $0 == 200 ? 0.300 : 0.0062 }
        XCTAssertEqual(QuietWakeHead.trim(night, gravity: grav).stages, night.stages)
    }

    func testWithoutMotionDataTheNightIsReturnedUnchanged() {
        let night = session(minutes: 400)
        XCTAssertEqual(QuietWakeHead.trim(night, gravity: gravity(minutes: 400) { _ in nil }).stages, night.stages)
    }

    func testANightWithNoPersistentQuietInTwoHoursIsReturnedUnchanged() {
        let night = session(minutes: 400)
        let grav = gravity(minutes: 400) { $0 < 150 ? ($0 % 5 == 0 ? 0.300 : 0.0062) : 0.0062 }
        XCTAssertEqual(QuietWakeHead.trim(night, gravity: grav).stages, night.stages)
    }

    func testEfficiencyIsRecomputedOverTheShorterNight() {
        let end = start + 400 * 60
        let night = SleepSession(start: start, end: end, efficiency: 0.9,
                                 stages: [StageSegment(start: start, end: start + 40 * 60, stage: "wake"),
                                          StageSegment(start: start + 40 * 60, end: end, stage: "light")],
                                 restingHR: 55, avgHRV: 60)
        let trimmed = QuietWakeHead.trim(night, gravity: gravity(minutes: 400, level: realNight))
        XCTAssertEqual(trimmed.efficiency, 360.0 / 400.0, accuracy: 0.0001)
        XCTAssertEqual(trimmed.stages.count, 2)
    }

    // MARK: The early doze (patch 60). Levels and pulse from the night of 22 Nov 2026.

    /// In bed and restless for 32 minutes, still from minute 32 with a turn at 35 and a stir at 53–55,
    /// awake from 75 to 84, restless on and off after, a stir at 108, asleep for good from 113.
    private func dozeNight(_ minute: Int) -> Double {
        switch minute {
        case 0..<32: return 0.030
        case 35: return 0.165
        case 53...55: return 0.080
        case 75: return 0.164
        case 76...84: return 0.035
        case 89, 91, 97, 99, 103: return 0.030
        case 108: return 0.068
        case 109...112: return 0.030
        default: return 0.0062
        }
    }

    private func pulse(minutes: Int, bpm: (Int) -> Int) -> [HRSample] {
        (-30..<minutes).flatMap { minute in
            stride(from: 0, to: 60, by: 10).map { HRSample(ts: start + minute * 60 + $0, bpm: bpm(minute)) }
        }
    }

    func testAnEarlyDozeThePulseConfirmsStartsTheNight() {
        let night = session(minutes: 480)
        let hr = pulse(minutes: 480) { $0 < 32 ? 68 : (75..<113).contains($0) ? 69 : 60 }
        let out = QuietWakeHead.trim(night, gravity: gravity(minutes: 480, level: dozeNight), hr: hr)
        // Asleep from the first quiet minute after the turn at minute 35.
        XCTAssertEqual(out.stages.first { $0.stage != "wake" }?.start, start + 36 * 60)
        // The ten restless minutes from 75 are awake; the three-minute stir at 53 is not.
        XCTAssertTrue(out.stages.contains { $0.stage == "wake" && $0.start == start + 75 * 60 && $0.end == start + 85 * 60 })
        XCTAssertFalse(out.stages.contains { $0.stage == "wake" && $0.start == start + 53 * 60 })
        XCTAssertEqual(out.start, night.start)
        XCTAssertEqual(out.end, night.end)
    }

    func testAStillStretchWithoutAPulseDropIsNotADoze() {
        let night = session(minutes: 480)
        let hr = pulse(minutes: 480) { $0 < 113 ? 68 : 60 }
        let out = QuietWakeHead.trim(night, gravity: gravity(minutes: 480, level: dozeNight), hr: hr)
        XCTAssertEqual(out.stages.first { $0.stage != "wake" }?.start, start + 113 * 60)
    }

    func testWithoutAPulseTheStrictRuleStands() {
        let night = session(minutes: 480)
        let out = QuietWakeHead.trim(night, gravity: gravity(minutes: 480, level: dozeNight))
        XCTAssertEqual(out.stages.first { $0.stage != "wake" }?.start, start + 113 * 60)
    }
}
