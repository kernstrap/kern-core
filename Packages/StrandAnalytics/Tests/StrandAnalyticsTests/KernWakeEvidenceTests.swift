import XCTest
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH 155 tests for `KernWakeEvidence`.
final class KernWakeEvidenceTests: XCTestCase {
    private let t0 = 1_796_086_942   // 1 Dec 2026 02:02:22 CET

    private func night(_ minutes: Int) -> SleepSession {
        let end = t0 + minutes * 60
        return SleepSession(start: t0, end: end, efficiency: 1,
                            stages: [StageSegment(start: t0, end: end, stage: "light")], restingHR: 55, avgHRV: 60)
    }

    /// Walking: `ticks` a minute for `minutes` minutes from `from`.
    private func walk(from: Int, minutes: Int, ticks: Int = 90) -> [StepSample] {
        (0...minutes).map { StepSample(ts: from + $0 * 60, counter: 1_000 + $0 * ticks) }
    }

    func testPhoneUnlockedOnThroughTheEndEndsTheNight() {
        let n = night(500)                                   // to 10:22
        let unlock = n.end - 32 * 60                         // 09:50, still unlocked at 10:40
        let ev = KernWakeEvidence.evidence(phone: [(unlock, n.end + 18 * 60)], steps: [], alarmDismissed: [])
        XCTAssertEqual(KernWakeEvidence.apply([n], evidence: ev).first?.end, unlock)
    }

    func testTheToiletAtNightWithThePhoneLeavesTheNight() {
        // 20 min up at 05:00 with the phone, then asleep till 10:22.
        let n = night(500)
        let ev = KernWakeEvidence.evidence(phone: [(t0 + 3 * 3_600, t0 + 3 * 3_600 + 1_200)],
                                           steps: walk(from: t0 + 3 * 3_600, minutes: 4), alarmDismissed: [])
        XCTAssertEqual(ev.count, 2)
        XCTAssertEqual(KernWakeEvidence.apply([n], evidence: ev).first?.end, n.end)
    }

    func testShortPhoneUseIsNotEvidence() {
        let n = night(500)
        let ev = KernWakeEvidence.evidence(phone: [(n.end - 20 * 60, n.end - 11 * 60)], steps: [], alarmDismissed: [])
        XCTAssertTrue(ev.isEmpty)
    }

    func testWalkingNearTheEndEndsTheNight() {
        let n = night(500)
        let up = n.end - 25 * 60
        let ev = KernWakeEvidence.evidence(phone: [], steps: walk(from: up, minutes: 5), alarmDismissed: [])
        let firstMinute = (up + 60) / 60 * 60                // the minute of the first ticks counted
        XCTAssertEqual(ev.first?.start, firstMinute)
        XCTAssertEqual(KernWakeEvidence.apply([n], evidence: ev).first?.end, firstMinute)
    }

    func testRestlessTicksInBedAreNotWalking() {
        // Two busy minutes, like 1 Dec's 08:56-08:57 in bed.
        let steps = [StepSample(ts: t0, counter: 0), StepSample(ts: t0 + 60, counter: 45),
                     StepSample(ts: t0 + 120, counter: 90), StepSample(ts: t0 + 1_500, counter: 100)]
        XCTAssertTrue(KernWakeEvidence.walking(steps).isEmpty)
    }

    func testAnAlarmDismissedThenBackToSleepLeavesTheNight() {
        let n = night(500)
        let alarm = n.end - 2 * 3_600
        let taps = KernWakeEvidence.alarmDismissals(alarmFired: [alarm], doubleTaps: [alarm + 3, alarm - 3_600])
        XCTAssertEqual(taps, [alarm + 3])
        let ev = KernWakeEvidence.evidence(phone: [], steps: [], alarmDismissed: taps)
        XCTAssertEqual(KernWakeEvidence.apply([n], evidence: ev).first?.end, n.end)
        // Dismissed in the last 20 min: the night ends there.
        let late = KernWakeEvidence.evidence(phone: [], steps: [], alarmDismissed: [n.end - 1_200])
        XCTAssertEqual(KernWakeEvidence.apply([n], evidence: late).first?.end, n.end - 1_200)
    }

    func testEvidenceInTheFirstHourAndAfterTheEndChangesNothing() {
        let n = night(500)
        let ev = KernWakeEvidence.evidence(phone: [(t0 + 600, t0 + 2_400), (n.end + 60, n.end + 3_600)],
                                           steps: [], alarmDismissed: [])
        XCTAssertEqual(KernWakeEvidence.apply([n], evidence: ev).first?.end, n.end)
        XCTAssertEqual(KernWakeEvidence.apply([n], evidence: ev).first?.start, n.start)
    }

    func testWakeStagesAfterTheEvidenceDoNotCountAsSleep() {
        // Up at 09:00 on the phone 15 min, then 40 min the stager calls wake, 10 min light: not back asleep.
        let end = t0 + 500 * 60, up = end - 65 * 60
        let n = SleepSession(start: t0, end: end, efficiency: 0.9, stages: [
            StageSegment(start: t0, end: up, stage: "light"),
            StageSegment(start: up, end: end - 600, stage: "wake"),
            StageSegment(start: end - 600, end: end, stage: "light")], restingHR: 55, avgHRV: 60)
        let ev = KernWakeEvidence.evidence(phone: [(up, up + 900)], steps: [], alarmDismissed: [])
        let got = KernWakeEvidence.apply([n], evidence: ev).first
        XCTAssertEqual(got?.end, up)
        XCTAssertEqual(got?.stages.last?.end, up)
    }

    // The audit of 1 Dec: a piece split off after the wearer got up must not bring the old end back.
    func testAPieceAfterGettingUpIsDropped() {
        let first = SleepSession(start: t0, end: t0 + 460 * 60, efficiency: 1,
                                 stages: [StageSegment(start: t0, end: t0 + 460 * 60, stage: "light")],
                                 restingHR: 55, avgHRV: 60)                                      // to 09:42
        let pieceStart = t0 + 465 * 60, pieceEnd = t0 + 500 * 60                                 // 09:47-10:22
        let piece = SleepSession(start: pieceStart, end: pieceEnd, efficiency: 1,
                                 stages: [StageSegment(start: pieceStart, end: pieceEnd, stage: "light")],
                                 restingHR: 55, avgHRV: 60)
        let up = t0 + 463 * 60                                                                   // 09:45
        let ev = KernWakeEvidence.evidence(phone: [(up, pieceEnd + 600)], steps: [], alarmDismissed: [])
        let got = KernWakeEvidence.apply([first, piece], evidence: ev)
        XCTAssertEqual(got.map(\.end), [first.end])
        // Back to sleep for two hours after the phone: kept.
        let long = SleepSession(start: pieceStart, end: pieceStart + 7_200, efficiency: 1,
                                stages: [StageSegment(start: pieceStart + 1_200, end: pieceStart + 7_200, stage: "light")],
                                restingHR: 55, avgHRV: 60)
        let ev2 = KernWakeEvidence.evidence(phone: [(up, pieceStart + 1_100)], steps: [], alarmDismissed: [])
        XCTAssertEqual(KernWakeEvidence.apply([first, long], evidence: ev2).count, 2)
    }

    func testPhoneStretchesAnAutoLockApartCountAsOne() {
        let a = t0 + 6 * 3_600
        let ev = KernWakeEvidence.evidence(phone: [(a, a + 9 * 60), (a + 9 * 60 + 30, a + 18 * 60)],
                                           steps: [], alarmDismissed: [])
        XCTAssertEqual(ev.count, 1)
        XCTAssertEqual(ev.first?.end, a + 18 * 60)
    }
}
