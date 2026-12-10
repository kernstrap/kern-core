import XCTest
import WhoopProtocol
@testable import StrandAnalytics

// LOCAL PATCH (Kern): cold skin on a 5/MG counts as off the wrist.
final class KernColdSkinTests: XCTestCase {
    private func run(from: Int, minutes: Int, raw: Int) -> [SkinTempSample] {
        stride(from: from, to: from + minutes * 60, by: 60).map { SkinTempSample(ts: $0, raw: raw) }
    }

    func testRoomTemperatureStretchIsOffWrist() {
        let skin = run(from: 0, minutes: 120, raw: 1727)   // 17.27 °C, the tester's unworn strap
        let spans = KernColdSkin.spans(skin)
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans[0].start, 0)
        XCTAssertEqual(spans[0].end, 119 * 60)
    }

    func testWornNightHasNoSpans() {
        XCTAssertTrue(KernColdSkin.spans(run(from: 0, minutes: 480, raw: 3350)).isEmpty)
        // A cool wrist at 28 °C is still worn.
        XCTAssertTrue(KernColdSkin.spans(run(from: 0, minutes: 480, raw: 2800)).isEmpty)
    }

    func testShortColdStretchIsIgnored() {
        let skin = run(from: 0, minutes: 60, raw: 3300) + run(from: 3600, minutes: 10, raw: 2000)
            + run(from: 4200, minutes: 60, raw: 3300)
        XCTAssertTrue(KernColdSkin.spans(skin).isEmpty)
    }

    func testGapInTheStreamEndsAStretch() {
        // 15 min cold, 30 min with no samples, 15 min cold: neither half is long enough on its own.
        let skin = run(from: 0, minutes: 15, raw: 1800) + run(from: 45 * 60, minutes: 15, raw: 1800)
        XCTAssertTrue(KernColdSkin.spans(skin).isEmpty)
    }

    func testCountsAsOffWristInTheBackstop() {
        // A still 13-hour "night" with a heartbeat every second but a room-temperature strap is mostly off-wrist.
        let start = 1_000_000
        let hr = stride(from: start, to: start + 13 * 3600, by: 1).map { HRSample(ts: $0, bpm: 72) }
        let cold = KernColdSkin.spans(run(from: start, minutes: 13 * 60, raw: 1700))
        let frac = SleepStager.offWristFraction(.init(stage: "sleep", start: start, end: start + 13 * 3600), hr: hr, wristOff: cold)
        XCTAssertGreaterThan(frac, SleepStager.maxOffWristSleepFraction)
    }
}
