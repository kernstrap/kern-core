import XCTest
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH tests for `QuietWakeTail`. The motion levels mirror one real MG night: a 6.5 mg floor
/// asleep, 15–180 mg awake in bed on a phone.
final class QuietWakeTailTests: XCTestCase {
    private let start = 1_795_137_000   // a minute boundary

    /// One sample a second. `level(minute)` is the dynAccel in g for that minute of the session.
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
                            stages: [StageSegment(start: start, end: end, stage: "light")],
                            restingHR: 55, avgHRV: 60)
    }

    func testAwakeInBedAfterTheAlarmEndsTheNightAtTheAlarm() {
        // 440 minutes asleep, alarm, then 30 minutes on the phone: small motion, never still.
        let alarm = start + 440 * 60
        let grav = gravity(minutes: 470) { $0 < 440 ? 0.0065 : ($0 % 3 == 0 ? 0.015 : 0.040) }
        let trimmed = QuietWakeTail.trim(session(minutes: 470), gravity: grav, alarmFired: [alarm])
        XCTAssertEqual(trimmed.end, alarm)
        XCTAssertEqual(trimmed.stages.last?.end, alarm)
    }

    func testTheSameNightWithoutAnAlarmEventStillEndsWhereMotionStarts() {
        let grav = gravity(minutes: 470) { $0 < 440 ? 0.0065 : 0.040 }
        let trimmed = QuietWakeTail.trim(session(minutes: 470), gravity: grav)
        XCTAssertEqual(trimmed.end, start + 440 * 60)
    }

    func testAQuietNightIsReturnedUnchanged() {
        let whole = session(minutes: 470)
        let grav = gravity(minutes: 470) { _ in 0.0065 }
        XCTAssertEqual(QuietWakeTail.trim(whole, gravity: grav, alarmFired: [start + 440 * 60]), whole)
    }

    func testGoingBackToSleepAfterTheAlarmKeepsThatSleep() {
        // Alarm at 400, five restless minutes switching it off, then 60 quiet minutes, then up.
        let alarm = start + 400 * 60
        let grav = gravity(minutes: 480) { minute in
            if minute >= 400 && minute < 405 { return 0.080 }
            if minute >= 465 { return 0.060 }
            return 0.0065
        }
        let trimmed = QuietWakeTail.trim(session(minutes: 480), gravity: grav, alarmFired: [alarm])
        XCTAssertEqual(trimmed.end, start + 465 * 60)
    }

    func testAFewStillMinutesAfterTheAlarmAreNotSleep() {
        // Alarm at 440, then awake in bed: a still minute or two between small movements, as on the
        // mornings of 21 and 22 Nov 2026. Never five quiet minutes in six.
        let alarm = start + 440 * 60
        let still: Set<Int> = [443, 444, 449, 456, 457]
        let grav = gravity(minutes: 470) { minute in
            if minute >= 440 { return still.contains(minute) ? 0.0065 : 0.030 }
            return 0.0065
        }
        let trimmed = QuietWakeTail.trim(session(minutes: 470), gravity: grav, alarmFired: [alarm])
        XCTAssertEqual(trimmed.end, alarm)
    }

    func testSleepingThroughTheAlarmKeepsTheNightGoing() {
        // The real morning of 24 Nov 2026, in mg per minute from the alarm on: the buzz itself, then
        // back at the floor but for two stirs, then up 13 minutes after the alarm.
        let alarm = start + 440 * 60
        let after: [Double] = [0.264, 0.007, 0.048, 0.007, 0.008, 0.008, 0.006, 0.009, 0.066, 0.006, 0.007,
                               0.007, 0.008]
        let grav = gravity(minutes: 470) { minute in
            guard minute >= 440 else { return 0.0065 }
            return minute - 440 < after.count ? after[minute - 440] : 0.060
        }
        let trimmed = QuietWakeTail.trim(session(minutes: 470), gravity: grav, alarmFired: [alarm])
        XCTAssertEqual(trimmed.end, start + 453 * 60)
    }

    func testLyingStillAwakeAfterGettingUpIsNotSleep() {
        // LOCAL PATCH 78. The real morning of 24 Nov 2026 from 10:30, mg per minute: the buzz, asleep
        // with two stirs, up at 10:43, restless, then lying still but awake at 8 to 13 mg until 11:46
        // (floor 6.6), up for good at 11:47. The night ends at 10:43, not 11:47.
        let alarm = start + 440 * 60
        let after: [Double] = [517.0, 6.6, 48.4, 7.1, 7.7, 7.9, 6.2, 9.2, 66.3, 6.6, 6.7, 6.6, 6.7,
                               19.2, 198.4, 86.5, 59.0, 56.8, 26.8, 29.2, 18.0, 25.9, 18.7, 54.2, 61.7,
                               24.3, 18.6, 11.3, 34.8, 34.9, 52.8, 24.6, 28.5, 17.6, 11.5, 30.1, 16.3,
                               23.5, 26.3, 13.9, 75.5, 36.0, 27.3, 42.9, 29.2, 28.2, 69.8, 28.5, 16.2,
                               13.0, 12.2, 8.8, 11.2, 18.3, 9.9, 10.2, 17.7, 11.7, 13.5, 10.2, 12.7,
                               24.6, 10.1, 11.7, 12.0, 8.4, 9.9, 8.9, 6.7, 29.6, 11.9, 11.3, 10.2,
                               11.9, 25.7, 7.9, 8.6]
        let grav = gravity(minutes: 440 + after.count) { minute in
            minute < 440 ? 0.0066 : after[minute - 440] / 1000
        }
        let trimmed = QuietWakeTail.trim(session(minutes: 440 + after.count), gravity: grav,
                                         alarmFired: [alarm])
        XCTAssertEqual(trimmed.end, start + 453 * 60)
    }

    func testWithoutMotionDataAnAlarmNearTheEndCapsTheNight() {
        let alarm = start + 440 * 60
        let grav = gravity(minutes: 470) { _ in nil }
        XCTAssertEqual(QuietWakeTail.trim(session(minutes: 470), gravity: grav, alarmFired: [alarm]).end, alarm)
        // Too far before the end to be the wake: left alone.
        let early = start + 300 * 60
        let whole = session(minutes: 470)
        XCTAssertEqual(QuietWakeTail.trim(whole, gravity: grav, alarmFired: [early]), whole)
    }

    func testATrimUnderFiveMinutesIsNotMade() {
        let whole = session(minutes: 470)
        let grav = gravity(minutes: 470) { $0 < 467 ? 0.0065 : 0.050 }
        XCTAssertEqual(QuietWakeTail.trim(whole, gravity: grav), whole)
    }

    func testEfficiencyIsRecomputedOverTheShorterNight() {
        let end = start + 470 * 60
        let whole = SleepSession(start: start, end: end, efficiency: 0.9,
                                 stages: [StageSegment(start: start, end: start + 44 * 60, stage: "wake"),
                                          StageSegment(start: start + 44 * 60, end: end, stage: "light")],
                                 restingHR: 55, avgHRV: 60)
        let grav = gravity(minutes: 470) { $0 < 440 ? 0.0065 : 0.040 }
        let trimmed = QuietWakeTail.trim(whole, gravity: grav)
        XCTAssertEqual(trimmed.end, start + 440 * 60)
        XCTAssertEqual(trimmed.efficiency, 0.9, accuracy: 0.0001)   // 396 asleep of 440 in bed
    }

    func testAnAlarmJustAfterTheDetectedEndEndsTheNight() {
        // The real morning of 21 Nov 2026: stirring 12 to 9 minutes before the alarm and once more
        // 5 minutes before it, detected end 2 minutes before it.
        let alarm = start + 400 * 60
        let stir: Set<Int> = [388, 389, 390, 395]
        let grav = gravity(minutes: 410) { $0 >= 400 ? 0.060 : (stir.contains($0) ? 0.040 : 0.0065) }
        let trimmed = QuietWakeTail.trim(session(minutes: 398), gravity: grav, alarmFired: [alarm])
        XCTAssertEqual(trimmed.end, alarm)
        XCTAssertEqual(trimmed.stages.last?.end, alarm)
    }

    func testAnEndAtTheAlarmIsKeptHoweverSmallTheTrim() {
        let alarm = start + 440 * 60
        let grav = gravity(minutes: 444) { $0 < 440 ? 0.0065 : 0.040 }
        XCTAssertEqual(QuietWakeTail.trim(session(minutes: 444), gravity: grav, alarmFired: [alarm]).end, alarm)
    }

    func testAShortStillStretchAfterTheAlarmIsNotASecondSleep() {
        let night = session(minutes: 400)
        let alarm = night.end
        func later(_ from: Int, _ minutes: Int) -> SleepSession {
            SleepSession(start: alarm + from * 60, end: alarm + (from + minutes) * 60, efficiency: 1,
                         stages: [], restingHR: 55, avgHRV: 60)
        }
        let lyingStill = later(20, 18), backToSleep = later(20, 60), afternoonNap = later(240, 30)
        let kept = QuietWakeTail.droppingPostAlarmFragments([night, lyingStill, backToSleep, afternoonNap],
                                                             alarmFired: [alarm])
        XCTAssertEqual(kept.map(\.start), [night.start, backToSleep.start, afternoonNap.start])
        XCTAssertEqual(QuietWakeTail.droppingPostAlarmFragments([night, lyingStill], alarmFired: []).count, 2)
    }
}
