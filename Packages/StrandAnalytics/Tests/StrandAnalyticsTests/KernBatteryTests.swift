import XCTest
@testable import StrandAnalytics

final class KernBatteryTests: XCTestCase {
    private func run(_ points: [(Double, Double)]) -> [(ts: Int, soc: Double)] {
        points.map { (ts: Int($0.0 * 3600), soc: $0.1) }
    }

    func testASteadyRunDownGivesPercentPerDayAndNoCharge() throws {
        // The strap's own week: 96.1 % falling to 55.1 % over 116.9 hours.
        let s = try XCTUnwrap(KernBattery.summary(samples: run([(0, 96.1), (24.6, 87.7), (60.5, 74.9), (116.9, 55.1)])))
        XCTAssertTrue(s.charges.isEmpty)
        XCTAssertEqual(s.runStartPct, 96.1)
        XCTAssertEqual(try XCTUnwrap(s.perDay), 8.42, accuracy: 0.01)
    }

    func testAChargeIsFoundAndTheRunStartsAtItsPeak() throws {
        let s = try XCTUnwrap(KernBattery.summary(samples: run(
            [(0, 40), (12, 36), (12.2, 50), (12.4, 70), (12.6, 88), (12.8, 98), (13, 97.8), (37, 89.8)])))
        XCTAssertEqual(s.charges.count, 1)
        let charge = try XCTUnwrap(s.lastCharge)
        XCTAssertEqual(charge.fromPct, 36)
        XCTAssertEqual(charge.toPct, 98)
        XCTAssertEqual(charge.endTs, Int(12.8 * 3600))
        XCTAssertEqual(try XCTUnwrap(s.perDay), 8.13, accuracy: 0.01)
    }

    func testTheGaugeSettlingUpwardsIsNotACharge() throws {
        let s = try XCTUnwrap(KernBattery.summary(samples: run([(0, 80), (3, 79), (6, 79.6), (9, 78), (12, 80.2), (13, 77)])))
        XCTAssertTrue(s.charges.isEmpty)
    }

    // LOCAL PATCH 193: on the charger the strap reports every 30 seconds, 0.6 % a time (29 Nov 2026).
    func testAChargeInSmallStepsIsFound() throws {
        var points: [(Double, Double)] = [(0, 12), (20, 9.6), (22.5, 9.4)]
        var level = 10.2, hour = 25.5
        while level < 99.1 { points.append((hour, level)); level += 0.63; hour += 30.0 / 3600 }
        let peakHour = hour
        points += [(peakHour, 99.1), (peakHour + 9, 99.1), (peakHour + 11, 97.6), (peakHour + 107, 61.1)]
        let s = try XCTUnwrap(KernBattery.summary(samples: run(points)))
        XCTAssertEqual(s.charges.count, 1)
        let charge = try XCTUnwrap(s.lastCharge)
        XCTAssertEqual(charge.fromPct, 9.4)
        XCTAssertEqual(charge.toPct, 99.1)
        XCTAssertEqual(charge.endTs, Int(peakHour * 3600))
        // It began about when the climb's pace says it left 9.4 %, not at the reading three hours before.
        XCTAssertEqual(Double(charge.startTs) / 3600, 25.5, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(s.perDay), 38.0 / 107 * 24, accuracy: 0.01)
    }

    func testTwoChargesAreTwo() throws {
        let s = try XCTUnwrap(KernBattery.summary(samples: run(
            [(0, 30), (0.5, 60), (1, 90), (30, 80), (60, 70), (60.5, 85), (61, 100), (80, 94)])))
        XCTAssertEqual(s.charges.map(\.toPct), [90, 100])
        XCTAssertEqual(s.charges.map(\.fromPct), [30, 70])
        XCTAssertEqual(s.runStartPct, 100)
    }

    func testADipOnTheChargerDoesNotSplitTheCharge() throws {
        let s = try XCTUnwrap(KernBattery.summary(samples: run(
            [(0, 20), (0.1, 30), (0.2, 40), (0.3, 39.6), (0.4, 55), (0.5, 80), (5, 78)])))
        XCTAssertEqual(s.charges.count, 1)
        XCTAssertEqual(s.lastCharge?.fromPct, 20)
        XCTAssertEqual(s.lastCharge?.toPct, 80)
    }

    func testAShortRunHasNoRateYet() throws {
        let s = try XCTUnwrap(KernBattery.summary(samples: run([(0, 98), (2, 97.5)])))
        XCTAssertNil(s.perDay)
    }

    func testStillChargingAtTheLastReadingCounts() throws {
        let s = try XCTUnwrap(KernBattery.summary(samples: run([(0, 30), (0.2, 45), (0.4, 62)])))
        XCTAssertEqual(s.lastCharge?.toPct, 62)
        XCTAssertNil(s.perDay)
    }

    func testUseOverANightIsReadOffTheLineBetweenReadings() {
        let samples = run([(0, 60), (4, 58), (8, 57), (12, 55)])
        XCTAssertEqual(try XCTUnwrap(KernBattery.used(from: 2 * 3600, to: 10 * 3600, samples: samples)), 3.0, accuracy: 0.001)
        XCTAssertNil(KernBattery.used(from: -3600, to: 3600, samples: samples))
        XCTAssertNil(KernBattery.used(from: 3600, to: 13 * 3600, samples: samples))
    }

    func testNoReadingsNoSummary() {
        XCTAssertNil(KernBattery.summary(samples: []))
    }

    // LOCAL PATCH 169: the discharge of 19-29 Nov 2026 at its straight-line rate (87.5 % over 240 h).
    func testTheLastTwentyPercentGoFaster() {
        let rate = 87.5 / 240, soc = 22.4
        let remaining = soc / rate
        // 22.4 % on 28 Nov about noon: 20 % came 6.5 h later, 10 % 12.7 h after that.
        XCTAssertEqual(KernBattery.hoursUntil(20, remainingHours: remaining, currentSoc: soc), 2.4 / rate, accuracy: 0.01)
        XCTAssertEqual(KernBattery.hoursLeft(remainingHours: remaining, currentSoc: soc),
                       2.4 / rate + 10 / (rate * 2.3), accuracy: 0.01)
        XCTAssertEqual(KernBattery.hoursLeft(remainingHours: remaining, currentSoc: soc), 18.5, accuracy: 0.2)
        // The straight line to 10 % said 34 h.
        XCTAssertEqual(BatteryEstimator.usableRemainingHours(remainingHours: remaining, currentSoc: soc), 34.0, accuracy: 0.2)
    }

    func testAboveTwentyNothingChangesAndAtTheCutoffNothingIsLeft() {
        XCTAssertEqual(KernBattery.hoursUntil(20, remainingHours: 200, currentSoc: 80), 150, accuracy: 0.001)
        XCTAssertEqual(KernBattery.hoursLeft(remainingHours: 50, currentSoc: 10), 0)
        XCTAssertEqual(KernBattery.hoursLeft(remainingHours: 0, currentSoc: 50), 0)
        // 15 %: only tail left, 5 points at 2.3x the straight rate (0.3 %/h).
        XCTAssertEqual(KernBattery.hoursLeft(remainingHours: 50, currentSoc: 15), 5 / (0.3 * 2.3), accuracy: 0.001)
    }
}
