import XCTest
@testable import StrandCore
import WhoopStore

/// LOCAL PATCH 148: a night stops changing an hour after it ended.
final class SettledNightTests: XCTestCase {
    private let h = 3_600

    private func night(_ start: Int, _ end: Int, stages: String, edited: Bool = false) -> CachedSleepSession {
        CachedSleepSession(startTs: start, endTs: end, efficiency: nil, restingHr: nil, avgHrv: nil,
                           stagesJSON: stages, userEdited: edited)
    }

    func testTheMorningOf30NovemberStopsMovingAnHourAfterTheWake() {
        // Stored at 08:45 with 429 min asleep, detected again at 09:08 with 436: same bounds, ended 08:12.
        let stored = night(0, 7 * h + 25 * 60, stages: "429")
        let detected = night(0, 7 * h + 25 * 60, stages: "436")
        let stillSettling = SettledNight.hold(detected: [detected], stored: [stored], now: 7 * h + 25 * 60 + 56 * 60)
        XCTAssertEqual(stillSettling.sessions, [detected], "within the hour the night still takes new data")
        let settled = SettledNight.hold(detected: [detected], stored: [stored], now: 9 * h)
        XCTAssertEqual(settled.sessions, [stored])
        XCTAssertEqual(settled.held, [stored])
    }

    func testANightWhoseBoundsReallyMovedIsTakenAsDetected() {
        // The strap was out of reach from 3 am; its data came in at noon and the night now ends at 8.
        let stored = night(0, 3 * h, stages: "partial")
        let detected = night(0, 8 * h, stages: "whole")
        XCTAssertEqual(SettledNight.hold(detected: [detected], stored: [stored], now: 12 * h).sessions, [detected])
    }

    func testSmallDriftOfTheBoundsIsStillTheSameNight() {
        let stored = night(0, 8 * h, stages: "a")
        let detected = night(2 * 60, 8 * h + 4 * 60, stages: "b")
        XCTAssertEqual(SettledNight.hold(detected: [detected], stored: [stored], now: 12 * h).sessions, [stored])
    }

    // LOCAL PATCH 156: a correction of ten minutes after the hour (a late lock, a new wake rule) goes through.
    func testATenMinuteCorrectionIsTaken() {
        let stored = night(0, 8 * h, stages: "a")
        let detected = night(0, 8 * h - 10 * 60, stages: "b")
        XCTAssertEqual(SettledNight.hold(detected: [detected], stored: [stored], now: 12 * h).sessions, [detected])
    }

    func testAnEditedNightIsLeftToTheEditPath() {
        let stored = night(0, 8 * h, stages: "edited", edited: true)
        let detected = night(0, 8 * h, stages: "b")
        let result = SettledNight.hold(detected: [detected], stored: [stored], now: 12 * h)
        XCTAssertEqual(result.sessions, [detected])
        XCTAssertTrue(result.held.isEmpty)
    }

    func testANewNightWithNoStoredTwinIsKept() {
        let stored = night(0, 8 * h, stages: "last night")
        let nap = night(14 * h, 15 * h, stages: "nap")
        XCTAssertEqual(SettledNight.hold(detected: [nap], stored: [stored], now: 20 * h).sessions, [nap])
    }

    // LOCAL PATCH 167: 2 Dec 2026, answered "Yes" at 09:31 for 03:01-09:08; the next offloads must not restage it.
    func testAConfirmedNightIsHeldAtOnce() {
        let stored = night(0, 6 * h, stages: "answered")
        let detected = night(60, 6 * h + 20 * 60, stages: "restaged")
        let result = SettledNight.hold(detected: [detected], stored: [stored], now: 6 * h + 25 * 60, confirmed: [0])
        XCTAssertEqual(result.sessions, [stored])
        XCTAssertEqual(SettledNight.hold(detected: [detected], stored: [stored], now: 6 * h + 25 * 60, confirmed: []).sessions,
                       [detected], "unconfirmed, it still settles only after the hour")
    }

    func testAConfirmedNightStillTakesARealReturnToBed() {
        let stored = night(0, 6 * h, stages: "answered")
        let detected = night(0, 8 * h, stages: "back to bed")
        XCTAssertEqual(SettledNight.hold(detected: [detected], stored: [stored], now: 9 * h, confirmed: [0]).sessions, [detected])
    }
}
