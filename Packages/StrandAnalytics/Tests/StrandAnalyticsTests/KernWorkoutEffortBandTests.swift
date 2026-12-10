import XCTest
@testable import StrandAnalytics
import WhoopProtocol

// LOCAL PATCH 201: a workout's Effort band reads the stored 0–100 value, not a 0–21 one.
final class KernWorkoutEffortBandTests: XCTestCase {

    /// The shape of the walks that read "All out": about 23 minutes at an average of 120 bpm, scored by the
    /// same call `AppModel.endWorkout` makes, lands in the twenties on the stored axis. Read as 0–21 that is
    /// past the top edge; converted it is about 5, light.
    func testAnEasyWalkIsLightNotAllOut() throws {
        let start = 1_000_000
        var hr: [HRSample] = []
        for i in 0..<(23 * 60) {
            let bpm = 110 + (i / 60) % 21   // 110…130, mean about 120
            hr.append(HRSample(ts: start + i, bpm: bpm))
        }
        let stored = try XCTUnwrap(StrainScorer.strain(hr, maxHR: 190, restingHR: 55, lowIntensity: .counted))
        XCTAssertGreaterThan(stored, 18, "the stored axis is 0–100: an easy walk is past the 0–21 'All out' edge")
        XCTAssertLessThan(KernWorkoutEffortBand.on21(stored: stored), 10)
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: stored), .light)
    }

    func testStoredValuesOfTheRecentWalks() {
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: 25.09), .light)
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: 21.91), .light)
        XCTAssertEqual(KernWorkoutEffortBand.on21(stored: 25.09), 5.27, accuracy: 0.01)
    }

    func testEdgesSitAtTheirZeroToTwentyOnePlaces() {
        // 10, 14 and 18 on 0–21 are 47.62, 66.67 and 85.71 on 0–100.
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: 47.6), .light)
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: 47.7), .moderate)
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: 66.6), .moderate)
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: 66.7), .hard)
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: 85.7), .hard)
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: 85.8), .allOut)
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: 100), .allOut)
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: 0), .light)
        XCTAssertEqual(KernWorkoutEffortBand.band(stored: .nan), .light)
    }

    func testBarsFollowTheBand() {
        XCTAssertEqual(KernWorkoutEffortBand.allCases.map(\.bars), [1, 2, 3, 4])
    }
}
