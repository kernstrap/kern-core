import XCTest
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH 132 (Kern only): strap steps count only in walking bouts of `StepsCounter.minBoutTicks`.
final class KernStepBoutTests: XCTestCase {
    private func walk(from ts: Int, seconds: Int, counter start: Int, perSecond: Int = 2) -> [StepSample] {
        (0...seconds).map { StepSample(ts: ts + $0, counter: (start + $0 * perSecond) & 0xFFFF, activityClass: 1) }
    }

    func testShortBurstIsDroppedAndLongWalkKept() {
        // A 10-second burst (20 ticks), a pause, then a 30-second walk (60 ticks).
        let burst = walk(from: 0, seconds: 10, counter: 0)
        let still = [StepSample(ts: 40, counter: 20, activityClass: 0)]
        let long = walk(from: 100, seconds: 30, counter: 20)
        XCTAssertEqual(StepsCounter.stepsInWindow(burst + still + long), 60)
    }

    func testAGapOfThreeSecondsKeepsOneBout() {
        // 22 ticks, three still seconds with no ticks, 22 more: one bout of 44 (LOCAL PATCH 174: minimum 40).
        let a = walk(from: 0, seconds: 11, counter: 0)                  // increments at 1...11
        let b = walk(from: 13, seconds: 11, counter: 22).dropFirst()    // increments at 14...24
        XCTAssertEqual(StepsCounter.stepsInWindow(a + [StepSample(ts: 13, counter: 22, activityClass: 0)] + b), 44)
    }

    func testAGapOfFourSecondsSplitsTheBout() {
        let inc: [StepsCounter.Increment] = [(1, 16), (2, 0 + 2), (6, 14), (7, 2)]
        XCTAssertTrue(StepsCounter.boutFiltered(inc).isEmpty, "18 + 16 ticks in two bouts, both under 40")
        XCTAssertEqual(StepsCounter.boutFiltered(inc, minTicks: 10).map(\.ticks).reduce(0, +), 34)
    }

    func testStreamingFilterCountsWhatItDrops() {
        var f = StepsCounter.BoutFilter()
        var kept = f.add((0, 10)) + f.add((1, 10))
        kept += f.add((10, 20)) + f.add((11, 20))   // closes the first bout (20 ticks, dropped)
        kept += f.finish()                           // second bout, 40 ticks, kept
        XCTAssertEqual(kept.map(\.ticks).reduce(0, +), 40)
        XCTAssertEqual(f.dropped, 20)
    }

    func testSleepAwareCounterAppliesTheSameBouts() {
        let burst = walk(from: 0, seconds: 5, counter: 0)
        let long = walk(from: 100, seconds: 30, counter: 10)
        let count = SleepAwareStepCounter.count(burst + long, sleepSessions: [])
        XCTAssertEqual(count.totalTicks, 60)
        XCTAssertEqual(count.rejectedShortBoutTicks, 10)
        XCTAssertEqual(count.totalTicks, StepsCounter.stepsInWindow(burst + long))
    }
}
