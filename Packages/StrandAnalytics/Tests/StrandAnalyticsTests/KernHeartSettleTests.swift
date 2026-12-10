import XCTest
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH 176: "Heart settled" and the resting-HR bin it shares with `sessionRestingHR`.
final class KernHeartSettleTests: XCTestCase {
    private let t0 = 1_764_550_800

    private func samples(_ seconds: Int, every step: Int = 5, bpm: (Int) -> Int) -> [HRSample] {
        stride(from: 0, to: seconds, by: step).map { HRSample(ts: t0 + $0, bpm: bpm($0)) }
    }

    func testANightThatStaysHighForTwoHoursSettlesLate() throws {
        let hr = samples(6 * 3_600) { $0 < 2 * 3_600 ? 62 : ($0 < 4 * 3_600 ? 51 : 50) }
        let n = try XCTUnwrap(KernHeartSettle.night(start: t0, end: t0 + 6 * 3_600, hr: hr))
        XCTAssertEqual(n.restingBpm, 50)
        XCTAssertEqual(n.settledAfterMinutes, 135, "51 is within 3 of the low, so it settled within the first quarter at 51")
        XCTAssertTrue(n.settledLate)
        XCTAssertEqual(n.curve.count, 24)
    }

    func testAFlatNightSettlesAtOnceWhereverItsSingleLowFalls() throws {
        let hr = samples(6 * 3_600) { ($0 >= 4 * 3_600 && $0 < 4 * 3_600 + 300) ? 49 : 51 }
        let n = try XCTUnwrap(KernHeartSettle.night(start: t0, end: t0 + 6 * 3_600, hr: hr))
        XCTAssertEqual(n.lowAt, t0 + 4 * 3_600, "the lowest five minutes are 4 h in")
        XCTAssertEqual(n.settledAfterMinutes, 15, "but the heart was within 3 beats of them from the first quarter hour")
        XCTAssertFalse(n.settledLate)
    }

    func testAQuarterHourThatIsAGapNeverCountsAsSettled() throws {
        // Nothing for the first half hour, then 60, then 50 from 3 h.
        let hr = samples(5 * 3_600) { $0 < 3 * 3_600 ? 60 : 50 }.filter { $0.ts >= t0 + 1_800 }
        let n = try XCTUnwrap(KernHeartSettle.night(start: t0, end: t0 + 5 * 3_600, hr: hr))
        XCTAssertNil(n.curve[0]); XCTAssertNil(n.curve[1])
        XCTAssertEqual(n.settledAfterMinutes, 195)
    }

    func testItSettlesNoLaterThanTheQuarterHourHoldingTheLow() throws {
        // One sharp five-minute dip inside an otherwise high night: no quarter-hour mean gets within 3 of it.
        let hr = samples(4 * 3_600) { ($0 >= 3_600 && $0 < 3_900) ? 45 : 60 }
        let n = try XCTUnwrap(KernHeartSettle.night(start: t0, end: t0 + 4 * 3_600, hr: hr))
        XCTAssertEqual(n.restingBpm, 45)
        XCTAssertEqual(n.settledAfterMinutes, 75)
    }

    func testNoSamplesNoNight() {
        XCTAssertNil(KernHeartSettle.night(start: t0, end: t0 + 3_600, hr: []))
    }

    /// The one rule: the card's low IS the resting HR, on every kind of night.
    func testTheRestingBinIsTheRestingHeartRate() {
        var seed: UInt64 = 0x5eed
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for _ in 0..<300 {
            let length = 600 + next(8 * 3_600)
            var hr: [HRSample] = []
            var ts = t0 + next(120)
            while ts < t0 + length {
                hr.append(HRSample(ts: ts, bpm: next(20) == 0 ? next(30) : 45 + next(25)))
                ts += 1 + next(next(10) == 0 ? 900 : 40)
            }
            let bin = SleepStager.sessionRestingBin(start: t0, end: t0 + length, hr: hr)
            XCTAssertEqual(bin?.bpm, SleepStager.sessionRestingHR(start: t0, end: t0 + length, hr: hr))
            if let at = bin?.start { XCTAssertTrue(at >= t0 && at <= t0 + length) }
        }
    }

    func testUsualIsTheMedianOnceThereAreFiveNights() {
        func night(_ m: Int) -> KernHeartSettle.Night {
            .init(start: 0, end: 1, restingBpm: 50, low: 50, lowAt: 0, curve: [], settledAfterMinutes: m)
        }
        XCTAssertNil(KernHeartSettle.usualMinutes([0, 15, 300, 15].map(night)))
        XCTAssertEqual(KernHeartSettle.usualMinutes([0, 15, 300, 15, 180].map(night)), 15)
        XCTAssertEqual(KernHeartSettle.usualMinutes([0, 15, 300, 15, 180, 225].map(night)), 97)
    }
}
