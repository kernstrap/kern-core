import XCTest
@testable import WhoopProtocol

// LOCAL PATCH (Kern): the history floor behind "Reset strap data".
final class StreamsHistoryFloorTests: XCTestCase {
    func testDropsOnlyRecordsBeforeTheFloor() {
        var s = Streams()
        s.hr = [HRSample(ts: 99, bpm: 60), HRSample(ts: 100, bpm: 61), HRSample(ts: 101, bpm: 62)]
        s.rr = [RRInterval(ts: 50, rrMs: 900), RRInterval(ts: 150, rrMs: 910)]
        s.gravity = [GravitySample(ts: 10, x: 0, y: 0, z: 1)]
        s.steps = [StepSample(ts: 200, counter: 5)]
        s.events = [WhoopEvent(ts: 1, kind: "BOOT", payload: [:])]
        s.battery = [BatterySample(ts: 120, soc: 80, mv: nil)]

        let removed = s.dropRecords(before: 100)

        XCTAssertEqual(removed, 4)
        XCTAssertEqual(s.hr.map(\.ts), [100, 101])
        XCTAssertEqual(s.rr.map(\.ts), [150])
        XCTAssertTrue(s.gravity.isEmpty)
        XCTAssertEqual(s.steps.map(\.ts), [200])
        XCTAssertTrue(s.events.isEmpty)
        XCTAssertEqual(s.battery.map(\.ts), [120])
    }

    func testNothingBeforeTheFloorRemovesNothing() {
        var s = Streams()
        s.hr = [HRSample(ts: 500, bpm: 60)]
        XCTAssertEqual(s.dropRecords(before: 100), 0)
        XCTAssertEqual(s.hr.count, 1)
    }
}
