import XCTest
import WhoopProtocol
@testable import StrandAnalytics

// LOCAL PATCH (Kern): daytime HRV readings for Apple Health.
final class KernDaytimeHrvTests: XCTestCase {
    private let t0 = 1_800_000_000 - 1_800_000_000 % 7_200

    /// Beats from `start` for `seconds`, alternating around `meanMs` by `swing` ms.
    private func beats(from start: Int, seconds: Int, meanMs: Int, swing: Int = 40) -> [RRInterval] {
        var out: [RRInterval] = [], t = Double(start), i = 0
        while t < Double(start + seconds) {
            let rr = meanMs + (i % 2 == 0 ? swing : -swing) + (i % 7) * 3
            out.append(RRInterval(ts: Int(t), rrMs: rr))
            t += Double(rr) / 1000; i += 1
        }
        return out
    }

    func testOneReadingPerSlotAtTheCalmestStretch() {
        // Two hours at ~85 bpm with a 10-minute stretch at ~55 bpm inside.
        let rr = beats(from: t0, seconds: 3_000, meanMs: 700)
            + beats(from: t0 + 3_000, seconds: 600, meanMs: 1_090)
            + beats(from: t0 + 3_600, seconds: 3_600, meanMs: 700)
        let r = HRVAnalyzer.kernDaytimeSpotReadings(rr: rr, from: t0, to: t0 + 7_200, sleep: [])
        XCTAssertEqual(r.count, 1)
        XCTAssertTrue((t0 + 3_000...t0 + 3_300).contains(r[0].start), "\(r[0].start - t0)")
        XCTAssertEqual(r[0].end - r[0].start, 300)
        XCTAssertGreaterThan(r[0].sdnn, 20)
    }

    func testSleepIsLeftToTheNightlyValue() {
        let rr = beats(from: t0, seconds: 7_200, meanMs: 1_000)
        let r = HRVAnalyzer.kernDaytimeSpotReadings(rr: rr, from: t0, to: t0 + 7_200,
                                                    sleep: [(start: t0 - 3_600, end: t0 + 7_200)])
        XCTAssertTrue(r.isEmpty)
    }

    func testUnfinishedSlotWaits() {
        let rr = beats(from: t0, seconds: 5_000, meanMs: 1_000)
        XCTAssertTrue(HRVAnalyzer.kernDaytimeSpotReadings(rr: rr, from: t0, to: t0 + 5_000, sleep: []).isEmpty)
    }

    func testSparseOrMovingBeatsGiveNothing() {
        // Beats with long gaps cover too little of any window.
        let sparse = stride(from: t0, to: t0 + 7_200, by: 4).map { RRInterval(ts: $0, rrMs: 900) }
        XCTAssertTrue(HRVAnalyzer.kernDaytimeSpotReadings(rr: sparse, from: t0, to: t0 + 7_200, sleep: []).isEmpty)
        // Exercise: 130 bpm throughout.
        let fast = beats(from: t0, seconds: 7_200, meanMs: 460, swing: 10)
        XCTAssertTrue(HRVAnalyzer.kernDaytimeSpotReadings(rr: fast, from: t0, to: t0 + 7_200, sleep: []).isEmpty)
    }

    func testSlotsAlignToTwoHours() {
        let rr = beats(from: t0, seconds: 4 * 7_200, meanMs: 950)
        let r = HRVAnalyzer.kernDaytimeSpotReadings(rr: rr, from: t0 + 100, to: t0 + 4 * 7_200, sleep: [])
        XCTAssertEqual(r.count, 3)
        XCTAssertEqual(r.map { ($0.start - t0) / 7_200 }, [1, 2, 3])
    }
}
