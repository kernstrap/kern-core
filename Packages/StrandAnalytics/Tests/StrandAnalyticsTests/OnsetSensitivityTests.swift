import XCTest
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH (Kern 1.1.3) tests for `OnsetSensitivity` and the onset test (`OnsetCalibration`).
/// The night is the two-strap night of 10 Dec 2026 in outline: a 6 mg floor, still from going to bed,
/// one turn at minute 15 of 13 times the floor (80 mg), still after.
final class OnsetSensitivityTests: XCTestCase {
    private let start = 1_796_878_000 - 1_796_878_000 % 60

    override func tearDown() { OnsetSensitivity.apply(nil) }

    private func gravity(minutes: Int, level: (Int) -> Double) -> [GravitySample] {
        (0..<minutes * 60).map { second in
            GravitySample(ts: start + second, x: 0, y: 0, z: 1, dynAccel: level(second / 60))
        }
    }

    private func session(minutes: Int) -> SleepSession {
        SleepSession(start: start, end: start + minutes * 60, efficiency: 1,
                     stages: [StageSegment(start: start, end: start + minutes * 60, stage: "light")],
                     restingHR: 55, avgHRV: 60)
    }

    private func turnNight(_ minute: Int) -> Double { minute == 15 ? 0.080 : 0.006 }

    private func asleepFrom(_ trimmed: SleepSession) -> Int {
        trimmed.stages.first { $0.stage != "wake" }?.start ?? trimmed.start
    }

    func testTheDefaultIsUnchanged() {
        XCTAssertEqual(OnsetSensitivity.current, 10)
        XCTAssertEqual(OnsetSensitivity.preset(for: 10)?.name, "Normal")
    }

    func testTheSettingDecidesWhetherTheTurnWasStillAwake() {
        let night = session(minutes: 400), grav = gravity(minutes: 400, level: turnNight)
        XCTAssertEqual(asleepFrom(QuietWakeHead.trim(night, gravity: grav)), start + 16 * 60)
        OnsetSensitivity.apply(15)
        XCTAssertEqual(asleepFrom(QuietWakeHead.trim(night, gravity: grav)), start)
        // An explicit value wins over the one in force (the test tries several without touching it).
        XCTAssertEqual(asleepFrom(QuietWakeHead.trim(night, gravity: grav, largeMultiple: 10)), start + 16 * 60)
        XCTAssertEqual(OnsetSensitivity.current, 15)
    }

    func testValuesAreClamped() {
        OnsetSensitivity.apply(100)
        XCTAssertEqual(OnsetSensitivity.current, 25)
        OnsetSensitivity.apply(.nan)
        XCTAssertEqual(OnsetSensitivity.current, 10)
    }

    func testReplayGroupsTheSettingsByTheStartTheyGive() {
        let result = OnsetCalibration.replay(.init(session: session(minutes: 400), gravity: gravity(minutes: 400, level: turnNight), hr: []))
        XCTAssertTrue(result.disputed)
        XCTAssertEqual(result.options.map(\.start), [start, start + 16 * 60])
        XCTAssertEqual(result.options[0].multiples, [15, 20, 25])
        XCTAssertEqual(result.options[1].multiples, [6, 7, 8, 10, 12])
        XCTAssertEqual(result.motion.count, OnsetCalibration.pictureMinutes)
        XCTAssertEqual(result.floor ?? 0, 0.006, accuracy: 0.0001)
    }

    func testAStillNightIsNotDisputed() {
        let result = OnsetCalibration.replay(.init(session: session(minutes: 400), gravity: gravity(minutes: 400) { _ in 0.006 }, hr: []))
        XCTAssertFalse(result.disputed)
    }

    func testTheSuggestionFollowsTheAnswers() {
        let night = OnsetCalibration.replay(.init(session: session(minutes: 400), gravity: gravity(minutes: 400, level: turnNight), hr: []))
        // Nothing answered: no suggestion.
        XCTAssertNil(OnsetCalibration.recommend([night], answers: [:], current: 10).multiple)
        // "I was asleep from going to bed": the nearest setting that agrees is 15.
        let early = OnsetCalibration.recommend([night], answers: [start: start + 2 * 60], current: 10)
        XCTAssertEqual(early.multiple, 15)
        XCTAssertEqual(early.answered, 1)
        XCTAssertEqual(early.agreeing, 1)
        // "After the turn": what is in force already agrees, so it stays.
        XCTAssertEqual(OnsetCalibration.recommend([night], answers: [start: start + 17 * 60], current: 10).multiple, 10)
        // A recorded answer counts without asking, and a new answer replaces it.
        let recorded = OnsetCalibration.replay(.init(session: session(minutes: 400),
                                                     gravity: gravity(minutes: 400, level: turnNight), hr: [], answer: start))
        XCTAssertEqual(OnsetCalibration.recommend([recorded], answers: [:], current: 10).multiple, 15)
        XCTAssertEqual(OnsetCalibration.recommend([recorded], answers: [start: start + 16 * 60], current: 10).multiple, 10)
    }

    func testAnAnswerNoSettingGivesSuggestsNothing() {
        let night = OnsetCalibration.replay(.init(session: session(minutes: 400), gravity: gravity(minutes: 400, level: turnNight), hr: []))
        let none = OnsetCalibration.recommend([night], answers: [start: start + 90 * 60], current: 10)
        XCTAssertNil(none.multiple)
        XCTAssertEqual(none.answered, 1)
    }
}
