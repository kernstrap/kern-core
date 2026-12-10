import XCTest
@testable import StrandAnalytics

/// LOCAL PATCH 145: the strap's alarm is written only when its copy may be wrong.
final class StrapAlarmWriteGateTests: XCTestCase {
    private let now = 1_800_000_000
    private func intent(_ epoch: Int?, buzz: Int = 30, feel: String = "strong", device: String = "s1")
        -> StrapAlarmWriteGate.Intent {
        .init(epoch: epoch, buzzSeconds: buzz, feel: feel, deviceId: device)
    }
    private func written(_ i: StrapAlarmWriteGate.Intent, minutesAgo: Int) -> StrapAlarmWriteGate.Written {
        .init(intent: i, at: now - minutesAgo * 60)
    }

    func testTheSameAlarmWrittenRecentlyIsNotWrittenAgain() {
        let i = intent(now + 8 * 3_600)
        XCTAssertFalse(StrapAlarmWriteGate.decide(intent: i, last: written(i, minutesAgo: 20), now: now,
                                                  reconnectGap: nil).writes, "an app open")
        XCTAssertFalse(StrapAlarmWriteGate.decide(intent: i, last: written(i, minutesAgo: 20), now: now,
                                                  reconnectGap: .some(5 * 60)).writes, "a short reconnect")
    }

    func testAnyChangeWrites() {
        let i = intent(now + 8 * 3_600)
        for other in [intent(now + 9 * 3_600), intent(now + 8 * 3_600, buzz: 60),
                      intent(now + 8 * 3_600, feel: "soft"), intent(now + 8 * 3_600, device: "s2"), intent(nil)] {
            XCTAssertTrue(StrapAlarmWriteGate.decide(intent: other, last: written(i, minutesAgo: 1), now: now,
                                                     reconnectGap: nil).writes)
        }
    }

    func testNothingRememberedWrites() {
        XCTAssertTrue(StrapAlarmWriteGate.decide(intent: intent(now + 3_600), last: nil, now: now,
                                                 reconnectGap: nil).writes)
    }

    func testALongOrUnknownAbsenceWrites() {
        let i = intent(now + 8 * 3_600)
        XCTAssertTrue(StrapAlarmWriteGate.decide(intent: i, last: written(i, minutesAgo: 60), now: now,
                                                 reconnectGap: .some(45 * 60)).writes, "away 45 min")
        XCTAssertTrue(StrapAlarmWriteGate.decide(intent: i, last: written(i, minutesAgo: 60), now: now,
                                                 reconnectGap: .some(nil)).writes, "gap unknown")
    }

    func testAnOldWriteIsRefreshed() {
        let i = intent(now + 8 * 3_600)
        XCTAssertTrue(StrapAlarmWriteGate.decide(intent: i, last: written(i, minutesAgo: 12 * 60), now: now,
                                                 reconnectGap: nil).writes)
        XCTAssertTrue(StrapAlarmWriteGate.decide(intent: i, last: written(i, minutesAgo: -10), now: now,
                                                 reconnectGap: nil).writes, "a write from the future (clock moved)")
    }

    func testADisarmAlreadySentIsNotRepeated() {
        XCTAssertFalse(StrapAlarmWriteGate.decide(intent: intent(nil), last: written(intent(nil), minutesAgo: 30),
                                                  now: now, reconnectGap: nil).writes)
    }
}
