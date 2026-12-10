import XCTest
@testable import StrandAnalytics

// LOCAL PATCHES 171–173: the FRIEND gauge, the weekly training minutes, the experiment plan and its test.
final class KernLooprIdeasTests: XCTestCase {
    func testFriendRowAndPercentile() {
        let row = KernFitnessNorms.row(age: 23, male: true)!
        XCTAssertEqual(row.p50, 48.0)
        XCTAssertEqual(KernFitnessNorms.band(35.8, row: row), 1)
        XCTAssertEqual(KernFitnessNorms.percentile(35.8, row: row), 17)
        XCTAssertEqual(KernFitnessNorms.band(48.0, row: row), 3)          // on a cut: the band above
        XCTAssertNil(KernFitnessNorms.percentile(30, row: row))           // under the 10th
        XCTAssertNil(KernFitnessNorms.row(age: 19, male: true))
        XCTAssertEqual(KernFitnessNorms.row(age: 45, male: false)?.p50, 26.7)
    }

    private func zones() -> HRZoneSet {
        // 192 max, 50/60/70/80/90 %.
        let pct = [0.5, 0.6, 0.7, 0.8, 0.9, 1.0]
        return HRZoneSet(zones: (0..<5).map {
            HRZone(number: $0 + 1, lower: pct[$0] * 192, upper: pct[$0 + 1] * 192, lowerPct: pct[$0], upperPct: pct[$0 + 1])
        }, maxHR: 192, source: "test")
    }

    func testWeekCountsZoneTwoAndHardMinutes() {
        let minutes: [(ts: Int, bpm: Double)] = [(0, 60), (60, 120), (120, 125), (180, 160), (240, 180), (86_400, 140), (86_460, 0)]
        let week = KernWeeklyTraining.week(minutes: minutes, zones: zones()) { String($0 / 86_400) }
        XCTAssertEqual(week.zone2, 2)
        XCTAssertEqual(week.hard, 2)
        XCTAssertEqual(week.daysWithData, 2)
        XCTAssertEqual(KernWeeklyTraining.perDayLeft(done: 21, target: 150, daysLeft: 5), 26)
        XCTAssertNil(KernWeeklyTraining.perDayLeft(done: 160, target: 150, daysLeft: 5))
    }

    func testAlternatePlanPairsOneOnOneOff() {
        let days = (1...14).map { String(format: "2026-12-%02d", $0) }
        let plan = KernExperiment.plan(wakeDays: days, design: .alternate, seed: 42)
        XCTAssertEqual(plan.map(\.wakeDay), days)
        for i in stride(from: 0, to: 14, by: 2) { XCTAssertNotEqual(plan[i].on, plan[i + 1].on) }
        XCTAssertEqual(plan, KernExperiment.plan(wakeDays: days, design: .alternate, seed: 42))
    }

    func testBlocksPlanRunsAWeekEach() {
        let days = (1...14).map { String(format: "2026-12-%02d", $0) }
        let plan = KernExperiment.plan(wakeDays: days, design: .blocks, seed: 7)
        XCTAssertEqual(Set(plan[0..<7].map(\.on)).count, 1)
        XCTAssertEqual(Set(plan[7..<14].map(\.on)).count, 1)
        XCTAssertNotEqual(plan[0].on, plan[7].on)
    }

    func testAClearGapIsUnlikelyByChanceAndNoGapIsNot() {
        let clear = KernExperiment.compare(on: [78, 80, 76, 79, 81, 77, 82], off: [66, 64, 68, 65, 67, 63])!
        XCTAssertEqual(clear.difference, 79 - 65.5, accuracy: 0.01)
        XCTAssertLessThan(clear.pValue, 0.01)
        let none = KernExperiment.compare(on: [70, 65, 80, 72, 68, 75], off: [71, 66, 79, 73, 67, 74])!
        XCTAssertGreaterThan(none.pValue, 0.5)
        XCTAssertNil(KernExperiment.compare(on: [1, 2, 3, 4], off: [1, 2, 3, 4, 5]))
    }

    func testNightsNotKeptAreLeftOut() {
        let days = (1...12).map { String(format: "2026-12-%02d", $0) }
        let plan = KernExperiment.plan(wakeDays: days, design: .alternate, seed: 3)
        let exp = KernExperiment(id: "x", name: "No screen", design: .alternate, plan: plan, reminderMinute: nil, startedAt: 0)
        var values: [String: Double] = [:]
        for n in plan { values[n.wakeDay] = n.on ? 80 : 60 }
        let firstOn = plan.first { $0.on }!.wakeDay
        let result = exp.compare(values, notKept: [firstOn])!
        XCTAssertEqual(result.onCount, 5)
        XCTAssertEqual(result.offCount, 6)
        XCTAssertEqual(result.difference, 20, accuracy: 0.001)
    }
}
