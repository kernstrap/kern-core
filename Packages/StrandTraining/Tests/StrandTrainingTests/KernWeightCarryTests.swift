import XCTest
@testable import StrandTraining

/// LOCAL PATCH 224: the logger remembers the last weight within an exercise.
final class KernWeightCarryTests: XCTestCase {
    private func sets(_ weights: [Double?], done: Int) -> [NativeWorkoutSet] {
        weights.enumerated().map { i, w in
            NativeWorkoutSet(index: i, phase: i == 0 ? .warmup : .work, weightKg: w, reps: 8, isCompleted: i < done)
        }
    }

    func testWarmupWeightFlowsToTheNextEmptySet() {
        var s = sets([60, nil, nil, nil], done: 1)
        NativeWorkoutEngine.carryWeightForward(from: 0, in: &s)
        XCTAssertEqual(s.map(\.weightKg), [60, 60, nil, nil])
    }

    func testAPlannedWeightIsNeverOverwritten() {
        var s = sets([60, 80, nil], done: 1)
        NativeWorkoutEngine.carryWeightForward(from: 0, in: &s)
        XCTAssertEqual(s.map(\.weightKg), [60, 80, nil])
    }

    func testAnUnfinishedSetCarriesNothing() {
        var s = sets([60, nil], done: 0)
        NativeWorkoutEngine.carryWeightForward(from: 0, in: &s)
        XCTAssertEqual(s.map(\.weightKg), [60, nil])
    }

    func testStepperStartsFromTheLastWeightUsed() {
        let s = sets([60, 70, nil, nil], done: 2)
        XCTAssertEqual(NativeWorkoutEngine.carriedWeight(before: 3, in: s), 70)
        XCTAssertNil(NativeWorkoutEngine.carriedWeight(before: 0, in: s))
        XCTAssertNil(NativeWorkoutEngine.carriedWeight(before: 2, in: sets([nil, nil, nil], done: 2)), "bodyweight stays empty")
    }
}
