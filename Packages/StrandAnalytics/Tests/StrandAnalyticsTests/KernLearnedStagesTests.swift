import XCTest
import WhoopProtocol
@testable import StrandAnalytics

// LOCAL PATCH (Kern 1.1.9): "Sleep stages: Learned" routes `SleepStagerV2.stageSession` through the learned model
// and falls back to the recipe when the model declines a night or the choice is off.
final class KernLearnedStagesTests: XCTestCase {
    private let start = 1_700_000_000
    private var end: Int { start + 2 * 3_600 }

    override func tearDown() {
        SleepStageLearned.enabled = false
        SleepStageLearned.model = nil
        super.tearDown()
    }

    /// A model that calls every epoch REM, so its answer cannot be mistaken for the recipe's.
    private func installAllREM() {
        let rem = SleepStageDecoder.stages.map { $0 == "rem" ? 1.0 : 0.0 }
        SleepStageLearned.model = SleepStageModel(
            version: "test-all-rem", prior: nil, weight: 0, smoothing: 0,
            first: { rows in rows.map { _ in rem } },
            second: { rows in rows.map { _ in rem } })
    }

    private func streams(gravityEvery step: Int) -> ([GravitySample], [HRSample], [RRInterval]) {
        let lo = start - 900, hi = end + 900
        let grav = stride(from: lo, to: hi, by: step).map {
            GravitySample(ts: $0, x: 0, y: 0, z: 1 + Double($0 % 7) * 0.0005)
        }
        let hr = stride(from: lo, to: hi, by: 1).map { HRSample(ts: $0, bpm: 55 + ($0 / 60) % 5) }
        let rr = stride(from: lo, to: hi, by: 1).map { RRInterval(ts: $0, rrMs: 1_050 + ($0 % 11) * 3) }
        return (grav, hr, rr)
    }

    private func stage(_ s: ([GravitySample], [HRSample], [RRInterval])) -> [StageSegment] {
        SleepStagerV2.stageSession(start: start, end: end, grav: s.0, hr: s.1, rr: s.2, resp: [])
    }

    func testLearnedChoiceStagesWithTheModel() {
        installAllREM()
        SleepStageLearned.enabled = true
        XCTAssertTrue(SleepStageLearned.active)
        let segs = stage(streams(gravityEvery: 1))
        XCTAssertEqual(segs.map(\.stage), ["rem"])
        XCTAssertEqual(segs.first?.start, start)
        XCTAssertEqual(segs.last?.end, end)
    }

    func testKernChoiceKeepsTheRecipe() {
        installAllREM()
        SleepStageLearned.enabled = false
        XCTAssertFalse(SleepStageLearned.active)
        let s = streams(gravityEvery: 1)
        XCTAssertEqual(stage(s), SleepStagerV2.recipeStageSession(start: start, end: end, grav: s.0, hr: s.1,
                                                                   rr: s.2, resp: []))
    }

    func testSparseMotionFallsBackToTheRecipe() {
        installAllREM()
        SleepStageLearned.enabled = true
        let s = streams(gravityEvery: 10)   // a tenth of the seconds: under the model's 80 % coverage
        XCTAssertEqual(stage(s), SleepStagerV2.recipeStageSession(start: start, end: end, grav: s.0, hr: s.1,
                                                                   rr: s.2, resp: []))
    }

    func testNoModelMeansNotActive() {
        SleepStageLearned.model = nil
        SleepStageLearned.enabled = true
        XCTAssertFalse(SleepStageLearned.active)
    }
}
