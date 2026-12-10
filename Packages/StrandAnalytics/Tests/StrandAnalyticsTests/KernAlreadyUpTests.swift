import XCTest
import WhoopProtocol
@testable import StrandAnalytics

// LOCAL PATCH 177: the alarm is skipped only for someone plainly and currently up.
final class KernAlreadyUpTests: XCTestCase {
    let now = 1_000_000

    func testWindowIsTheNinetyMinutesBeforeTheAlarm() {
        XCTAssertTrue(KernAlreadyUp.inWindow(now: now, alarm: now + 30 * 60))
        XCTAssertFalse(KernAlreadyUp.inWindow(now: now, alarm: now + 2 * 3_600))
        XCTAssertFalse(KernAlreadyUp.inWindow(now: now, alarm: now - 60))
    }

    func testPhoneInUseForHalfAnHourCounts() {
        let start = now - 30 * 60
        XCTAssertEqual(KernAlreadyUp.upSince(phone: [(start, now)], steps: [], now: now), start)
    }

    func testAShortLookAtThePhoneDoesNot() {
        XCTAssertNil(KernAlreadyUp.upSince(phone: [(now - 8 * 60, now)], steps: [], now: now))
    }

    func testUpEarlierButBackToSleepDoesNot() {
        // 40 minutes on the phone that ended 25 minutes ago: back in bed since.
        XCTAssertNil(KernAlreadyUp.upSince(phone: [(now - 65 * 60, now - 25 * 60)], steps: [], now: now))
    }

    func testPhoneThenWalkingJoinAcrossAShortGap() {
        // Phone for 12 minutes, put down, walking from 3 minutes later until now.
        let phone = [(start: now - 25 * 60, end: now - 13 * 60)]
        var steps: [StepSample] = []
        var counter = 0
        for m in stride(from: now - 10 * 60, through: now, by: 60) {
            steps.append(StepSample(ts: m, counter: counter)); counter += 60
        }
        XCTAssertEqual(KernAlreadyUp.upSince(phone: phone, steps: steps, now: now), now - 25 * 60)
        // The phone stretch alone is too short.
        XCTAssertNil(KernAlreadyUp.upSince(phone: phone, steps: [], now: now))
    }
}
